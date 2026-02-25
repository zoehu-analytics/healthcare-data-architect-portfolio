/*
=============================================================================
  DATA PROFILING QUERIES — Pre-Migration Source Assessment
  
  Purpose: Understand data quality, volume, and anomalies in each source
  system BEFORE writing ETL. Results inform transformation rules and set 
  expectations for post-migration validation.
  
  Run against each campus database separately.
=============================================================================
*/

-- =====================================================
-- PROFILE 1: Volume & Date Range per Source
-- Answer: How much data are we migrating? What's the date span?
-- =====================================================
PRINT '=== VOLUME & DATE RANGE PROFILE ===';

-- Memorial
USE MeridianHealth_Memorial;
SELECT
    'Memorial' AS campus,
    'patients' AS table_name,
    COUNT(*) AS total_rows,
    COUNT(DISTINCT mrn) AS distinct_patients,
    NULL AS earliest_date,
    NULL AS latest_date
FROM dbo.patients
UNION ALL
SELECT 'Memorial', 'encounters', COUNT(*), COUNT(DISTINCT mrn),
    CAST(MIN(encounter_date) AS VARCHAR), CAST(MAX(encounter_date) AS VARCHAR)
FROM dbo.encounters
UNION ALL
SELECT 'Memorial', 'billing', COUNT(*), COUNT(DISTINCT encounter_id),
    CAST(MIN(charge_date) AS VARCHAR), CAST(MAX(charge_date) AS VARCHAR)
FROM dbo.billing;


-- =====================================================
-- PROFILE 2: Duplicate Detection
-- Answer: How many duplicate patients exist within each campus?
-- =====================================================
PRINT '=== DUPLICATE PATIENT DETECTION ===';

-- Memorial: Duplicates by MRN
USE MeridianHealth_Memorial;
SELECT
    'Memorial - MRN duplicates' AS check_name,
    COUNT(*) AS duplicate_groups,
    SUM(dup_count - 1) AS excess_rows
FROM (
    SELECT mrn, COUNT(*) AS dup_count
    FROM dbo.patients
    GROUP BY mrn
    HAVING COUNT(*) > 1
) d;

-- Cross-campus: Potential matches (same last name + DOB pattern)
-- This is a simplified preview — full matching runs during ETL
USE MeridianHealth_Memorial;
SELECT TOP 20
    m.mrn AS memorial_mrn,
    m.last_name AS memorial_name,
    m.date_of_birth AS memorial_dob,
    'Potential cross-campus match' AS note
FROM dbo.patients m
WHERE EXISTS (
    SELECT 1 FROM MeridianHealth_Lakeside.dbo.patient_master l
    WHERE UPPER(l.lname) = UPPER(m.last_name)
      AND l.dob = TRY_CAST(m.date_of_birth AS DATE)
)
ORDER BY m.last_name;


-- =====================================================
-- PROFILE 3: Data Completeness (NULL / empty analysis)
-- Answer: Which fields have missing data and how bad is it?
-- =====================================================
PRINT '=== COMPLETENESS PROFILE — Memorial Patients ===';

USE MeridianHealth_Memorial;
SELECT
    COUNT(*) AS total_rows,
    SUM(CASE WHEN mrn IS NULL OR mrn = '' THEN 1 ELSE 0 END) AS mrn_missing,
    SUM(CASE WHEN first_name IS NULL OR first_name = '' THEN 1 ELSE 0 END) AS fname_missing,
    SUM(CASE WHEN last_name IS NULL OR last_name = '' THEN 1 ELSE 0 END) AS lname_missing,
    SUM(CASE WHEN date_of_birth IS NULL OR date_of_birth = '' THEN 1 ELSE 0 END) AS dob_missing,
    SUM(CASE WHEN ssn IS NULL OR ssn = '' THEN 1 ELSE 0 END) AS ssn_missing,
    SUM(CASE WHEN insurance_id IS NULL OR insurance_id = '' THEN 1 ELSE 0 END) AS insurance_missing,
    SUM(CASE WHEN primary_care_doctor IS NULL OR primary_care_doctor = '' THEN 1 ELSE 0 END) AS pcp_missing
FROM dbo.patients;

PRINT '=== COMPLETENESS PROFILE — Memorial Encounters ===';

SELECT
    COUNT(*) AS total_rows,
    SUM(CASE WHEN attending_npi IS NULL OR attending_npi = '' THEN 1 ELSE 0 END) AS npi_missing,
    SUM(CASE WHEN diagnosis_code IS NULL OR diagnosis_code = '' THEN 1 ELSE 0 END) AS dx_missing,
    SUM(CASE WHEN diagnosis_desc IS NULL THEN 1 ELSE 0 END) AS dx_desc_missing,
    SUM(CASE WHEN drg_code IS NULL THEN 1 ELSE 0 END) AS drg_missing,
    SUM(CASE WHEN discharge_date IS NULL THEN 1 ELSE 0 END) AS discharge_missing
FROM dbo.encounters;


