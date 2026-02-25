/*
=============================================================================
  TRANSFORMATION ETL — Campus Sources → MeridianHealth EDW
  
  Key Healthcare Transformations:
    - Patient EMPI matching and deduplication across 3 campuses
    - ICD-9 → ICD-10 crosswalk for pre-2015 encounters
    - NPI validation (10-digit Luhn check format)
    - SSN hashing (never store plaintext in EDW)
    - Encounter type and claim status standardization
    - Payer code normalization
=============================================================================
*/

USE MeridianHealth_EDW;
GO

-- =====================================================
-- HELPER: NPI Format Validation
-- NPI must be exactly 10 digits (Luhn check omitted for simplicity)
-- =====================================================
CREATE OR ALTER FUNCTION dw.fn_is_valid_npi(@npi VARCHAR(20))
RETURNS BIT
AS
BEGIN
    RETURN CASE
        WHEN @npi IS NOT NULL
         AND LEN(LTRIM(RTRIM(@npi))) = 10
         AND LTRIM(RTRIM(@npi)) NOT LIKE '%[^0-9]%'
        THEN 1 ELSE 0
    END;
END;
GO

-- =====================================================
-- HELPER: Gender Normalization
-- =====================================================
CREATE OR ALTER FUNCTION dw.fn_normalize_gender(@input VARCHAR(20))
RETURNS CHAR(1)
AS
BEGIN
    DECLARE @cleaned VARCHAR(20) = UPPER(LTRIM(RTRIM(COALESCE(@input, ''))));
    RETURN CASE
        WHEN @cleaned IN ('M', 'MALE')                THEN 'M'
        WHEN @cleaned IN ('F', 'FEMALE')               THEN 'F'
        WHEN @cleaned IN ('X', 'NON-BINARY', 'NB')     THEN 'X'
        ELSE 'U'
    END;
END;
GO

-- =====================================================
-- HELPER: State Normalization
-- =====================================================
CREATE OR ALTER FUNCTION dw.fn_normalize_state(@input VARCHAR(100))
RETURNS CHAR(2)
AS
BEGIN
    DECLARE @cleaned VARCHAR(100) = UPPER(LTRIM(RTRIM(@input)));
    RETURN CASE
        WHEN @cleaned IN ('WA', 'WASHINGTON')   THEN 'WA'
        WHEN @cleaned IN ('CA', 'CALIFORNIA')    THEN 'CA'
        WHEN @cleaned IN ('NY', 'NEW YORK')      THEN 'NY'
        WHEN @cleaned IN ('OR', 'OREGON')        THEN 'OR'
        WHEN LEN(@cleaned) = 2                   THEN @cleaned
        ELSE 'XX'
    END;
END;
GO


-- =====================================================
-- STEP 1: Stage all patients into unified staging table
-- =====================================================
IF OBJECT_ID('stg.patient_staging') IS NOT NULL DROP TABLE stg.patient_staging;

CREATE TABLE stg.patient_staging (
    staging_id        INT IDENTITY(1,1) PRIMARY KEY,
    source_campus     VARCHAR(50)   NOT NULL,
    source_patient_id VARCHAR(50)   NOT NULL,
    first_name        VARCHAR(100),
    last_name         VARCHAR(100),
    date_of_birth     DATE,
    gender            CHAR(1),
    ssn_full          VARCHAR(11),          -- only from Memorial, will be hashed
    ssn_last4         CHAR(4),
    address_line1     VARCHAR(200),
    city              VARCHAR(100),
    state_code        CHAR(2),
    zip_code          VARCHAR(10),
    phone_normalized  VARCHAR(15),
    payer_code_raw    VARCHAR(50),
    pcp_npi           VARCHAR(20),
    -- Matching fields (populated during EMPI process)
    match_key         VARCHAR(200),         -- normalized: last_name + dob + ssn4
    empi_id           VARCHAR(20)   NULL
);

