# Customer Churn & Revenue Retention: the whole project in one script
#
# Before you run it: click Write Changes, then Close Database, in DB Browser.
# To run it: press Ctrl + Shift + Enter.
# Your raw_ tables are only read. Every other table is rebuilt each time.

# ==== 1. SETUP ====

project <- "C:/Users/ayana/Independent Project"

needed  <- c("DBI", "RSQLite", "ggplot2")
missing <- setdiff(needed, rownames(installed.packages()))
if (length(missing) > 0) install.packages(missing)
library(DBI)
library(ggplot2)

setwd(project)
if (!file.exists("churn.db")) stop("churn.db is not in the project folder.")
con <- dbConnect(RSQLite::SQLite(), "churn.db")

raw_tables <- c("raw_customers", "raw_subscriptions", "raw_payments",
                "raw_support_tickets", "raw_usage_weekly")
not_found <- setdiff(raw_tables, dbListTables(con))
if (length(not_found) > 0) {
  dbDisconnect(con)
  stop("Import these tables first: ", paste(not_found, collapse = ", "))
}

# Creates a table from a SELECT query, replacing any older version
build <- function(name, sql) {
  dbExecute(con, paste("DROP TABLE IF EXISTS", name))
  dbExecute(con, paste("CREATE TABLE", name, "AS", sql))
  n <- dbGetQuery(con, paste("SELECT COUNT(*) AS n FROM", name))$n
  cat(sprintf("%-20s %8d rows\n", name, as.integer(n)))
}

# ==== 2. CLEAN THE DATA (SQL) ====

# Keep the newest record for each customer, and fix segments, regions and dates
build("clean_customers", "
  WITH ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (
             PARTITION BY customer_id
             ORDER BY updated_at DESC
           ) AS rn
    FROM raw_customers
  )
  SELECT
    customer_id,
    company,
    CASE LOWER(TRIM(segment))
      WHEN 'smb'        THEN 'SMB'
      WHEN 'mid-market' THEN 'Mid-Market'
      WHEN 'enterprise' THEN 'Enterprise'
      ELSE 'Unknown'
    END AS segment,
    CASE
      WHEN region IS NULL OR TRIM(region) = '' THEN 'Unknown'
      ELSE region
    END AS region,
    industry,
    acquisition_channel,
    payment_method,
    CASE
      WHEN signup_date LIKE '__/__/____'
      THEN SUBSTR(signup_date, 7, 4) || '-' ||
           SUBSTR(signup_date, 4, 2) || '-' ||
           SUBSTR(signup_date, 1, 2)
      ELSE signup_date
    END AS signup_date
  FROM ranked
  WHERE rn = 1
")

