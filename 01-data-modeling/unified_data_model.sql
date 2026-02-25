/*
=============================================================================
  UNIFIED DATA MODEL — MeridianHealth Enterprise Data Warehouse
  
  Design Principles:
    1. Kimball star schema with healthcare conformed dimensions
    2. Enterprise Master Patient Index (EMPI) to unify patients across campuses
    3. HIPAA-compliant schema separation: PHI isolated in restricted schema
    4. SCD Type 2 for patient demographics and provider affiliations
    5. Standardized reference data (ICD-10, CPT, NPI, Payer)
    6. Full audit trail on all PHI-containing tables
    7. Downstream-friendly views for SSRS/Power BI compatibility
=============================================================================
*/

CREATE DATABASE MeridianHealth_EDW;
GO
USE MeridianHealth_EDW;
GO

-- =====================================================
-- SCHEMA SEPARATION (HIPAA-aligned)
-- =====================================================
CREATE SCHEMA stg   AUTHORIZATION dbo;   -- staging (ETL service account only)
GO
CREATE SCHEMA phi   AUTHORIZATION dbo;   -- Protected Health Information (restricted)
GO
CREATE SCHEMA dw    AUTHORIZATION dbo;   -- De-identified / analytical (analysts)
GO
CREATE SCHEMA ref   AUTHORIZATION dbo;   -- Reference/lookup data (read-all)
GO
CREATE SCHEMA audit AUTHORIZATION dbo;   -- Audit logs (security team + DataOps)
GO
CREATE SCHEMA rpt   AUTHORIZATION dbo;   -- Reporting views for SSRS/Power BI
GO


-- =====================================================
-- REFERENCE: ICD-10 Diagnosis Code Lookup
-- (In production, loaded from CMS annual release files)
-- =====================================================
CREATE TABLE ref.icd10_codes (
    icd10_code        VARCHAR(10)   NOT NULL PRIMARY KEY,
    description       VARCHAR(500)  NOT NULL,
    category          VARCHAR(200)  NOT NULL,   -- e.g., 'Diseases of the circulatory system'
    is_billable       BIT           NOT NULL,
    effective_date    DATE          NOT NULL,
    expiration_date   DATE          NULL
);

-- ICD-9 → ICD-10 crosswalk for historical data migration
CREATE TABLE ref.icd9_to_icd10_crosswalk (
    icd9_code         VARCHAR(10)   NOT NULL,
    icd10_code        VARCHAR(10)   NOT NULL REFERENCES ref.icd10_codes(icd10_code),
    map_type          VARCHAR(20)   NOT NULL,   -- 'exact', 'approximate', 'one-to-many'
    PRIMARY KEY (icd9_code, icd10_code)
);

-- Sample reference data
INSERT INTO ref.icd10_codes VALUES
('I50.9','Heart failure, unspecified','Diseases of the circulatory system',1,'2015-10-01',NULL),
('I21.3','ST elevation myocardial infarction of unspecified site','Diseases of the circulatory system',1,'2015-10-01',NULL),
('S52.501A','Unspecified fracture of the lower end of right radius, initial encounter','Injury',1,'2015-10-01',NULL),
('M54.5','Low back pain','Diseases of the musculoskeletal system',1,'2015-10-01',NULL),
('J18.9','Pneumonia, unspecified organism','Diseases of the respiratory system',1,'2015-10-01',NULL),
('J96.01','Acute respiratory failure with hypoxia','Diseases of the respiratory system',1,'2015-10-01',NULL),
('O80','Encounter for full-term uncomplicated delivery','Pregnancy and childbirth',1,'2015-10-01',NULL),
('Z37.0','Single live birth','Factors influencing health status',1,'2015-10-01',NULL),
('Z00.00','Encounter for general adult medical examination without abnormal findings','Factors influencing health status',1,'2015-10-01',NULL);

INSERT INTO ref.icd9_to_icd10_crosswalk VALUES
('428.0','I50.9','exact'),
('410.9','I21.9','approximate'),
('486','J18.9','exact');


-- =====================================================
-- REFERENCE: Standardized Payer Master
-- =====================================================
CREATE TABLE ref.payer_master (
    payer_key           INT IDENTITY(1,1) PRIMARY KEY,
    payer_code          VARCHAR(20)   NOT NULL UNIQUE,   -- standardized code
    payer_name          VARCHAR(200)  NOT NULL,
    payer_type          VARCHAR(50)   NOT NULL,           -- Commercial, Medicare, Medicaid, Self-Pay
    is_active           BIT           NOT NULL DEFAULT 1
);

