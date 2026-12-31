DROP TABLE IF EXISTS monthly_retention;

CREATE TABLE monthly_retention AS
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
FROM totals;

SELECT month_end, starting_customers, churned_customers,
       churn_rate_pct, grr_pct, nrr_pct
FROM monthly_retention
ORDER BY month_end DESC
LIMIT 3;
