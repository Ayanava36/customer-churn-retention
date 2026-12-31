CREATE INDEX IF NOT EXISTS idx_subs
ON clean_subscriptions (customer_id, start_date);

DROP TABLE IF EXISTS customer_month;

CREATE TABLE customer_month AS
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
WHERE mrr > 0 OR previous_mrr > 0;

SELECT movement, COUNT(*) AS total_rows
FROM customer_month
GROUP BY movement;
