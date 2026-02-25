# Performance Tuning Analysis — MeridianHealth EDW

## Query 1: Heart Failure Readmission Rate

### Before (Legacy): ~180 seconds
- **Root cause**: Self-join on `encounters` table using string MRN join. `DATEDIFF` computed for every pair of encounters per patient. No index on `diagnosis_code`, so full table scan for ICD filtering. Mixed ICD-9/ICD-10 codes required listing both.

### After (Star Schema): <2 seconds
- **Columnstore scan** on `fact_encounter` with segment elimination on date range
- ICD-9 codes pre-crosswalked to ICD-10, so `WHERE dx.icd_code = 'I50.9'` is a single-value filter
- `encounter_type_code = 'IP'` replaces `IN ('Inpatient', 'IP')` — single value, better selectivity estimate
- CTE with `ROW_NUMBER()` runs in batch mode on columnstore
- Integer `patient_key` join is ~50x faster than VARCHAR MRN join

**Key takeaway**: The data model does the heavy lifting. Standardizing codes at ETL time means queries are simpler and faster.

---

## Query 2: Revenue by Payer and Department

### Before: ~90 seconds
- Join `billing` to `encounters` on unindexed `encounter_id` INT — generates nested loop with table scan
- `GROUP BY payer_name` has cardinality explosion ('Blue Cross', 'BCBS WA', 'Blue Cross Blue Shield' are all separate groups)

### After: <1 second
- Payer standardized to `ref.payer_master` — clean grouping with `payer_type` for higher-level aggregation
- `patient_balance` is a computed column (no runtime arithmetic)
- Columnstore `ncci_fact_claim` covers all aggregation columns in batch mode
- `collection_rate_pct` calculated once per group, not per row

---

## Query 3: Patient Encounter History

### Before: ~15 seconds
- Correlated subquery `(SELECT SUM(charge_amount) ...)` executes once per encounter row
- String join on MRN between `patients` and `encounters`
- String match on `last_name = 'Johnson'` with no index — full patient table scan

### After: <100ms
- CTE pre-aggregates claims per encounter (single pass), then joins
- Index `ix_fact_encounter_patient_date` provides direct seek by `patient_key`
- Looking up Alice by `patient_key` (integer) via PHI name index is a two-step seek: name → patient_key → encounters
- **EMPI bonus**: This query now shows Alice's encounters from ALL three campuses, not just Memorial

---

## Query 4: Monthly ED Volume

### Before: ~45 seconds
- `WHERE encounter_type IN ('ER', 'ED', 'Emergency Room')` — optimizer can't efficiently use an index with 3 OR values
- `YEAR()` and `MONTH()` functions on `encounter_date` prevent index seek (not SARGable)
- `LIKE 'I2%'` on `diagnosis_code` is a range scan on a string column with no index

### After: <500ms
- `encounter_type_code = 'ED'` — single value, highly selective, enables index seek
- `dim_date.year_number >= 2023` — SARGable filter using pre-computed attribute
- Diagnosis prefix filter joins through `dim_diagnosis`, which has a focused index
- Columnstore batch-mode aggregation processes all matching rows in a single pass

---

## General Tuning Patterns Used

| Pattern | Before | After | Impact |
|---|---|---|---|
| Code standardization at ETL time | Filter on 3-6 string variants | Filter on 1 standard code | Simpler plans, better cardinality estimates |
| Surrogate key joins | VARCHAR joins (10-200 bytes) | INT joins (4 bytes) | ~50x faster hash/nested loop joins |
| Pre-computed date attributes | `YEAR(date)`, `MONTH(date)` in WHERE | `dim_date.year_number` | SARGable → index seeks instead of scans |
| Columnstore for analytics | Row-store full table scans | Batch-mode columnstore scans | 10-100x compression + vectorized execution |
| CTE pre-aggregation | Correlated subqueries per row | Single-pass aggregate then join | O(N) instead of O(N×M) |
| Computed columns | Runtime arithmetic on every row | Pre-defined expression | Correct by construction, indexable |

---

## How to Validate in SSMS

```sql
-- Enable execution statistics
SET STATISTICS IO ON;
SET STATISTICS TIME ON;

-- Run a query

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
```

Compare `logical reads` and `elapsed time` between legacy and EDW queries. The EDW should show 10-100x fewer logical reads due to columnstore compression and targeted index seeks.
