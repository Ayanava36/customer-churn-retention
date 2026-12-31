DROP TABLE IF EXISTS churn_signals;

CREATE TABLE churn_signals AS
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
WHERE n.mrr > 0;

SELECT
  sla_breach + failed_payment + usage_drop  AS warning_signs,
  COUNT(*)                                  AS customer_months,
  SUM(churned_next_month)                   AS customers_lost,
  ROUND(100.0 * AVG(churned_next_month), 2) AS churn_next_month_pct
FROM churn_signals
WHERE churned_next_month IS NOT NULL
GROUP BY warning_signs;