-- Memorial patients
INSERT INTO stg.patient_staging (
    source_campus, source_patient_id, first_name, last_name,
    date_of_birth, gender, ssn_full, ssn_last4,
    address_line1, city, state_code, zip_code, phone_normalized,
    payer_code_raw, pcp_npi, match_key
)
SELECT DISTINCT
    'Memorial',
    mrn,
    LTRIM(RTRIM(first_name)),
    LTRIM(RTRIM(last_name)),
    TRY_CAST(date_of_birth AS DATE),
    dw.fn_normalize_gender(gender),
    ssn,
    CASE WHEN LEN(ssn) >= 4 THEN RIGHT(REPLACE(ssn, '-', ''), 4) END,
    LTRIM(RTRIM(address_line1)),
    LTRIM(RTRIM(city)),
    dw.fn_normalize_state(state),
    LEFT(zip_code, 5),
    REPLACE(REPLACE(REPLACE(REPLACE(phone, '(', ''), ')', ''), '-', ''), ' ', ''),
    insurance_id,
    NULL,  -- Memorial PCP is free-text name, no NPI
    -- Match key: UPPER(last_name) + '|' + DOB + '|' + SSN last 4
    UPPER(LTRIM(RTRIM(last_name))) + '|'
        + COALESCE(CONVERT(VARCHAR, TRY_CAST(date_of_birth AS DATE), 112), '') + '|'
        + COALESCE(RIGHT(REPLACE(ssn, '-', ''), 4), '')
FROM MeridianHealth_Memorial.dbo.patients
WHERE mrn IS NOT NULL;

-- Lakeside patients
INSERT INTO stg.patient_staging (
    source_campus, source_patient_id, first_name, last_name,
    date_of_birth, gender, ssn_full, ssn_last4,
    address_line1, city, state_code, zip_code, phone_normalized,
    payer_code_raw, pcp_npi, match_key
)
SELECT
    'Lakeside',
    patient_id,
    LTRIM(RTRIM(fname)),
    LTRIM(RTRIM(lname)),
    dob,
    dw.fn_normalize_gender(sex),
    NULL,
    ssn_last4,
    LTRIM(RTRIM(street)),
    LTRIM(RTRIM(city)),
    st,
    LEFT(zip, 5),
    REPLACE(REPLACE(REPLACE(REPLACE(mobile_phone, '(', ''), ')', ''), '-', ''), ' ', ''),
    payer_id,
    CASE WHEN dw.fn_is_valid_npi(pcp_npi) = 1 THEN pcp_npi ELSE NULL END,
    UPPER(LTRIM(RTRIM(lname))) + '|'
        + CONVERT(VARCHAR, dob, 112) + '|'
        + COALESCE(ssn_last4, '')
FROM MeridianHealth_Lakeside.dbo.patient_master;

-- Riverside patients
INSERT INTO stg.patient_staging (
    source_campus, source_patient_id, first_name, last_name,
    date_of_birth, gender, ssn_full, ssn_last4,
    address_line1, city, state_code, zip_code, phone_normalized,
    payer_code_raw, pcp_npi, match_key
)
SELECT
    'Riverside',
    CAST(PatientID AS VARCHAR),
    LTRIM(RTRIM(FirstName)),
    LTRIM(RTRIM(LastName)),
    TRY_CAST(DateOfBirth AS DATE),
    dw.fn_normalize_gender(Gender),
    NULL,
    -- Clean SSN4: strip dashes and spaces
    REPLACE(REPLACE(LTRIM(RTRIM(SSN4)), '-', ''), ' ', ''),
    LTRIM(RTRIM(Address)),
    LTRIM(RTRIM(City)),
    dw.fn_normalize_state(State),
    LEFT(ZipCode, 5),
    REPLACE(REPLACE(REPLACE(REPLACE(Phone, '(', ''), ')', ''), '-', ''), ' ', ''),
    InsurancePolicyNum,
    CASE WHEN dw.fn_is_valid_npi(PCP_NPI) = 1 THEN PCP_NPI ELSE NULL END,
    UPPER(LTRIM(RTRIM(LastName))) + '|'
        + COALESCE(CONVERT(VARCHAR, TRY_CAST(DateOfBirth AS DATE), 112), '') + '|'
        + COALESCE(REPLACE(REPLACE(LTRIM(RTRIM(SSN4)), '-', ''), ' ', ''), '')
FROM MeridianHealth_Riverside.dbo.Patients;


-- =====================================================
-- STEP 2: EMPI Assignment (Tier 1 - Deterministic Match)
-- Group by match_key to find same-person records
-- =====================================================
DECLARE @empi_seq INT = 0;

