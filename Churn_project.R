# Churn model and plots, for R 4.6.1
# Close the database in DB Browser before running this.

needed  <- c("DBI", "RSQLite", "ggplot2")
missing <- setdiff(needed, rownames(installed.packages()))
if (length(missing) > 0) install.packages(missing)
library(DBI)
library(ggplot2)

setwd("C:/Users/ayana/Independent Project")
if (!file.exists("churn.db")) stop("churn.db is not in the project folder.")
con <- dbConnect(RSQLite::SQLite(), "churn.db")

# ==== 1. READ THE DATA ====

signals <- dbGetQuery(con, "
  SELECT cs.*, s.contract_term,
         CASE
           WHEN s.contract_term = 'Monthly' THEN 1
           WHEN STRFTIME('%m', c.signup_date) =
                STRFTIME('%m', DATE(cs.month_end, '+1 day')) THEN 1
           ELSE 0
         END AS renewal_due
  FROM churn_signals AS cs
  JOIN clean_customers AS c
    ON c.customer_id = cs.customer_id
  JOIN clean_subscriptions AS s
    ON  s.customer_id = cs.customer_id
    AND s.start_date <= cs.month_end
    AND (s.end_date IS NULL OR s.end_date > cs.month_end)
")

# Customers who joined late in a month may have no usage yet
typical <- median(signals$avg_logins, na.rm = TRUE)
signals$avg_logins[is.na(signals$avg_logins)] <- typical

due    <- signals[signals$renewal_due == 1, ]
known  <- due[!is.na(due$churned_next_month), ]
latest <- due[is.na(due$churned_next_month), ]

# ==== 2. TRAIN THE MODEL ====

# Train on older months, test on the newest six
train <- known[known$month_end <  "2026-05-01", ]
test  <- known[known$month_end >= "2026-05-01", ]

model <- glm(
  churned_next_month ~ sla_breach + failed_payment + usage_drop +
    avg_logins + segment + acquisition_channel + contract_term,
  data = train, family = binomial
)

# ==== 3. TEST THE MODEL ====

# Compare the model with the simple rule
test$risk <- predict(model, test, type = "response")
by_rule   <- test$sla_breach + test$failed_payment + test$usage_drop > 0
by_model  <- rank(-test$risk, ties.method = "first") <= sum(by_rule)

score <- function(flagged) {
  left <- test$churned_next_month == 1
  c(flagged   = sum(flagged),
    precision = round(100 * mean(left[flagged]), 1),
    recall    = round(100 * sum(left & flagged) / sum(left), 1))
}

print(c(all = nrow(signals), train = nrow(train),
        test = nrow(test), to_score = nrow(latest)))
print(round(exp(coef(model)), 2))
print(rbind(rule = score(by_rule), model = score(by_model)))

# ==== 4. SCORE CURRENT CUSTOMERS ====

# Score current customers and save
latest$risk        <- predict(model, latest, type = "response")
latest$mrr_at_risk <- round(latest$risk * latest$mrr, 2)
latest <- latest[order(-latest$mrr_at_risk), ]

dbWriteTable(con, "customer_risk", latest, overwrite = TRUE)
print(head(latest[, c("customer_id", "segment", "mrr", "risk", "mrr_at_risk")], 5),
      row.names = FALSE)
dbDisconnect(con)

# ==== 5. PLOTS ====

dir.create("plots", showWarnings = FALSE)

# Plot 1: what raises or lowers the odds of leaving?
ci <- exp(confint.default(model))
odds <- data.frame(
  term = names(coef(model)),
  odds = exp(coef(model)),
  low  = ci[, 1],
  high = ci[, 2]
)
odds <- odds[odds$term != "(Intercept)", ]

labels <- c(
  sla_breach                  = "SLA breach",
  failed_payment              = "Failed payment",
  usage_drop                  = "Usage drop",
  avg_logins                  = "Each extra weekly login",
  `segmentMid-Market`         = "Mid-Market (vs Enterprise)",
  segmentSMB                  = "SMB (vs Enterprise)",
  `acquisition_channelPaid Ads` = "Paid Ads (vs Organic)",
  acquisition_channelPartner  = "Partner (vs Organic)",
  acquisition_channelReferral = "Referral (vs Organic)",
  acquisition_channelSales    = "Sales (vs Organic)",
  contract_termMonthly        = "Monthly (vs Annual at renewal)"
)
odds$label  <- labels[odds$term]
odds$effect <- ifelse(odds$low > 1, "Raises odds",
                      ifelse(odds$high < 1, "Lowers odds", "No clear effect"))

p1 <- ggplot(odds, aes(odds, reorder(label, odds), colour = effect)) +
  geom_vline(xintercept = 1, linetype = "dashed", colour = "grey50") +
  geom_segment(aes(x = low, xend = high, yend = reorder(label, odds)),
               linewidth = 1) +
  geom_point(size = 3) +
  scale_x_log10(breaks = c(0.2, 0.5, 1, 2, 3, 4)) +
  scale_colour_manual(values = c("Raises odds" = "#C0392B",
                                 "Lowers odds" = "#2471A3",
                                 "No clear effect" = "grey60")) +
  labs(title = "SLA breaches and failed payments triple the odds of leaving",
       subtitle = "Odds ratios with 95% confidence intervals, log scale",
       x = "Odds ratio (1 = no effect)", y = NULL, colour = NULL) +
  theme_minimal(base_size = 12) +
  theme(legend.position = "bottom", plot.title.position = "plot")
ggsave("plots/odds_ratios.png", p1, width = 9, height = 5.5, dpi = 150, bg = "white")

# Plot 2: can the risk scores be trusted?
test$group <- ceiling(10 * rank(test$risk, ties.method = "first") / nrow(test))
groups <- aggregate(cbind(risk, churned_next_month) ~ group, data = test, FUN = mean)
groups$predicted <- 100 * groups$risk
groups$actual    <- 100 * groups$churned_next_month
print(round(groups[, c("group", "predicted", "actual")], 2), row.names = FALSE)

p2 <- ggplot(groups, aes(factor(group), actual)) +
  geom_col(fill = "#76A0C8") +
  geom_point(aes(y = predicted), colour = "#C0392B", size = 3) +
  labs(title = "The riskiest 10% leave about 3.5 times as often as average",
       subtitle = "Bars = customers who left, red dots = what the model predicted (newest six months)",
       x = "Risk group (1 = safest 10%, 10 = riskiest 10%)",
       y = "Left the next month (%)") +
  theme_minimal(base_size = 12) +
  theme(plot.title.position = "plot")
ggsave("plots/risk_groups.png", p2, width = 9, height = 5, dpi = 150, bg = "white")

print(p1)
print(p2)

cat("\nFinished. The pictures are in the plots folder.\n")