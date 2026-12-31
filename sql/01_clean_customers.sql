DROP TABLE IF EXISTS clean_customers;

CREATE TABLE clean_customers AS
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
WHERE rn = 1;
SELECT
  COUNT(*)                         AS total_rows,
  COUNT(DISTINCT customer_id)      AS unique_customers,
  COUNT(DISTINCT segment)          AS segments,
  SUM(signup_date LIKE '%/%')      AS bad_dates,
  SUM(region IS NULL OR region='') AS blank_regions
FROM clean_customers;
