SELECT
  segment,
  SUM(movement = 'Churned') AS customers_lost,
  SUM(CASE WHEN movement = 'Churned' THEN previous_mrr ELSE 0 END) AS mrr_lost,
  ROUND(100.0 * SUM(movement = 'Churned') / SUM(previous_mrr > 0), 2) AS avg_monthly_churn_pct
FROM customer_month
GROUP BY segment
ORDER BY mrr_lost DESC;