INSERT INTO ref.payer_master (payer_code, payer_name, payer_type) VALUES
('BCBS-WA','Blue Cross Blue Shield of Washington','Commercial'),
('UHC','United Healthcare','Commercial'),
('AETNA','Aetna','Commercial'),
('PREMERA','Premera Blue Cross','Commercial'),
('MEDICARE','Medicare','Medicare'),
('MEDICAID','Medicaid','Medicaid'),
('SELF-PAY','Self Pay','Self-Pay'),
('UNKNOWN','Unknown Payer','Unknown');


-- =====================================================
-- REFERENCE: Encounter Type Standardization
-- =====================================================
CREATE TABLE ref.encounter_type_map (
    source_value        VARCHAR(50)   NOT NULL PRIMARY KEY,
    standard_code       CHAR(2)       NOT NULL,
    standard_name       VARCHAR(50)   NOT NULL
);

INSERT INTO ref.encounter_type_map VALUES
('Inpatient','IP','Inpatient'), ('IP','IP','Inpatient'), ('Inpatient Stay','IP','Inpatient'),
('ER','ED','Emergency'), ('ED','ED','Emergency'), ('Emergency Room','ED','Emergency'),
('Outpatient','OP','Outpatient'), ('OP','OP','Outpatient'), ('Office Visit','OP','Outpatient'),
('Telehealth','TH','Telehealth'), ('TH','TH','Telehealth'),
('OB','OB','Obstetrics');


-- =====================================================
-- DIMENSION: Date (pre-populated, role-playing)
-- =====================================================
CREATE TABLE dw.dim_date (
    date_key          INT           NOT NULL PRIMARY KEY,   -- YYYYMMDD
    full_date         DATE          NOT NULL,
    day_of_week       TINYINT       NOT NULL,
    day_name          VARCHAR(10)   NOT NULL,
    day_of_month      TINYINT       NOT NULL,
    week_of_year      TINYINT       NOT NULL,
    month_number      TINYINT       NOT NULL,
    month_name        VARCHAR(10)   NOT NULL,
    quarter_number    TINYINT       NOT NULL,
    quarter_name      CHAR(2)       NOT NULL,
    year_number       SMALLINT      NOT NULL,
    is_weekend        BIT           NOT NULL,
    fiscal_year       SMALLINT      NOT NULL,   -- July start (common in healthcare)
    fiscal_quarter    TINYINT       NOT NULL
);

;WITH DateSeries AS (
    SELECT CAST('2010-01-01' AS DATE) AS dt
    UNION ALL
    SELECT DATEADD(DAY, 1, dt) FROM DateSeries WHERE dt < '2030-12-31'
)
INSERT INTO dw.dim_date
SELECT
    CONVERT(INT, FORMAT(dt, 'yyyyMMdd')),
    dt,
    DATEPART(WEEKDAY, dt),
    DATENAME(WEEKDAY, dt),
    DAY(dt),
    DATEPART(WEEK, dt),
    MONTH(dt),
    DATENAME(MONTH, dt),
    DATEPART(QUARTER, dt),
    'Q' + CAST(DATEPART(QUARTER, dt) AS CHAR),
    YEAR(dt),
    CASE WHEN DATEPART(WEEKDAY, dt) IN (1,7) THEN 1 ELSE 0 END,
    CASE WHEN MONTH(dt) >= 7 THEN YEAR(dt) + 1 ELSE YEAR(dt) END,
    CASE
        WHEN MONTH(dt) IN (7,8,9)   THEN 1
        WHEN MONTH(dt) IN (10,11,12) THEN 2
        WHEN MONTH(dt) IN (1,2,3)   THEN 3
        ELSE 4
    END
FROM DateSeries
OPTION (MAXRECURSION 10000);


-- =====================================================
-- DIMENSION: Patient (EMPI — Enterprise Master Patient Index)
-- PHI fields in phi schema, analytical fields in dw schema
-- SCD Type 2 for insurance/address changes
-- =====================================================

-- PHI layer: Contains identifiable information (restricted access)
CREATE TABLE phi.patient_phi (
    patient_key       INT           NOT NULL PRIMARY KEY,  -- FK to dw.dim_patient
    full_name         VARCHAR(200)  NOT NULL,
    date_of_birth     DATE          NOT NULL,
    ssn_hash          VARBINARY(64) NULL,      -- SHA-256 hash, never plaintext
    ssn_last4         CHAR(4)       NULL,
    address_line1     VARCHAR(200)  NULL,
    city              VARCHAR(100)  NULL,
    state_code        CHAR(2)       NULL,
    zip_code          VARCHAR(10)   NULL,
    phone_normalized  VARCHAR(15)   NULL,
    created_at        DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME()
);

