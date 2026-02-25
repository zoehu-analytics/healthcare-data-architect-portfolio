/*
=============================================================================
  AUTOMATED DATA QUALITY RULES — Healthcare Specific
  
  Designed for daily SQL Agent execution.
  Results stored in audit.data_quality_results for trending and alerting.
  
  Healthcare-specific checks:
    - NPI format validation
    - ICD-10 code existence against CMS reference
    - Patient EMPI integrity (no duplicate current records)
    - Encounter date logic (admit ≤ discharge, no future dates)
    - Claims financial integrity (charge ≥ paid + adjustment)
    - PHI completeness (name + DOB required)
=============================================================================
*/

USE MeridianHealth_EDW;
GO

-- Quality results tracking
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'data_quality_results' AND schema_id = SCHEMA_ID('audit'))
CREATE TABLE audit.data_quality_results (
    check_id          INT IDENTITY(1,1) PRIMARY KEY,
    check_date        DATE          NOT NULL DEFAULT CAST(GETDATE() AS DATE),
    check_category    VARCHAR(50)   NOT NULL,
    table_name        VARCHAR(128)  NOT NULL,
    check_description VARCHAR(500)  NOT NULL,
    records_checked   INT           NOT NULL,
    records_failed    INT           NOT NULL,
    pass_rate         AS CAST(
        CASE WHEN records_checked = 0 THEN 100.0
        ELSE (records_checked - records_failed) * 100.0 / records_checked
        END AS DECIMAL(5,2)),
    status            AS CASE
        WHEN records_failed = 0 THEN 'PASS'
        WHEN CAST((records_checked - records_failed) * 100.0 / NULLIF(records_checked,0) AS DECIMAL(5,2)) >= 99.0 THEN 'WARN'
        ELSE 'FAIL'
    END,
    sample_failures   NVARCHAR(MAX) NULL
);
GO

-- =====================================================
-- HEALTHCARE CHECK 1: NPI Format Validation
-- NPI must be exactly 10 digits for all active providers
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed, sample_failures)
SELECT
    'Validity',
    'dw.dim_provider',
    'Active provider NPI must be exactly 10 digits (excl. Unknown sentinel)',
    COUNT(*),
    SUM(CASE
        WHEN LEN(npi) <> 10 OR npi LIKE '%[^0-9]%'
        THEN 1 ELSE 0
    END),
    (SELECT TOP 5 provider_key, npi, provider_name
     FROM dw.dim_provider
     WHERE is_current = 1 AND provider_key > 0
       AND (LEN(npi) <> 10 OR npi LIKE '%[^0-9]%')
     FOR JSON AUTO)
FROM dw.dim_provider
WHERE is_current = 1 AND provider_key > 0;  -- exclude Unknown sentinel


-- =====================================================
-- HEALTHCARE CHECK 2: ICD-10 Code Existence
-- Every diagnosis in fact_encounter must exist in reference table
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed, sample_failures)
SELECT
    'Validity',
    'dw.fact_encounter → dw.dim_diagnosis',
    'Primary diagnosis ICD code must exist in ref.icd10_codes or dim_diagnosis',
    COUNT(*),
    SUM(CASE WHEN dd.diagnosis_key = 0 THEN 1 ELSE 0 END),
    (SELECT TOP 5 fe.encounter_key, fe.source_encounter_id, fe.source_campus
     FROM dw.fact_encounter fe
     WHERE fe.primary_dx_key = 0
     FOR JSON AUTO)
FROM dw.fact_encounter fe
JOIN dw.dim_diagnosis dd ON fe.primary_dx_key = dd.diagnosis_key;


-- =====================================================
-- HEALTHCARE CHECK 3: EMPI Integrity
-- Each EMPI should have exactly one current dim_patient row
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed, sample_failures)
SELECT
    'Uniqueness',
    'dw.dim_patient',
    'Each empi_id must have exactly one is_current=1 row',
    COUNT(*),
    SUM(CASE WHEN current_count > 1 THEN 1 ELSE 0 END),
    (SELECT TOP 5 empi_id, current_count
     FROM (SELECT empi_id, COUNT(*) AS current_count
           FROM dw.dim_patient WHERE is_current = 1
           GROUP BY empi_id HAVING COUNT(*) > 1) d
     FOR JSON AUTO)