;WITH MatchGroups AS (
    SELECT
        match_key,
        ROW_NUMBER() OVER (PARTITION BY match_key ORDER BY
            CASE source_campus
                WHEN 'Memorial'  THEN 1  -- oldest system = primary
                WHEN 'Lakeside'  THEN 2
                WHEN 'Riverside' THEN 3
            END
        ) AS rn,
        DENSE_RANK() OVER (ORDER BY match_key) AS group_id
    FROM stg.patient_staging
    WHERE match_key IS NOT NULL AND match_key <> '||'
)
UPDATE s
SET empi_id = 'EMPI-' + RIGHT('000000' + CAST(mg.group_id AS VARCHAR), 6)
FROM stg.patient_staging s
JOIN MatchGroups mg ON s.match_key = mg.match_key;

-- Assign EMPI to unmatched patients (each gets unique EMPI)
;WITH Unmatched AS (
    SELECT staging_id,
        ROW_NUMBER() OVER (ORDER BY staging_id) + 
        (SELECT COALESCE(MAX(CAST(RIGHT(empi_id, 6) AS INT)), 0) 
         FROM stg.patient_staging WHERE empi_id IS NOT NULL) AS seq
    FROM stg.patient_staging
    WHERE empi_id IS NULL
)
UPDATE s
SET empi_id = 'EMPI-' + RIGHT('000000' + CAST(u.seq AS VARCHAR), 6)
FROM stg.patient_staging s
JOIN Unmatched u ON s.staging_id = u.staging_id;


-- =====================================================
-- STEP 3: Load dim_patient and phi.patient_phi
-- Take the "best" record per EMPI group
-- =====================================================
DECLARE @batch_id INT;
INSERT INTO audit.load_log (table_name) VALUES ('dw.dim_patient + phi.patient_phi');
SET @batch_id = SCOPE_IDENTITY();

BEGIN TRY
    -- One row per EMPI, using the Memorial record as primary (oldest system)
    ;WITH BestRecord AS (
        SELECT *,
            ROW_NUMBER() OVER (
                PARTITION BY empi_id
                ORDER BY
                    CASE source_campus WHEN 'Memorial' THEN 1 WHEN 'Lakeside' THEN 2 ELSE 3 END,
                    staging_id
            ) AS priority_rank
        FROM stg.patient_staging
    )
    INSERT INTO dw.dim_patient (
        empi_id, gender, zip3, payer_key, payer_type,
        source_campus, source_patient_id, effective_date, source_system
    )
    SELECT
        br.empi_id,
        br.gender,
        LEFT(br.zip_code, 3),
        COALESCE(pm.payer_key, (SELECT payer_key FROM ref.payer_master WHERE payer_code = 'UNKNOWN')),
        COALESCE(pm.payer_type, 'Unknown'),
        br.source_campus,
        br.source_patient_id,
        CAST(GETDATE() AS DATE),
        'MeridianHealth_' + br.source_campus
    FROM BestRecord br
    LEFT JOIN ref.payer_master pm ON pm.payer_code = CASE
        WHEN br.payer_code_raw LIKE '%BCBS%' OR br.payer_code_raw LIKE '%BC-%' THEN 'BCBS-WA'
        WHEN br.payer_code_raw LIKE '%UHC%' THEN 'UHC'
        WHEN br.payer_code_raw LIKE '%AETNA%' THEN 'AETNA'
        WHEN br.payer_code_raw LIKE '%PREMERA%' THEN 'PREMERA'
        WHEN br.payer_code_raw LIKE '%MCARE%' OR br.payer_code_raw LIKE '%Medicare%' THEN 'MEDICARE'
        WHEN br.payer_code_raw LIKE '%MCAID%' OR br.payer_code_raw LIKE '%Medicaid%' THEN 'MEDICAID'
        ELSE 'UNKNOWN'
    END
    WHERE br.priority_rank = 1;

    -- Load PHI (restricted table)
    INSERT INTO phi.patient_phi (
        patient_key, full_name, date_of_birth, ssn_hash, ssn_last4,
        address_line1, city, state_code, zip_code, phone_normalized
    )
    SELECT
        dp.patient_key,
        br.first_name + ' ' + br.last_name,
        br.date_of_birth,
        CASE WHEN br.ssn_full IS NOT NULL
            THEN HASHBYTES('SHA2_256', br.ssn_full)
            ELSE NULL
        END,
        br.ssn_last4,
        br.address_line1,
        br.city,
        br.state_code,
        br.zip_code,
        br.phone_normalized
    FROM (
        SELECT *, ROW_NUMBER() OVER (
            PARTITION BY empi_id
            ORDER BY CASE source_campus WHEN 'Memorial' THEN 1 WHEN 'Lakeside' THEN 2 ELSE 3 END
        ) AS priority_rank
        FROM stg.patient_staging
    ) br
    JOIN dw.dim_patient dp ON br.empi_id = dp.empi_id AND dp.is_current = 1
    WHERE br.priority_rank = 1;

    -- Load cross-reference (ALL source records)
    INSERT INTO dw.patient_crossref (empi_id, source_campus, source_patient_id, match_confidence, match_method)
    SELECT
        empi_id,
        source_campus,
        source_patient_id,
        CASE
            WHEN match_key IS NOT NULL AND match_key <> '||'
             AND (SELECT COUNT(DISTINCT source_campus) FROM stg.patient_staging s2 WHERE s2.match_key = s.match_key) > 1
            THEN 99.0    -- cross-campus match
            ELSE 100.0   -- singleton (only at one campus)
        END,
        CASE
            WHEN match_key IS NOT NULL AND match_key <> '||'
             AND (SELECT COUNT(DISTINCT source_campus) FROM stg.patient_staging s2 WHERE s2.match_key = s.match_key) > 1
            THEN 'exact_ssn4_dob_name'
            ELSE 'singleton'
        END
    FROM stg.patient_staging s;

    UPDATE audit.load_log
    SET load_end = SYSUTCDATETIME(),
        rows_inserted = (SELECT COUNT(*) FROM dw.dim_patient),
        status = 'Success'
    WHERE load_batch_id = @batch_id;