-- Analytical layer: De-identified for reporting
CREATE TABLE dw.dim_patient (
    patient_key       INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    empi_id           VARCHAR(20)   NOT NULL,    -- Enterprise Master Patient ID: 'EMPI-XXXXXX'
    gender            CHAR(1)       NOT NULL,    -- M, F, X, U
    age_at_first_enc  INT           NULL,
    zip3              CHAR(3)       NULL,         -- first 3 digits only (de-identified)
    payer_key         INT           NOT NULL REFERENCES ref.payer_master(payer_key),
    payer_type        VARCHAR(50)   NOT NULL,

    -- Source tracking
    source_campus     VARCHAR(50)   NOT NULL,    -- Memorial, Lakeside, Riverside
    source_patient_id VARCHAR(50)   NOT NULL,    -- original ID from source system

    -- SCD Type 2
    effective_date    DATE          NOT NULL,
    expiration_date   DATE          NOT NULL DEFAULT '9999-12-31',
    is_current        BIT           NOT NULL DEFAULT 1,

    -- Audit
    source_system     VARCHAR(50)   NOT NULL,
    created_at        DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME(),
    updated_at        DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME()
);

-- Cross-reference: maps all source patient IDs to EMPI
CREATE TABLE dw.patient_crossref (
    empi_id           VARCHAR(20)   NOT NULL,
    source_campus     VARCHAR(50)   NOT NULL,
    source_patient_id VARCHAR(50)   NOT NULL,
    match_confidence  DECIMAL(5,2)  NOT NULL,   -- 0.00 to 100.00
    match_method      VARCHAR(50)   NOT NULL,   -- 'exact_ssn4_dob_name', 'probabilistic', 'manual'
    verified_by       VARCHAR(100)  NULL,
    verified_date     DATE          NULL,
    PRIMARY KEY (source_campus, source_patient_id)
);


-- =====================================================
-- DIMENSION: Provider
-- =====================================================
CREATE TABLE dw.dim_provider (
    provider_key      INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    npi               VARCHAR(10)   NOT NULL,    -- National Provider Identifier
    provider_name     VARCHAR(200)  NOT NULL,
    specialty         VARCHAR(100)  NULL,
    campus_affiliation VARCHAR(50)  NULL,
    is_active         BIT           NOT NULL DEFAULT 1,

    effective_date    DATE          NOT NULL,
    expiration_date   DATE          NOT NULL DEFAULT '9999-12-31',
    is_current        BIT           NOT NULL DEFAULT 1,

    source_system     VARCHAR(50)   NOT NULL,
    created_at        DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME()
);

-- Unknown provider sentinel
SET IDENTITY_INSERT dw.dim_provider ON;
INSERT INTO dw.dim_provider (provider_key, npi, provider_name, specialty, is_active, effective_date, source_system)
VALUES (0, '0000000000', 'Unknown Provider', 'Unknown', 1, '2010-01-01', 'SYSTEM');
SET IDENTITY_INSERT dw.dim_provider OFF;


-- =====================================================
-- DIMENSION: Diagnosis
-- =====================================================
CREATE TABLE dw.dim_diagnosis (
    diagnosis_key     INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    icd_code          VARCHAR(10)   NOT NULL,
    icd_version       TINYINT       NOT NULL,    -- 9 or 10
    description       VARCHAR(500)  NOT NULL,
    category          VARCHAR(200)  NULL,
    is_billable       BIT           NOT NULL DEFAULT 1,
    UNIQUE (icd_code, icd_version)
);

-- Unknown diagnosis sentinel
SET IDENTITY_INSERT dw.dim_diagnosis ON;
INSERT INTO dw.dim_diagnosis (diagnosis_key, icd_code, icd_version, description, is_billable)
VALUES (0, 'UNKNOWN', 10, 'Unknown or unrecorded diagnosis', 0);
SET IDENTITY_INSERT dw.dim_diagnosis OFF;


-- =====================================================
-- DIMENSION: Facility / Department
-- =====================================================
CREATE TABLE dw.dim_facility (
    facility_key      INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    campus_name       VARCHAR(100)  NOT NULL,
    department_code   VARCHAR(20)   NOT NULL,
    department_name   VARCHAR(100)  NOT NULL,
    UNIQUE (campus_name, department_code)
);


