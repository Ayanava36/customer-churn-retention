DROP TABLE IF EXISTS clean_payments;

CREATE TABLE clean_payments AS
SELECT DISTINCT
  p.payment_id,
  p.customer_id,
  p.payment_date,
  CAST(p.amount AS REAL) AS amount,
  p.status
FROM raw_payments AS p
JOIN clean_customers AS c
  ON c.customer_id = p.customer_id;

SELECT
  COUNT(*)                                        AS total_rows,
  COUNT(*) - COUNT(DISTINCT payment_id)           AS duplicates,
  SUM(customer_id NOT IN (SELECT customer_id
                          FROM clean_customers))  AS unknown_customers,
  SUM(status = 'failed')                          AS failed_payments
FROM clean_payments;