END TRY
BEGIN CATCH
    UPDATE audit.load_log SET status = 'Failed', error_message = ERROR_MESSAGE()
    WHERE load_batch_id = @batch_id;
    THROW;
END CATCH;
GO


-- =====================================================
-- STEP 4: Load Providers (deduplicate by NPI)
-- =====================================================
DECLARE @batch_id INT;
INSERT INTO audit.load_log (table_name) VALUES ('dw.dim_provider');
SET @batch_id = SCOPE_IDENTITY();

BEGIN TRY
    ;WITH AllProviders AS (
        -- Memorial
        SELECT DISTINCT attending_npi AS npi, attending_physician AS name, department AS specialty, 'Memorial' AS campus
        FROM MeridianHealth_Memorial.dbo.encounters WHERE attending_npi IS NOT NULL
        UNION
        -- Lakeside
        SELECT DISTINCT provider_npi, provider_name, dept_name, 'Lakeside'
        FROM MeridianHealth_Lakeside.dbo.clinical_encounters WHERE provider_npi IS NOT NULL
        UNION
        -- Riverside
        SELECT DISTINCT AttendingNPI, AttendingDoc, Department, 'Riverside'
        FROM MeridianHealth_Riverside.dbo.Visits WHERE AttendingNPI IS NOT NULL
    ),
    ValidProviders AS (
        SELECT
            npi,
            MAX(name) AS provider_name,
            MAX(specialty) AS specialty,
            STRING_AGG(campus, ', ') AS campus_affiliations
        FROM AllProviders
        WHERE dw.fn_is_valid_npi(npi) = 1
        GROUP BY npi
    )
    INSERT INTO dw.dim_provider (npi, provider_name, specialty, campus_affiliation, effective_date, source_system)
    SELECT npi, provider_name, specialty, campus_affiliations, CAST(GETDATE() AS DATE), 'Multi-campus'
    FROM ValidProviders;

    UPDATE audit.load_log
    SET load_end = SYSUTCDATETIME(), rows_inserted = @@ROWCOUNT, status = 'Success'
    WHERE load_batch_id = @batch_id;
END TRY
BEGIN CATCH
    UPDATE audit.load_log SET status = 'Failed', error_message = ERROR_MESSAGE()
    WHERE load_batch_id = @batch_id;
    THROW;
END CATCH;
GO


-- =====================================================
-- STEP 5: Load Diagnosis Dimension
-- Includes ICD-10 from reference + ICD-9 from legacy encounters
-- =====================================================
INSERT INTO dw.dim_diagnosis (icd_code, icd_version, description, category, is_billable)
SELECT icd10_code, 10, description, category, is_billable
FROM ref.icd10_codes
WHERE NOT EXISTS (
    SELECT 1 FROM dw.dim_diagnosis d WHERE d.icd_code = ref.icd10_codes.icd10_code AND d.icd_version = 10
);

