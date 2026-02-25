/*
=============================================================================
  OPTIMIZED QUERIES — Against MeridianHealth EDW Star Schema
  
  Each corresponds to its "before" version in slow_queries_before.sql.
=============================================================================
*/

USE MeridianHealth_EDW;
GO

-- =====================================================
-- QUERY 1 (OPTIMIZED): Heart Failure 30-Day Readmission Rate
-- Before: ~180s | After: <2s
-- 
-- Why faster:
--   - Integer date_key joins (vs string date comparison)
--   - Standardized encounter_type_code = 'IP' (vs 6 variants)
--   - ICD-9 already crosswalked to ICD-10 (single code to filter)
--   - Columnstore scan with batch-mode windowing
-- =====================================================
;WITH HF_Admissions AS (
    SELECT
        fe.patient_key,
        fe.encounter_key,
        d_dc.full_date AS discharge_date,
        ROW_NUMBER() OVER (
            PARTITION BY fe.patient_key
            ORDER BY d_enc.full_date
        ) AS admission_seq
    FROM dw.fact_encounter fe
    JOIN dw.dim_diagnosis dx    ON fe.primary_dx_key = dx.diagnosis_key
    JOIN dw.dim_date d_enc      ON fe.encounter_date_key = d_enc.date_key
    JOIN dw.dim_date d_dc       ON fe.discharge_date_key = d_dc.date_key
    WHERE dx.icd_code = 'I50.9'                    -- unified ICD-10
      AND fe.encounter_type_code = 'IP'            -- single standard code
      AND fe.discharge_date_key IS NOT NULL
),
Readmissions AS (
    SELECT
        a1.patient_key,
        a1.encounter_key AS initial_encounter,
        a2.encounter_key AS readmit_encounter,
        DATEDIFF(DAY, a1.discharge_date, d2.full_date) AS days_to_readmit
    FROM HF_Admissions a1
    JOIN dw.fact_encounter a2 ON a1.patient_key = a2.patient_key
        AND a2.encounter_key <> a1.encounter_key
        AND a2.encounter_type_code IN ('IP', 'ED')
    JOIN dw.dim_date d2 ON a2.encounter_date_key = d2.date_key
    WHERE DATEDIFF(DAY, a1.discharge_date, d2.full_date) BETWEEN 1 AND 30
)
SELECT
    COUNT(DISTINCT hf.patient_key) AS hf_patients,
    COUNT(DISTINCT r.patient_key) AS readmitted_within_30d,
    CAST(COUNT(DISTINCT r.patient_key) * 100.0 
        / NULLIF(COUNT(DISTINCT hf.patient_key), 0)
        AS DECIMAL(5,2)) AS readmission_rate_pct
FROM HF_Admissions hf
LEFT JOIN Readmissions r ON hf.patient_key = r.patient_key;


-- =====================================================
-- QUERY 2 (OPTIMIZED): Revenue by Payer and Department
-- Before: ~90s | After: <1s
--
-- Why faster:
--   - Integer FK joins throughout
--   - Payer already standardized (no string grouping variants)
--   - patient_balance is a computed column
--   - Columnstore covers all needed columns
-- =====================================================
SELECT
    fac.department_name,
    fac.campus_name,
    pm.payer_name,
    pm.payer_type,
    SUM(fc.charge_amount)       AS total_charges,
    SUM(fc.paid_amount)         AS total_payments,
    SUM(fc.adjustment_amount)   AS total_adjustments,
    SUM(fc.patient_balance)     AS outstanding_balance,
    COUNT(*)                    AS claim_count,
    CAST(SUM(fc.paid_amount) * 100.0 / NULLIF(SUM(fc.charge_amount), 0)
        AS DECIMAL(5,2))        AS collection_rate_pct
FROM dw.fact_claim fc
JOIN dw.dim_facility fac   ON fc.facility_key = fac.facility_key
JOIN ref.payer_master pm   ON fc.payer_key = pm.payer_key
GROUP BY fac.department_name, fac.campus_name, pm.payer_name, pm.payer_type
ORDER BY total_charges DESC;


