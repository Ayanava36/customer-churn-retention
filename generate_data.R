# Creates synthetic subscription data and saves it as CSV files.
# Each month is simulated in turn. What happens to a customer in one month
# (falling usage, a failed payment, an SLA breach) raises the chance that
# they cancel in the NEXT month, so the churn signals always come first.

set.seed(42)
n_customers <- 25000     # raise or lower this to change the size of the data
months      <- seq(as.Date("2024-12-01"), by = "month", length.out = 24)
prices      <- c(Basic = 12, Pro = 25, Premium = 45)   # per seat, per month

month_end <- function(d) seq(d, by = "month", length.out = 2)[2] - 1

# ---- Customers -------------------------------------------------------------
# 30% join in the first month, the rest are spread over the other months.
start_m <- c(rep(1L, 0.3 * n_customers),
             sample(2:24, 0.7 * n_customers, replace = TRUE))
segment <- sample(c("SMB", "Mid-Market", "Enterprise"), n_customers, TRUE,
                  c(0.70, 0.22, 0.08))
bill_day <- sample(1:28, n_customers, TRUE)     # day of month they renew on
term     <- ifelse(runif(n_customers) < c(SMB = .25, `Mid-Market` = .5,
                                          Enterprise = .8)[segment],
                   "Annual", "Monthly")
plan     <- sample(names(prices), n_customers, TRUE, c(.45, .38, .17))
seats    <- ifelse(segment == "SMB", sample(1:10, n_customers, TRUE),
            ifelse(segment == "Mid-Market", sample(11:50, n_customers, TRUE),
                   sample(51:200, n_customers, TRUE)))

channel <- sample(c("Organic", "Paid Ads", "Referral", "Partner", "Sales"),
                  n_customers, TRUE, c(.30, .28, .15, .12, .15))

customers <- data.frame(
  customer_id = sprintf("C%05d", seq_len(n_customers)),
  company     = sprintf("Company %05d", seq_len(n_customers)),
  segment     = segment,
  region      = sample(c("UK", "Europe", "North America", "Asia"),
                       n_customers, TRUE, c(.4, .25, .25, .1)),
  industry    = sample(c("Retail", "Healthcare", "Finance", "Education",
                         "Manufacturing", "Technology", "Hospitality"),
                       n_customers, TRUE, c(.2, .12, .14, .1, .13, .21, .1)),
  acquisition_channel = channel,
  payment_method = sample(c("Card", "Direct Debit", "Invoice", "PayPal"),
                          n_customers, TRUE, c(.45, .3, .15, .1)),
  signup_date = format(months[start_m] + bill_day - 1),
  updated_at  = format(months[start_m] + bill_day - 1)
)

# ---- Month-by-month simulation ---------------------------------------------
# How keen each customer is. The acquisition channel shifts it a little.
engagement <- rnorm(n_customers) +
  c(Organic = 0, `Paid Ads` = -0.4, Referral = 0.4, Partner = 0.1, Sales = 0)[channel]
declining  <- rep(FALSE, n_customers)     # usage has dropped sharply
active     <- rep(FALSE, n_customers)
risk       <- rep(-Inf, n_customers)      # churn score from last month
sub_start  <- as.Date(rep(NA, n_customers))

subs <- pays <- usage <- tickets <- list()

close_period <- function(i, end) {
  data.frame(customer_id = customers$customer_id[i], plan = plan[i],
             contract_term = term[i], seats = seats[i],
             mrr = seats[i] * prices[plan[i]],
             start_date = format(sub_start[i]), end_date = format(end),
             row.names = NULL)
}