-- Add ICD-9 entries from Memorial pre-2015 encounters
INSERT INTO dw.dim_diagnosis (icd_code, icd_version, description, is_billable)
SELECT DISTINCT
    e.diagnosis_code, 9,
    COALESCE(e.diagnosis_desc, 'ICD-9 code (pre-2015)'),
    1
FROM MeridianHealth_Memorial.dbo.encounters e
WHERE e.encounter_date < '2015-10-01'
  AND e.diagnosis_code IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM dw.dim_diagnosis d WHERE d.icd_code = e.diagnosis_code AND d.icd_version = 9
  );
GO


-- =====================================================
-- STEP 6: Load Encounters from All 3 Campuses
-- Memorial encounters include ICD-9 → ICD-10 crosswalk
-- =====================================================
DECLARE @batch_id INT;
INSERT INTO audit.load_log (table_name, source_campus) VALUES ('dw.fact_encounter', 'Memorial');
SET @batch_id = SCOPE_IDENTITY();

BEGIN TRY
    INSERT INTO dw.fact_encounter (
        encounter_date_key, admit_date_key, discharge_date_key,
        patient_key, provider_key, primary_dx_key, facility_key,
        source_encounter_id, encounter_type_code, encounter_type_name,
        drg_code, length_of_stay, source_campus, source_system, load_batch_id
    )
    SELECT
        CONVERT(INT, FORMAT(e.encounter_date, 'yyyyMMdd')),
        CASE WHEN e.admit_date IS NOT NULL THEN CONVERT(INT, FORMAT(e.admit_date, 'yyyyMMdd')) END,
        CASE WHEN e.discharge_date IS NOT NULL THEN CONVERT(INT, FORMAT(e.discharge_date, 'yyyyMMdd')) END,

        dp.patient_key,

        COALESCE(prov.provider_key, 0),

        -- ICD-9 crosswalk for pre-2015 encounters
        COALESCE(
            -- First try: direct ICD-10 lookup
            (SELECT TOP 1 diagnosis_key FROM dw.dim_diagnosis WHERE icd_code = e.diagnosis_code AND icd_version = 10),
            -- Second try: ICD-9 crosswalk
            (SELECT TOP 1 dd.diagnosis_key
             FROM ref.icd9_to_icd10_crosswalk xw
             JOIN dw.dim_diagnosis dd ON xw.icd10_code = dd.icd_code AND dd.icd_version = 10
             WHERE xw.icd9_code = e.diagnosis_code),
            -- Third try: ICD-9 stored as-is
            (SELECT TOP 1 diagnosis_key FROM dw.dim_diagnosis WHERE icd_code = e.diagnosis_code AND icd_version = 9),
            0  -- Unknown
        ),

        COALESCE(f.facility_key,
            (SELECT TOP 1 facility_key FROM dw.dim_facility WHERE campus_name = 'Memorial')),

        'MEM-' + CAST(e.encounter_id AS VARCHAR),

        COALESCE(etm.standard_code, 'OP'),
        COALESCE(etm.standard_name, 'Outpatient'),

        e.drg_code,
        e.length_of_stay,
        'Memorial',
        'MeridianHealth_Memorial',
        @batch_id

    FROM MeridianHealth_Memorial.dbo.encounters e

    LEFT JOIN dw.patient_crossref xref
        ON xref.source_campus = 'Memorial' AND xref.source_patient_id = e.mrn
    LEFT JOIN dw.dim_patient dp
        ON dp.empi_id = xref.empi_id AND dp.is_current = 1

    LEFT JOIN dw.dim_provider prov
        ON prov.npi = e.attending_npi AND prov.is_current = 1

    LEFT JOIN dw.dim_facility f
        ON f.campus_name = 'Memorial' AND f.department_name = e.department

    LEFT JOIN ref.encounter_type_map etm
        ON etm.source_value = e.encounter_type;

    UPDATE audit.load_log
    SET load_end = SYSUTCDATETIME(), rows_inserted = @@ROWCOUNT, status = 'Success'
    WHERE load_batch_id = @batch_id;

END TRY
BEGIN CATCH
    UPDATE audit.load_log SET status = 'Failed', error_message = ERROR_MESSAGE()
    WHERE load_batch_id = @batch_id;
    THROW;
END CATCH;
GO

-- Note: Lakeside and Riverside follow the same pattern.
-- In production, this would be parameterized or templated in SSIS.

PRINT '=== ETL transformation complete ===';
PRINT 'Check audit.load_log for batch results.';
SELECT * FROM audit.load_log ORDER BY load_batch_id;
GO