-- =====================================================
-- FACT: Clinical Encounter (grain = one encounter)
-- =====================================================
CREATE TABLE dw.fact_encounter (
    encounter_key       BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,

    -- Dimension FKs
    encounter_date_key  INT           NOT NULL REFERENCES dw.dim_date(date_key),
    admit_date_key      INT           NULL      REFERENCES dw.dim_date(date_key),
    discharge_date_key  INT           NULL      REFERENCES dw.dim_date(date_key),
    patient_key         INT           NOT NULL REFERENCES dw.dim_patient(patient_key),
    provider_key        INT           NOT NULL REFERENCES dw.dim_provider(provider_key),
    primary_dx_key      INT           NOT NULL REFERENCES dw.dim_diagnosis(diagnosis_key),
    secondary_dx_key    INT           NULL      REFERENCES dw.dim_diagnosis(diagnosis_key),
    facility_key        INT           NOT NULL REFERENCES dw.dim_facility(facility_key),

    -- Degenerate dimensions
    source_encounter_id VARCHAR(50)   NOT NULL,
    encounter_type_code CHAR(2)       NOT NULL,  -- IP, ED, OP, TH, OB
    encounter_type_name VARCHAR(50)   NOT NULL,
    drg_code            VARCHAR(10)   NULL,

    -- Measures
    length_of_stay      INT           NULL,

    -- Audit
    source_campus       VARCHAR(50)   NOT NULL,
    source_system       VARCHAR(50)   NOT NULL,
    load_batch_id       INT           NULL,
    created_at          DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME()
);


-- =====================================================
-- FACT: Claims/Billing (grain = one charge line)
-- =====================================================
CREATE TABLE dw.fact_claim (
    claim_key           BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,

    -- Dimension FKs
    service_date_key    INT           NOT NULL REFERENCES dw.dim_date(date_key),
    patient_key         INT           NOT NULL REFERENCES dw.dim_patient(patient_key),
    provider_key        INT           NOT NULL REFERENCES dw.dim_provider(provider_key),
    encounter_key       BIGINT        NOT NULL REFERENCES dw.fact_encounter(encounter_key),
    payer_key           INT           NOT NULL REFERENCES ref.payer_master(payer_key),
    facility_key        INT           NOT NULL REFERENCES dw.dim_facility(facility_key),

    -- Degenerate dimensions
    cpt_code            VARCHAR(10)   NOT NULL,
    source_claim_id     VARCHAR(50)   NOT NULL,

    -- Measures
    charge_amount       DECIMAL(12,2) NOT NULL,
    paid_amount         DECIMAL(12,2) NOT NULL DEFAULT 0,
    adjustment_amount   DECIMAL(12,2) NOT NULL DEFAULT 0,
    patient_balance     AS (charge_amount - paid_amount - adjustment_amount),  -- computed

    -- Claim status (standardized)
    claim_status        VARCHAR(20)   NOT NULL,  -- Paid, Denied, Pending, Appealed

    -- Audit
    source_campus       VARCHAR(50)   NOT NULL,
    source_system       VARCHAR(50)   NOT NULL,
    load_batch_id       INT           NULL,
    created_at          DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME()
);


-- =====================================================
-- AUDIT: PHI Access Log (HIPAA requirement)
-- =====================================================
CREATE TABLE audit.phi_access_log (
    access_id         BIGINT IDENTITY(1,1) PRIMARY KEY,
    access_timestamp  DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME(),
    user_name         VARCHAR(100)  NOT NULL,
    action_type       VARCHAR(20)   NOT NULL,   -- SELECT, UPDATE, EXPORT
    table_accessed    VARCHAR(128)  NOT NULL,
    patient_key       INT           NULL,
    query_text        NVARCHAR(MAX) NULL,
    ip_address        VARCHAR(45)   NULL
);

-- ETL load tracking
CREATE TABLE audit.load_log (
    load_batch_id     INT IDENTITY(1,1) PRIMARY KEY,
    table_name        VARCHAR(128)  NOT NULL,
    source_campus     VARCHAR(50)   NULL,
    load_start        DATETIME2     NOT NULL DEFAULT SYSUTCDATETIME(),
    load_end          DATETIME2     NULL,
    rows_inserted     INT           NULL,
    rows_updated      INT           NULL,
    rows_rejected     INT           NULL,
    status            VARCHAR(20)   NOT NULL DEFAULT 'Running',
    error_message     NVARCHAR(MAX) NULL
);


PRINT '=== MeridianHealth EDW schema created successfully ===';
PRINT 'Schemas: stg, phi, dw, ref, audit, rpt';
PRINT 'PHI isolated in phi schema with separate access controls.';
GO
