-- 1. Subscriptions
DROP TABLE IF EXISTS clean_subscriptions;

CREATE TABLE clean_subscriptions AS
SELECT
  subscription_id,
  customer_id,
  plan,
  contract_term,
  CAST(seats AS INTEGER) AS seats,
  CAST(mrr AS REAL)      AS mrr,
  start_date,
  NULLIF(end_date, '')   AS end_date
FROM raw_subscriptions;

-- 2. Support tickets
DROP TABLE IF EXISTS clean_tickets;

CREATE TABLE clean_tickets AS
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
FROM raw_support_tickets;

-- 3. Weekly usage
DROP TABLE IF EXISTS clean_usage;

CREATE TABLE clean_usage AS
SELECT
  customer_id,
  week_start,
  CAST(logins AS INTEGER)         AS logins,
  CAST(active_minutes AS INTEGER) AS active_minutes
FROM raw_usage_weekly
WHERE NULLIF(logins, '') IS NOT NULL;

-- 4. Check all five clean tables
SELECT 'clean_customers' AS table_name, COUNT(*) AS total_rows FROM clean_customers
UNION ALL
SELECT 'clean_payments', COUNT(*) FROM clean_payments
UNION ALL
SELECT 'clean_subscriptions', COUNT(*) FROM clean_subscriptions
UNION ALL
SELECT 'clean_tickets', COUNT(*) FROM clean_tickets
UNION ALL
SELECT 'clean_usage', COUNT(*) FROM clean_usage;