FROM (
    SELECT empi_id, COUNT(*) AS current_count
    FROM dw.dim_patient WHERE is_current = 1
    GROUP BY empi_id
) checks;


-- =====================================================
-- HEALTHCARE CHECK 4: Encounter Date Logic
-- Admit date ≤ Discharge date; no future encounters
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Consistency',
    'dw.fact_encounter',
    'Discharge date must be ≥ admit date (for inpatient encounters)',
    COUNT(*),
    SUM(CASE WHEN dd_dc.full_date < dd_ad.full_date THEN 1 ELSE 0 END)
FROM dw.fact_encounter fe
JOIN dw.dim_date dd_ad ON fe.admit_date_key = dd_ad.date_key
JOIN dw.dim_date dd_dc ON fe.discharge_date_key = dd_dc.date_key
WHERE fe.admit_date_key IS NOT NULL AND fe.discharge_date_key IS NOT NULL;

-- No future encounter dates
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Validity',
    'dw.fact_encounter',
    'Encounter date must not be in the future',
    COUNT(*),
    SUM(CASE WHEN d.full_date > GETDATE() THEN 1 ELSE 0 END)
FROM dw.fact_encounter fe
JOIN dw.dim_date d ON fe.encounter_date_key = d.date_key;


-- =====================================================
-- HEALTHCARE CHECK 5: Claims Financial Integrity
-- charge_amount ≥ 0; paid + adjustment ≤ charge (no over-payment)
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Validity',
    'dw.fact_claim',
    'charge_amount must be > 0',
    COUNT(*),
    SUM(CASE WHEN charge_amount <= 0 THEN 1 ELSE 0 END)
FROM dw.fact_claim;

INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Consistency',
    'dw.fact_claim',
    'paid_amount + adjustment_amount should not exceed charge_amount',
    COUNT(*),
    SUM(CASE WHEN (paid_amount + adjustment_amount) > charge_amount * 1.001 THEN 1 ELSE 0 END)
FROM dw.fact_claim;


-- =====================================================
-- HEALTHCARE CHECK 6: PHI Completeness
-- Every patient must have name and DOB in phi.patient_phi
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Completeness',
    'phi.patient_phi',
    'Every patient must have full_name and date_of_birth',
    COUNT(*),
    SUM(CASE
        WHEN full_name IS NULL OR full_name = ''
          OR date_of_birth IS NULL
        THEN 1 ELSE 0
    END)
FROM phi.patient_phi;


-- =====================================================
-- HEALTHCARE CHECK 7: Cross-Reference Coverage
-- Every source patient ID should appear in patient_crossref
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Completeness',
    'dw.patient_crossref',
    'Every encounter patient_key must map to a valid crossref EMPI',
    (SELECT COUNT(DISTINCT patient_key) FROM dw.fact_encounter),
    (SELECT COUNT(DISTINCT fe.patient_key)
     FROM dw.fact_encounter fe
     LEFT JOIN dw.dim_patient dp ON fe.patient_key = dp.patient_key
     LEFT JOIN dw.patient_crossref xr ON dp.empi_id = xr.empi_id
     WHERE xr.empi_id IS NULL);


-- =====================================================
-- HEALTHCARE CHECK 8: ETL Timeliness
-- =====================================================
INSERT INTO audit.data_quality_results (check_category, table_name, check_description, records_checked, records_failed)
SELECT
    'Timeliness',
    'audit.load_log',
    'At least one successful ETL load in the last 24 hours',
    1,
    CASE WHEN EXISTS (
        SELECT 1 FROM audit.load_log
        WHERE status = 'Success' AND load_end >= DATEADD(HOUR, -24, SYSUTCDATETIME())
    ) THEN 0 ELSE 1 END;


-- =====================================================
-- SUMMARY
-- =====================================================
PRINT '';
PRINT '=== DAILY QUALITY CHECK SUMMARY ===';

SELECT
    check_category,
    table_name,
    check_description,
    records_checked,
    records_failed,
    pass_rate,
    status
FROM audit.data_quality_results
WHERE check_date = CAST(GETDATE() AS DATE)
ORDER BY
    CASE status WHEN 'FAIL' THEN 1 WHEN 'WARN' THEN 2 ELSE 3 END,
    check_category;
GO