for (m in seq_along(months)) {
  first <- months[m]
  last  <- month_end(first)
  renew <- first + bill_day - 1
  old   <- which(active)

  # Cancellations. Annual customers can only leave on their anniversary.
  can_leave <- term[old] == "Monthly" | (m - start_m[old]) %% 12 == 0
  bump      <- ifelse(term[old] == "Annual", 1.6, 0)
  leaves    <- old[can_leave & runif(length(old)) < plogis(risk[old] + bump)]
  if (length(leaves)) subs[[length(subs) + 1]] <- close_period(leaves, renew[leaves])
  active[leaves] <- FALSE

  # Upgrades and downgrades for those who stay. Keen customers upgrade.
  stay   <- setdiff(old, leaves)
  u      <- runif(length(stay))
  up     <- stay[u < 0.018 * exp(0.4 * engagement[stay])]
  down   <- stay[u > 0.991 & seats[stay] > 1]
  down   <- setdiff(down, up)
  change <- c(up, down)
  if (length(change)) {
    subs[[length(subs) + 1]] <- close_period(change, renew[change])
    seats[up]   <- ceiling(seats[up] * 1.25)
    seats[down] <- floor(seats[down] * 0.75)
    sub_start[change] <- renew[change]
  }

  # New customers
  new <- which(start_m == m)
  active[new]    <- TRUE
  sub_start[new] <- renew[new]
  now <- which(active)
  n   <- length(now)

  # Weekly usage. A small share of customers go into decline each month.
  starts_decline <- !declining[now] & runif(n) < 0.06
  recovers       <- declining[now] & runif(n) < 0.25
  declining[now] <- (declining[now] | starts_decline) & !recovers
  weeks <- seq(first, last, by = "day")
  weeks <- weeks[format(weeks, "%u") == "1"]          # Mondays
  g <- expand.grid(i = now, week = weeks)
  g <- g[g$week >= sub_start[g$i] | !(g$i %in% new), ]
  rate <- exp(2.3 + 0.45 * engagement[g$i]) * ifelse(declining[g$i], 0.4, 1)
  logins <- rpois(nrow(g), rate)
  usage[[m]] <- data.frame(customer_id = customers$customer_id[g$i],
                           week_start = format(g$week), logins = logins,
                           active_minutes = round(logins * runif(nrow(g), 6, 20)))

  # Payments, taken on the billing day
  failed <- runif(n) < ifelse(segment[now] == "SMB", 0.04, 0.015) +
    ifelse(customers$payment_method[now] == "Card", 0.02, 0)
  pays[[m]] <- data.frame(customer_id = customers$customer_id[now],
                          payment_date = format(renew[now]),
                          amount = seats[now] * prices[plan[now]],
                          status = ifelse(failed, "failed", "paid"),
                          row.names = NULL)

  # Support tickets. The SLA is 24 hours for High priority, 72 for Normal.
  t_i <- now[rep(seq_len(n), rpois(n, 0.3))]
  breached <- rep(FALSE, n_customers)
  if (length(t_i)) {
    high   <- runif(length(t_i)) < 0.3
    sla    <- ifelse(high, 24, 72)
    lo     <- ifelse(t_i %in% new, bill_day[t_i] - 1, 0)
    opened <- as.POSIXct(format(first), tz = "UTC") +
      round((lo + runif(length(t_i)) * (as.numeric(last - first) + 1 - lo)) * 86400)
    hours  <- rlnorm(length(t_i), log(sla * 0.45), 0.75)
    tickets[[m]] <- data.frame(
      customer_id = customers$customer_id[t_i],
      priority    = ifelse(high, "High", "Normal"),
      category    = sample(c("Technical", "Billing", "How-to", "Account", "Bug"),
                           length(t_i), TRUE, c(.3, .2, .25, .1, .15)),
      opened_at   = format(opened, "%Y-%m-%d %H:%M:%S"),
      sla_due_at  = format(opened + sla * 3600, "%Y-%m-%d %H:%M:%S"),
      resolved_at = format(opened + round(hours * 3600), "%Y-%m-%d %H:%M:%S"),
      # Score out of 5, lower after a breach. Only about 60% of people reply.
      satisfaction = ifelse(runif(length(t_i)) < 0.6,
        pmin(5, pmax(1, round(rnorm(length(t_i),
                                    ifelse(hours > sla, 2.4, 4.1), 0.9)))), NA))
    breached[t_i[hours > sla]] <- TRUE
  }

  # Risk score, used for next month's cancellations
  risk[now] <- -4.6 - 0.35 * engagement[now] + 1.5 * declining[now] +
    1.2 * failed + 1.1 * breached[now] + 0.4 * (segment[now] == "SMB")
}

open_subs <- close_period(which(active), as.Date(NA))
subscriptions <- rbind(do.call(rbind, subs), open_subs)
subscriptions <- subscriptions[order(subscriptions$customer_id,
                                     subscriptions$start_date), ]
subscriptions <- cbind(subscription_id = sprintf("S%06d", seq_len(nrow(subscriptions))),
                       subscriptions)
payments <- do.call(rbind, pays)
payments <- cbind(payment_id = sprintf("P%07d", seq_len(nrow(payments))), payments)
usage    <- do.call(rbind, usage)
tickets  <- do.call(rbind, tickets)
tickets  <- cbind(ticket_id = sprintf("T%06d", seq_len(nrow(tickets))), tickets)

# Tickets not yet resolved when the data ends are still open.
data_end <- paste(format(month_end(months[24])), "23:59:59")
still_open <- tickets$resolved_at > data_end
tickets$resolved_at[still_open]  <- NA
tickets$satisfaction[still_open] <- NA

# ---- Add mess on purpose, so there is something to clean ---------------------
# 1. Inconsistent spelling of segment
i <- sample(n_customers, round(0.06 * n_customers))
customers$segment[i] <- paste0(" ", tolower(customers$segment[i]))
# 2. Missing regions
customers$region[sample(n_customers, round(0.02 * n_customers))] <- NA
# 3. Some signup dates written as DD/MM/YYYY
i <- sample(n_customers, round(0.03 * n_customers))
customers$signup_date[i] <- format(as.Date(customers$signup_date[i]), "%d/%m/%Y")
# 4. Duplicate customers, where the later record is the right one
dup <- customers[sample(n_customers, round(0.012 * n_customers)), ]
dup$updated_at <- "2026-11-30"
customers <- rbind(customers, dup)
# 5. Exact duplicate payments
payments <- rbind(payments, payments[sample(nrow(payments), round(0.007 * nrow(payments))), ])
# 6. Payments for customers that do not exist
i <- sample(nrow(payments), 75)
orphan <- payments[i, ]
orphan$payment_id  <- sprintf("P9%06d", 1:75)
orphan$customer_id <- sprintf("X%05d", 1:75)
payments <- rbind(payments, orphan)
# 7. Missing login counts
usage$logins[sample(nrow(usage), round(0.003 * nrow(usage)))] <- NA

# ---- Save ------------------------------------------------------------------
dir.create("data", showWarnings = FALSE)
save_csv <- function(d, name) {
  write.csv(d, file.path("data", paste0(name, ".csv")), row.names = FALSE, na = "")
  message(sprintf("  %-20s %8d rows", name, nrow(d)))
}
message("Generated data:")
save_csv(customers, "raw_customers")
save_csv(subscriptions, "raw_subscriptions")
save_csv(payments, "raw_payments")
save_csv(usage, "raw_usage_weekly")
save_csv(tickets, "raw_support_tickets")