-- =====================================================
-- PROFILE 4: ICD-9 vs ICD-10 Code Distribution
-- Answer: How many legacy ICD-9 codes need crosswalking?
-- =====================================================
PRINT '=== ICD CODE VERSION DISTRIBUTION ===';

USE MeridianHealth_Memorial;
SELECT
    CASE
        WHEN encounter_date < '2015-10-01' THEN 'Pre-ICD10 (likely ICD-9)'
        ELSE 'Post-ICD10'
    END AS era,
    COUNT(*) AS encounter_count,
    COUNT(DISTINCT diagnosis_code) AS unique_dx_codes
FROM dbo.encounters
WHERE diagnosis_code IS NOT NULL
GROUP BY
    CASE
        WHEN encounter_date < '2015-10-01' THEN 'Pre-ICD10 (likely ICD-9)'
        ELSE 'Post-ICD10'
    END;


-- =====================================================
-- PROFILE 5: NPI Validity Check
-- Answer: How many provider NPIs are valid 10-digit numbers?
-- =====================================================
PRINT '=== NPI VALIDITY PROFILE ===';

-- Memorial
USE MeridianHealth_Memorial;
SELECT
    'Memorial' AS campus,
    COUNT(DISTINCT attending_npi) AS total_distinct_npis,
    SUM(CASE WHEN attending_npi IS NULL OR attending_npi = '' THEN 1 ELSE 0 END) AS null_or_empty,
    SUM(CASE
        WHEN attending_npi IS NOT NULL
         AND LEN(attending_npi) = 10
         AND attending_npi NOT LIKE '%[^0-9]%'
        THEN 1 ELSE 0 END) AS valid_format,
    SUM(CASE
        WHEN attending_npi IS NOT NULL
         AND (LEN(attending_npi) <> 10 OR attending_npi LIKE '%[^0-9]%')
         AND attending_npi <> ''
        THEN 1 ELSE 0 END) AS invalid_format
FROM dbo.encounters;

-- Riverside (known to have 'N/A' and 'pending' values)
USE MeridianHealth_Riverside;
SELECT
    'Riverside' AS campus,
    COUNT(DISTINCT AttendingNPI) AS total_distinct_npis,
    SUM(CASE WHEN AttendingNPI IS NULL OR AttendingNPI = '' THEN 1 ELSE 0 END) AS null_or_empty,
    SUM(CASE
        WHEN AttendingNPI IS NOT NULL
         AND LEN(AttendingNPI) = 10
         AND AttendingNPI NOT LIKE '%[^0-9]%'
        THEN 1 ELSE 0 END) AS valid_format,
    SUM(CASE
        WHEN AttendingNPI IN ('N/A', 'pending', 'TBD')
        THEN 1 ELSE 0 END) AS placeholder_values
FROM dbo.Visits;


-- =====================================================
-- PROFILE 6: Payer Code Inventory
-- Answer: What payer codes exist and how do they map?
-- =====================================================
PRINT '=== PAYER CODE INVENTORY ===';

SELECT 'Memorial' AS campus, payer_code, payer_name, COUNT(*) AS claim_count
FROM MeridianHealth_Memorial.dbo.billing GROUP BY payer_code, payer_name
UNION ALL
SELECT 'Lakeside', payer_code, NULL, COUNT(*)
FROM MeridianHealth_Lakeside.dbo.charges GROUP BY payer_code
UNION ALL
SELECT 'Riverside', PayerID, PayerName, COUNT(*)
FROM MeridianHealth_Riverside.dbo.Claims GROUP BY PayerID, PayerName
ORDER BY campus, claim_count DESC;


-- =====================================================
-- PROFILE 7: Claim Status Values
-- Answer: What claim statuses exist and do they need standardization?
-- =====================================================
PRINT '=== CLAIM STATUS VALUES ===';

SELECT 'Memorial' AS campus, claim_status, COUNT(*) AS cnt
FROM MeridianHealth_Memorial.dbo.billing GROUP BY claim_status
UNION ALL
SELECT 'Lakeside', status, COUNT(*)
FROM MeridianHealth_Lakeside.dbo.charges GROUP BY status
UNION ALL
SELECT 'Riverside', ClaimStatus, COUNT(*)
FROM MeridianHealth_Riverside.dbo.Claims GROUP BY ClaimStatus
ORDER BY campus, cnt DESC;


-- =====================================================
-- PROFILE 8: Date Format Consistency
-- Answer: Can we reliably parse all date fields?
-- =====================================================
PRINT '=== DATE PARSING SUCCESS RATE ===';

USE MeridianHealth_Memorial;
SELECT
    'Memorial patients.date_of_birth' AS field,
    COUNT(*) AS total,
    SUM(CASE WHEN TRY_CAST(date_of_birth AS DATE) IS NOT NULL THEN 1 ELSE 0 END) AS parseable,
    SUM(CASE WHEN TRY_CAST(date_of_birth AS DATE) IS NULL AND date_of_birth IS NOT NULL THEN 1 ELSE 0 END) AS unparseable
FROM dbo.patients;

PRINT '=== PROFILING COMPLETE ===';
PRINT 'Review results with HIM Director and Revenue Cycle lead before proceeding.';
GO