# Remove duplicates and payments from unknown customers
build("clean_payments", "
  SELECT DISTINCT
    p.payment_id,
    p.customer_id,
    p.payment_date,
    CAST(p.amount AS REAL) AS amount,
    p.status
  FROM raw_payments AS p
  JOIN clean_customers AS c
    ON c.customer_id = p.customer_id
")

# A blank end date means the subscription is still active
build("clean_subscriptions", "
  SELECT
    subscription_id,
    customer_id,
    plan,
    contract_term,
    CAST(seats AS INTEGER) AS seats,
    CAST(mrr AS REAL)      AS mrr,
    start_date,
    NULLIF(end_date, '')   AS end_date
  FROM raw_subscriptions
")

# Flag tickets that missed their SLA deadline
build("clean_tickets", "
  SELECT
    ticket_id,
    customer_id,
    priority,
    category,
    opened_at,
    sla_due_at,
    NULLIF(resolved_at, '')                   AS resolved_at,
    CAST(NULLIF(satisfaction, '') AS INTEGER) AS satisfaction,
    CASE
      WHEN COALESCE(NULLIF(resolved_at, ''), '2026-11-30 23:59:59') > sla_due_at
      THEN 1 ELSE 0
    END AS sla_breached
  FROM raw_support_tickets
")

# Drop weeks where the login count is missing
build("clean_usage", "
  SELECT
    customer_id,
    week_start,
    CAST(logins AS INTEGER)         AS logins,
    CAST(active_minutes AS INTEGER) AS active_minutes
  FROM raw_usage_weekly
  WHERE NULLIF(logins, '') IS NOT NULL
")

# ==== 3. CHECK THE DATA ====

# Each query counts bad rows, so 0 is a pass
checks <- c(
  "duplicate customers" =
    "SELECT COUNT(*) - COUNT(DISTINCT customer_id) FROM clean_customers",
  "bad signup dates" =
    "SELECT COUNT(*) FROM clean_customers
     WHERE signup_date IS NULL OR DATE(signup_date) IS NOT signup_date",
  "unknown segments" =
    "SELECT COUNT(*) FROM clean_customers WHERE segment = 'Unknown'",
  "duplicate payments" =
    "SELECT COUNT(*) - COUNT(DISTINCT payment_id) FROM clean_payments",
  "MRR of zero or below" =
    "SELECT COUNT(*) FROM clean_subscriptions WHERE mrr IS NULL OR mrr <= 0"
)
bad_rows <- sapply(checks, function(q) as.numeric(dbGetQuery(con, q)[1, 1]))
print(data.frame(bad_rows, result = ifelse(bad_rows == 0, "OK", "FAIL")))
if (any(bad_rows > 0)) {
  dbDisconnect(con)
  stop("Stopped: a data check failed.")
}

# ==== 4. MEASURE CHURN AND RETENTION (SQL) ====

dbExecute(con, "CREATE INDEX IF NOT EXISTS idx_subs
                ON clean_subscriptions (customer_id, start_date)")

# One row per customer per month, compared with the month before
build("customer_month", "
  WITH RECURSIVE months(month_start) AS (
    SELECT '2024-12-01'
    UNION ALL
    SELECT DATE(month_start, '+1 month')
    FROM months
    WHERE month_start < '2026-11-01'
  ),
  month_ends AS (
    SELECT DATE(month_start, '+1 month', '-1 day') AS month_end
    FROM months
  ),
  monthly_mrr AS (
    SELECT
      c.customer_id,
      c.segment,
      c.region,
      c.industry,
      c.acquisition_channel,
      SUBSTR(c.signup_date, 1, 7) AS cohort_month,
      m.month_end,
      COALESCE(s.mrr, 0) AS mrr
    FROM clean_customers AS c
    JOIN month_ends AS m
      ON m.month_end >= c.signup_date
    LEFT JOIN clean_subscriptions AS s
      ON  s.customer_id = c.customer_id
      AND s.start_date <= m.month_end
      AND (s.end_date IS NULL OR s.end_date > m.month_end)
  ),
  with_previous AS (
    SELECT *,
           LAG(mrr, 1, 0) OVER (
             PARTITION BY customer_id
             ORDER BY month_end
           ) AS previous_mrr
    FROM monthly_mrr
  )
  SELECT *,
    CASE
      WHEN previous_mrr = 0 AND mrr > 0 THEN 'New'
      WHEN previous_mrr > 0 AND mrr = 0 THEN 'Churned'
      WHEN mrr > previous_mrr           THEN 'Expansion'
      WHEN mrr < previous_mrr           THEN 'Contraction'
      ELSE 'Unchanged'
    END AS movement
  FROM with_previous
  WHERE mrr > 0 OR previous_mrr > 0
")

# Churn rate, gross retention (GRR) and net retention (NRR) by month
build("monthly_retention", "
  WITH totals AS (
    SELECT
      month_end,
      SUM(previous_mrr > 0)     AS starting_customers,
      SUM(movement = 'Churned') AS churned_customers,
      SUM(previous_mrr)         AS starting_mrr,
      SUM(CASE WHEN movement = 'New'         THEN mrr ELSE 0 END)                AS new_mrr,
      SUM(CASE WHEN movement = 'Expansion'   THEN mrr - previous_mrr ELSE 0 END) AS expansion_mrr,
      SUM(CASE WHEN movement = 'Contraction' THEN previous_mrr - mrr ELSE 0 END) AS contraction_mrr,
      SUM(CASE WHEN movement = 'Churned'     THEN previous_mrr ELSE 0 END)       AS churned_mrr,
      SUM(mrr)                  AS ending_mrr
    FROM customer_month
    GROUP BY month_end
  )
  SELECT *,
    ROUND(100.0 * churned_customers / NULLIF(starting_customers, 0), 2) AS churn_rate_pct,
    ROUND(100.0 * (starting_mrr - contraction_mrr - churned_mrr)
          / NULLIF(starting_mrr, 0), 2) AS grr_pct,
    ROUND(100.0 * (starting_mrr + expansion_mrr - contraction_mrr - churned_mrr)
          / NULLIF(starting_mrr, 0), 2) AS nrr_pct
  FROM totals
")

# Warning signs each month, and whether the customer left the month after
build("churn_signals", "
  WITH breaches AS (
    SELECT customer_id,
           SUBSTR(sla_due_at, 1, 7) AS month,
           MAX(sla_breached)        AS sla_breach
    FROM clean_tickets
    GROUP BY customer_id, month
  ),
  failures AS (
    SELECT customer_id,
           SUBSTR(payment_date, 1, 7) AS month,
           MAX(status = 'failed')     AS failed_payment
    FROM clean_payments
    GROUP BY customer_id, month
  ),
  usage_by_month AS (
    SELECT customer_id,
           SUBSTR(week_start, 1, 7) AS month,
           AVG(logins)              AS avg_logins
    FROM clean_usage
    GROUP BY customer_id, month
  ),
  usage_compared AS (
    SELECT *,
           AVG(avg_logins) OVER (
             PARTITION BY customer_id
             ORDER BY month
             ROWS BETWEEN 3 PRECEDING AND 1 PRECEDING
           ) AS usual_logins
    FROM usage_by_month
  ),
  next_month AS (
    SELECT *,
           SUBSTR(month_end, 1, 7) AS month,
           LEAD(movement) OVER (
             PARTITION BY customer_id
             ORDER BY month_end
           ) AS next_movement
    FROM customer_month
  )
  SELECT
    n.customer_id, n.month_end, n.segment, n.region, n.industry,
    n.acquisition_channel, n.mrr,
    COALESCE(b.sla_breach, 0)     AS sla_breach,
    COALESCE(f.failed_payment, 0) AS failed_payment,
    COALESCE(u.avg_logins < 0.6 * u.usual_logins, 0) AS usage_drop,
    ROUND(u.avg_logins, 2)        AS avg_logins,
    CASE
      WHEN n.month_end = '2026-11-30'  THEN NULL
      WHEN n.next_movement = 'Churned' THEN 1
      ELSE 0
    END AS churned_next_month
  FROM next_month AS n
  LEFT JOIN breaches       AS b ON b.customer_id = n.customer_id AND b.month = n.month
  LEFT JOIN failures       AS f ON f.customer_id = n.customer_id AND f.month = n.month
  LEFT JOIN usage_compared AS u ON u.customer_id = n.customer_id AND u.month = n.month
  WHERE n.mrr > 0
")

# ==== 5. PREDICT CHURN (LOGISTIC REGRESSION) ====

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

# Train on older months, test on the newest six
train <- known[known$month_end <  "2026-05-01", ]
test  <- known[known$month_end >= "2026-05-01", ]

model <- glm(
  churned_next_month ~ sla_breach + failed_payment + usage_drop +
    avg_logins + segment + acquisition_channel + contract_term,
  data = train, family = binomial
)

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

# Score current customers and save
latest$risk        <- predict(model, latest, type = "response")
latest$mrr_at_risk <- round(latest$risk * latest$mrr, 2)
latest <- latest[order(-latest$mrr_at_risk), ]

dbWriteTable(con, "customer_risk", latest, overwrite = TRUE)
print(head(latest[, c("customer_id", "segment", "mrr", "risk", "mrr_at_risk")], 5),
      row.names = FALSE)

# ==== 6. EXPORT FOR TABLEAU ====

dir.create("tableau", showWarnings = FALSE)

export <- function(name, sql) {
  d <- dbGetQuery(con, sql)
  write.csv(d, paste0("tableau/", name, ".csv"), row.names = FALSE, na = "")
  cat(name, nrow(d), "rows\n")
}

# Monthly churn, GRR and NRR (the first month has no earlier month)
export("monthly_retention",
  "SELECT * FROM monthly_retention WHERE starting_customers > 0")

# Customers and revenue lost by segment
export("segment_loss", "
  SELECT segment, COUNT(*) AS customers_lost, SUM(previous_mrr) AS mrr_lost
  FROM customer_month
  WHERE movement = 'Churned'
  GROUP BY segment")

# Share of each signup month still active, month by month
export("cohort_retention", "
  WITH ages AS (
    SELECT cohort_month, customer_id, mrr,
           (SUBSTR(month_end, 1, 4) - SUBSTR(cohort_month, 1, 4)) * 12
           + SUBSTR(month_end, 6, 2) - SUBSTR(cohort_month, 6, 2)
             AS months_since_signup
    FROM customer_month
  )
  SELECT cohort_month, months_since_signup,
         SUM(mrr > 0) AS active_customers,
         ROUND(100.0 * SUM(mrr > 0) /
               FIRST_VALUE(SUM(mrr > 0)) OVER (
                 PARTITION BY cohort_month
                 ORDER BY months_since_signup), 1) AS retention_pct
  FROM ages
  GROUP BY cohort_month, months_since_signup")

# Customers to call first
export("customer_risk", "
  SELECT r.customer_id, c.company, r.segment, r.region, r.industry,
         r.contract_term, r.mrr, r.risk, r.mrr_at_risk,
         r.sla_breach, r.failed_payment, r.usage_drop,
         CASE
           WHEN r.sla_breach = 1     THEN 'Resolve support issue'
           WHEN r.failed_payment = 1 THEN 'Fix payment'
           WHEN r.usage_drop = 1     THEN 'Offer training'
           ELSE 'Renewal check-in'
         END AS next_step
  FROM customer_risk AS r
  JOIN clean_customers AS c ON c.customer_id = r.customer_id
  ORDER BY r.mrr_at_risk DESC")

dbDisconnect(con)

# ==== 7. PLOTS ====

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

cat("\nFinished. See the tableau and plots folders.\n")