-- =====================================================
-- QUERY 3 (OPTIMIZED): Patient Encounter History
-- Before: ~15s | After: <100ms
--
-- Why faster:
--   - Integer patient_key lookup (vs string name search + string join)
--   - Pre-joined claims as aggregated subquery (vs correlated per row)
--   - EMPI provides unified view across ALL campuses
-- =====================================================
;WITH PatientClaims AS (
    SELECT encounter_key, SUM(charge_amount) AS total_charges
    FROM dw.fact_claim
    GROUP BY encounter_key
)
SELECT
    phi.full_name,
    d.full_date             AS encounter_date,
    fe.encounter_type_name,
    fe.source_campus,
    fac.department_name,
    dx.icd_code,
    dx.description          AS diagnosis,
    prov.provider_name,
    fe.length_of_stay,
    pc.total_charges
FROM dw.fact_encounter fe
JOIN dw.dim_patient dp       ON fe.patient_key = dp.patient_key
JOIN phi.patient_phi phi     ON dp.patient_key = phi.patient_key
JOIN dw.dim_date d           ON fe.encounter_date_key = d.date_key
JOIN dw.dim_diagnosis dx     ON fe.primary_dx_key = dx.diagnosis_key
JOIN dw.dim_provider prov    ON fe.provider_key = prov.provider_key
JOIN dw.dim_facility fac     ON fe.facility_key = fac.facility_key
LEFT JOIN PatientClaims pc   ON fe.encounter_key = pc.encounter_key
WHERE phi.full_name = 'Alice Johnson'
ORDER BY d.full_date DESC;


-- =====================================================
-- QUERY 4 (OPTIMIZED): Monthly ED Volume with Cardiac Cases
-- Before: ~45s | After: <500ms
--
-- Why faster:
--   - encounter_type_code = 'ED' (single value, not 3 variants)
--   - Pre-built month/year in dim_date (no YEAR()/MONTH() functions)
--   - Diagnosis filtering on ICD code prefix using dim_diagnosis join
--   - Columnstore batch-mode aggregation
-- =====================================================
SELECT
    d.year_number,
    d.month_number,
    d.month_name,
    COUNT(*)                AS ed_visits,
    AVG(CAST(fe.length_of_stay AS DECIMAL(5,1))) AS avg_los_days,
    COUNT(CASE WHEN dx.icd_code LIKE 'I2%' THEN 1 END) AS cardiac_cases,
    COUNT(DISTINCT fe.patient_key) AS unique_patients
FROM dw.fact_encounter fe
JOIN dw.dim_date d       ON fe.encounter_date_key = d.date_key
JOIN dw.dim_diagnosis dx ON fe.primary_dx_key = dx.diagnosis_key
WHERE fe.encounter_type_code = 'ED'
  AND d.year_number >= 2023
GROUP BY d.year_number, d.month_number, d.month_name
ORDER BY d.year_number, d.month_number;


-- =====================================================
-- BONUS: Executive Dashboard — CMS Quality Metrics Starter
-- Demonstrates complex healthcare analytics on star schema
-- =====================================================
SELECT
    d.fiscal_year,
    d.quarter_name,
    
    -- Volume
    COUNT(DISTINCT fe.encounter_key) AS total_encounters,
    COUNT(DISTINCT CASE WHEN fe.encounter_type_code = 'IP' THEN fe.encounter_key END) AS inpatient,
    COUNT(DISTINCT CASE WHEN fe.encounter_type_code = 'ED' THEN fe.encounter_key END) AS ed_visits,
    
    -- Unique patients
    COUNT(DISTINCT fe.patient_key) AS unique_patients,
    
    -- Average LOS (inpatient only)
    AVG(CASE WHEN fe.encounter_type_code = 'IP' THEN CAST(fe.length_of_stay AS DECIMAL) END)
        AS avg_los_inpatient,
    
    -- Financial
    SUM(fc.charge_amount) AS total_charges,
    SUM(fc.paid_amount) AS total_collected,
    CAST(SUM(fc.paid_amount) * 100.0 / NULLIF(SUM(fc.charge_amount), 0)
        AS DECIMAL(5,2)) AS collection_rate_pct,
    
    -- Denial rate
    CAST(SUM(CASE WHEN fc.claim_status = 'Denied' THEN 1 ELSE 0 END) * 100.0
        / NULLIF(COUNT(fc.claim_key), 0) AS DECIMAL(5,2)) AS denial_rate_pct

FROM dw.fact_encounter fe
JOIN dw.dim_date d       ON fe.encounter_date_key = d.date_key
LEFT JOIN dw.fact_claim fc ON fe.encounter_key = fc.encounter_key
GROUP BY d.fiscal_year, d.quarter_name, d.fiscal_quarter
ORDER BY d.fiscal_year, d.fiscal_quarter;
