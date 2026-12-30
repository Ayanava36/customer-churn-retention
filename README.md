# Customer Churn & Revenue Retention

Which customers are likely to leave next month, and which should we call first
to protect the most revenue?

I cleaned 1.9 million rows of subscription data in SQLite, built a churn model
in R, and turned the results into a ranked call list in Tableau.

**Live dashboard:** [Customer Churn and Revenue Retention | Tableau Public](https://public.tableau.com/app/profile/ayanava.mallick/viz/CustomerChurnandRevenueRetention/CustomerChurnRevenueRetention)

![Dashboard](dashboard.png)

**Tools:** SQL (SQLite), R, Tableau

> **The data is synthetic.** An R script generated it, with links between churn and
> things like late support and failed payments built in. The findings show that the
> method works. They are not evidence about a real company.

## Key findings

1. **Losing a few large customers costs as much as losing thousands of small ones.**
   The 184 Enterprise customers who left took about 575,000 in monthly recurring
   revenue (MRR) with them. The 4,401 small ones took about 572,000 in total.
2. **Warning signs add up.** Customers with none left at 1.2% a month. With two,
   it was 11.6%, about nine times higher.
3. **Annual renewals are the danger point.** Churn reached 3.62% in December 2025,
   more than double the usual rate, when the first annual contracts could end.
4. **The model beats a simple rule.** By flagging the riskiest 17% of customers, it
   caught 47.6% of those who left. Flagging the same number with a simple
   warning-sign rule caught 40.5%.

## What I would recommend

1. **Start with the 15 customers on the call list.** They hold about 10% of the
   revenue at risk among the 14,073 customers who could leave next month.
2. **Contact annual customers before they renew,** since that is when they can leave.
3. **Fix late support tickets and failed payments first.** Each one goes with about
   three times the odds of leaving.

## How it works

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 420, "nodeSpacing": 40, "rankSpacing": 35}}}%%
flowchart TD
    A(["Five raw tables, 1.9 million rows"]) --> B["Clean the data in SQL"]
    B --> C{"All five<br/>checks pass?"}
    C -- No --> X(["Stop and fix the data"])
    C -- Yes --> D["Work out each customer's revenue by month"]
    D --> E["Calculate churn rate, GRR and NRR"]
    D --> F["Flag SLA breaches, failed payments and usage drops"]
    F --> G{"Could they leave<br/>next month?"}
    G -- No --> Y(["Do not score"])
    G -- "Yes, past months" --> I["Train on older months, test on the newest six"]
    G -- "Yes, latest month" --> J["Score each customer's chance of leaving"]
    I -- Model --> J
    J --> K["Revenue at risk = chance of leaving x monthly revenue"]
    E --> L(["Tableau dashboard and ranked call list"])
    K --> L
```

| Step | Tool | What it does |
|---|---|---|
| Clean | SQLite | Removes duplicates and unknown customers, fixes dates and segments |
| Measure | SQLite | Calculates monthly churn, gross retention and net retention |
| Predict | R | Logistic regression, tested on the newest six months |
| Show | Tableau | Dashboard with a call list ranked by revenue at risk |

`churn_project.R` runs everything in one go. It also runs five data checks, and
stops if any of them fail.

![What raises the odds of leaving](plots/odds_ratios.png)

The risk scores also hold up on months the model had not seen:

![Predicted and actual churn by risk group](plots/risk_groups.png)

## A closer look at the SQL

This finds who joined, left, upgraded or downgraded, by comparing each customer's
revenue with the month before:

```sql
LAG(mrr, 1, 0) OVER (
  PARTITION BY customer_id
  ORDER BY month_end
) AS previous_mrr
```

If `previous_mrr` is above zero and `mrr` is zero, the customer churned that month.

## Files

| File | What it is |
|---|---|
| `churn_project.R` | The full pipeline: clean, check, measure, predict, export, plot |
| `generate_data.R` | Creates the synthetic data |
| `sql/` | The SQL queries, step by step |
| `plots/` | Charts made in R |

## Run it yourself

1. Run `generate_data.R` to create the five raw CSV files in a `data` folder.
2. Import them into a SQLite database called `churn.db`, using each file name as
   the table name (for example, `raw_customers`).
3. Change the folder path at the top of `churn_project.R`, then run it.

## Definitions

- **Churned:** paying at the end of last month, not paying at the end of this one
- **Gross retention:** share of last month's revenue kept, ignoring upgrades
- **Net retention:** the same, but counting upgrades
- **Warning signs:** an SLA breach, a failed payment, or logins more than 40% below
  the customer's average for the previous three months
- **MRR at risk:** chance of leaving x monthly revenue

## Choices I made

- **No future information.** An SLA breach counts from the month its deadline
  passed, not the month the ticket was opened.
- **Tested on later months.** The model learned from older months and was tested
  on newer ones, as it would be used in practice.
- **Only customers who could leave.** Annual customers are scored only when their
  renewal is due.

## Limits

- Only 7.9% of the customers the model flags leave the next month. It helps decide
  who to call first, and does not predict exactly who will go.
- At that level it still misses about half of the customers who leave.
- Real data would be messier, and results would differ.
