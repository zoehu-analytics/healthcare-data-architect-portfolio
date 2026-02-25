/*
=============================================================================
  LEGACY SCHEMAS — Three Hospital Campus Databases
  
  Each campus was acquired at different times and built its own system.
  Real-world problems demonstrated:
    1. Different patient ID strategies across campuses
    2. Mix of ICD-9 and ICD-10 diagnosis codes
    3. Inconsistent provider identification (some missing NPI)
    4. Varying date formats and nullable fields
    5. No cross-campus patient linkage
    6. PHI stored without encryption or access controls
=============================================================================
*/

-- ==========================================================
-- CAMPUS 1: Memorial General Hospital (oldest system, 2008)
-- Uses MRN (Medical Record Number) as patient ID
-- Still has some ICD-9 codes from pre-2015 encounters
-- ==========================================================
CREATE DATABASE MeridianHealth_Memorial;
GO
USE MeridianHealth_Memorial;
GO

CREATE TABLE dbo.patients (
    mrn                 VARCHAR(20),          -- MRN format: MEM-XXXXXX
    first_name          VARCHAR(100),
    last_name           VARCHAR(100),
    date_of_birth       VARCHAR(50),          -- inconsistent: some YYYY-MM-DD, some MM/DD/YYYY
    gender              VARCHAR(20),          -- 'Male', 'Female', 'M', 'F', NULL
    ssn                 VARCHAR(11),          -- full SSN stored in plaintext (HIPAA violation)
    address_line1       VARCHAR(200),
    city                VARCHAR(100),
    state               VARCHAR(50),          -- mix of abbreviations and full names
    zip_code            VARCHAR(20),
    phone               VARCHAR(50),
    insurance_id        VARCHAR(50),
    insurance_name      VARCHAR(200),
    primary_care_doctor VARCHAR(200)          -- free-text name, no NPI
    -- No primary key defined
);

CREATE TABLE dbo.encounters (
    encounter_id        INT IDENTITY(1,1),
    mrn                 VARCHAR(20),
    encounter_date      DATETIME,
    encounter_type      VARCHAR(50),          -- 'Inpatient', 'ER', 'Outpatient', 'IP', 'ED', 'OP'
    attending_physician VARCHAR(200),          -- free-text name
    attending_npi       VARCHAR(20),          -- sometimes NULL, sometimes wrong format
    department          VARCHAR(100),
    admit_date          DATETIME,
    discharge_date      DATETIME,
    diagnosis_code      VARCHAR(20),          -- mix of ICD-9 (pre-2015) and ICD-10
    diagnosis_desc      VARCHAR(500),         -- free-text, sometimes NULL
    drg_code            VARCHAR(10),
    length_of_stay      INT
);

CREATE TABLE dbo.billing (
    bill_id             INT IDENTITY(1,1),
    encounter_id        INT,
    charge_date         DATETIME,
    cpt_code            VARCHAR(10),
    charge_amount       MONEY,
    payer_code          VARCHAR(20),          -- format: 'BC-001', 'BCBS001', 'BC001' (inconsistent)
    payer_name          VARCHAR(200),
    payment_amount      MONEY,
    adjustment_amount   MONEY,
    claim_status        VARCHAR(50)           -- 'Paid', 'PAID', 'Denied', 'DENIED', 'Pending'
);

-- Sample data with realistic healthcare issues
INSERT INTO dbo.patients VALUES
('MEM-100001','Alice','Johnson','1985-03-15','Female','123-45-6789','100 Main St','Seattle','WA','98101','(206) 555-0101','BCBS-WA-001','Blue Cross Blue Shield WA','Dr. Robert Chen'),
('MEM-100002','Carlos','Reyes','04/22/1970','M','234-56-7890','200 Oak Ave','Bellevue','Washington','98004','425-555-0202','UHC-5001','United Healthcare','Dr. Sarah Kim'),
('MEM-100003','Diana','Prince','1992-11-08','Female',NULL,'300 Pine St','Redmond','WA','98052','(425) 555-0303','AETNA-001','Aetna','Dr. Robert Chen'),
('MEM-100001','Alice','Johnson','1985-03-15','Female','123-45-6789','100 Main St','Seattle','WA','98101','(206) 555-0101','BCBS-WA-001','Blue Cross Blue Shield WA','Dr. Robert Chen'); -- duplicate!

INSERT INTO dbo.encounters VALUES
('MEM-100001','2014-06-15','Inpatient','Dr. Robert Chen','1234567890','Cardiology','2014-06-15','2014-06-18','428.0','Congestive heart failure',NULL,3),  -- ICD-9!
('MEM-100001','2024-01-10','IP','Dr. Robert Chen','1234567890','Cardiology','2024-01-10','2024-01-13','I50.9','Heart failure, unspecified','291',3),          -- ICD-10
('MEM-100002','2024-02-20','ER','Dr. Sarah Kim','9876543210','Emergency','2024-02-20','2024-02-20','S52.501A','Fracture of lower end of radius',NULL,0),
('MEM-100003','2024-03-05','Outpatient','Dr. James Wu',NULL,'Orthopedics','2024-03-05',NULL,'M54.5','Low back pain',NULL,NULL);                               -- missing NPI!

INSERT INTO dbo.billing VALUES
(1,'2014-06-15','99223',1500.00,'BC-001','Blue Cross Blue Shield',1200.00,300.00,'Paid'),
(2,'2024-01-10','99223',2200.00,'BCBS001','BCBS WA',1800.00,400.00,'PAID'),
(3,'2024-02-20','99285',3500.00,'UHC-5001','United Healthcare',2800.00,700.00,'Paid'),
(4,'2024-03-05','99213',250.00,'AETNA-001','Aetna',200.00,50.00,'Pending');
GO


-- ==========================================================
-- CAMPUS 2: Lakeside Medical Center (acquired 2018)
-- Uses SSN-based patient key (bad practice)
-- All encounters post-2015, so ICD-10 only
-- ==========================================================
CREATE DATABASE MeridianHealth_Lakeside;
GO
USE MeridianHealth_Lakeside;
GO

CREATE TABLE dbo.patient_master (
    patient_id          VARCHAR(15),          -- last 4 of SSN + sequence: '6789-001'
    fname               VARCHAR(100),
    lname               VARCHAR(100),
    dob                 DATE,
    sex                 CHAR(1),              -- 'M', 'F', 'U'
    ssn_last4           CHAR(4),
    street              VARCHAR(200),
    city                VARCHAR(100),
    st                  CHAR(2),
    zip                 VARCHAR(10),
    mobile_phone        VARCHAR(20),
    payer_id            VARCHAR(20),
    payer_name          VARCHAR(200),
    pcp_npi             VARCHAR(10)           -- NPI of primary care physician
);

CREATE TABLE dbo.clinical_encounters (
    enc_id              BIGINT IDENTITY(1,1),
    patient_id          VARCHAR(15),
    service_date        DATE,
    enc_type_code       CHAR(2),              -- 'IP', 'OP', 'ED', 'OB'
    provider_npi        VARCHAR(10),
    provider_name       VARCHAR(200),
    dept_code           VARCHAR(10),
    dept_name           VARCHAR(100),
    admission_dt        DATETIME,
    discharge_dt        DATETIME,
    primary_dx          VARCHAR(10),          -- ICD-10 only
    dx_description      VARCHAR(500),
    secondary_dx        VARCHAR(10),
    drg                 VARCHAR(10),
    los_days            SMALLINT
);

CREATE TABLE dbo.charges (
    charge_id           BIGINT IDENTITY(1,1),
    enc_id              BIGINT,
    service_dt          DATE,
    procedure_code      VARCHAR(10),          -- CPT
    amount              DECIMAL(12,2),
    payer_code          VARCHAR(20),          -- format: 'BCBS-WA', 'UHC', 'AETNA'
    paid_amount         DECIMAL(12,2),
    write_off           DECIMAL(12,2),
    status              VARCHAR(20)           -- 'paid', 'denied', 'pending', 'appealed'
);

-- Alice Johnson also seen at Lakeside (cross-campus duplicate)
INSERT INTO dbo.patient_master VALUES
('6789-001','Alice','Johnson','1985-03-15','F','6789','100 Main St','Seattle','WA','98101','2065550101','BCBS-WA','Blue Cross WA','1234567890'),
('7890-001','Carlos','Reyes','1970-04-22','M','7890','200 Oak Ave','Bellevue','WA','98004','4255550202','UHC','United Healthcare','9876543210'),
('1111-001','Emily','Zhang','1988-09-12','F','1111','400 Cedar Blvd','Kirkland','WA','98033','4255550404','PREMERA','Premera Blue Cross','5551234567');

INSERT INTO dbo.clinical_encounters VALUES
('6789-001','2024-04-15','OP','1234567890','Dr. Robert Chen','CARD','Cardiology','2024-04-15',NULL,'I50.9','Heart failure, unspecified',NULL,NULL,NULL),
('7890-001','2024-05-01','ED','9876543210','Dr. Sarah Kim','EMER','Emergency','2024-05-01','2024-05-01','J18.9','Pneumonia, unspecified','J96.01',NULL,0),
('1111-001','2024-05-20','IP','5551234567','Dr. Amy Patel','OB','Obstetrics','2024-05-20','2024-05-22','O80','Single spontaneous delivery','Z37.0','765',2);

INSERT INTO dbo.charges VALUES
(1,'2024-04-15','99214',350.00,'BCBS-WA',280.00,70.00,'paid'),
(2,'2024-05-01','99285',4200.00,'UHC',3400.00,800.00,'paid'),
(3,'2024-05-20','59400',12000.00,'PREMERA',9600.00,2400.00,'pending');
GO


-- ==========================================================
-- CAMPUS 3: Riverside Community Hospital (acquired 2022)
-- Uses auto-increment integer IDs
-- Newest system but poor data entry discipline
-- ==========================================================
CREATE DATABASE MeridianHealth_Riverside;
GO
USE MeridianHealth_Riverside;
GO

CREATE TABLE dbo.Patients (
    PatientID           INT IDENTITY(1,1),
    FirstName           VARCHAR(100),
    LastName            VARCHAR(100),
    DateOfBirth         VARCHAR(50),          -- some have time component: '1985-03-15 00:00:00'
    Gender              VARCHAR(20),          -- 'Female', 'Male', 'Non-Binary', 'Unknown', ''
    SSN4                VARCHAR(10),          -- last 4, but sometimes has dashes or spaces
    Address             VARCHAR(300),
    City                VARCHAR(100),
    State               VARCHAR(50),
    ZipCode             VARCHAR(20),
    Phone               VARCHAR(50),
    InsuranceCarrier    VARCHAR(200),
    InsurancePolicyNum  VARCHAR(50),
    PCP_Name            VARCHAR(200),
    PCP_NPI             VARCHAR(20)           -- sometimes 'N/A' or 'pending'
);

CREATE TABLE dbo.Visits (
    VisitID             INT IDENTITY(1,1),
    PatientID           INT,
    VisitDate           DATETIME,
    VisitType           VARCHAR(50),          -- 'Emergency Room', 'Inpatient Stay', 'Office Visit', 'Telehealth'
    AttendingDoc        VARCHAR(200),
    AttendingNPI        VARCHAR(20),
    Department          VARCHAR(100),
    AdmitDateTime       DATETIME,
    DischargeDateTime   DATETIME,
    PrimaryDiagnosis    VARCHAR(20),          -- ICD-10 but sometimes with dots, sometimes without
    DiagnosisText       VARCHAR(500),
    SecondaryDiagnosis  VARCHAR(20),
    DRGCode             VARCHAR(10),
    StayDays            INT
);

CREATE TABLE dbo.Claims (
    ClaimID             INT IDENTITY(1,1),
    VisitID             INT,
    ServiceDate         DATETIME,
    CPTCode             VARCHAR(10),
    ChargeAmount        MONEY,
    PayerName           VARCHAR(200),
    PayerID             VARCHAR(50),          -- no standard format
    PaidAmount          MONEY,
    AdjustmentAmt       MONEY,
    ClaimStatus         VARCHAR(50)           -- 'Approved', 'Rejected', 'In Review', 'Paid', 'Denied'
);

-- Alice Johnson ALSO at Riverside — triple duplicate across system
INSERT INTO dbo.Patients VALUES
('Alice','Johnson','1985-03-15 00:00:00','Female','6789','100 Main St','Seattle','WA','98101','206-555-0101','Blue Cross Blue Shield','BCBS-WA-001','Dr. Robert Chen','1234567890'),
('Frank','Osei','1955-08-30','Male','2222','500 Elm St','Renton','WA','98057','253-555-0505','Medicare','MCARE-F-2222','Dr. Lisa Tran','N/A'),  -- invalid NPI
('Grace','Hernandez','2001-12-01','Non-Binary','3333','600 Birch Ln','Tacoma','WA','98402','253-555-0606','Medicaid','MCAID-G-3333','Dr. Amy Patel','pending');  -- NPI not yet assigned

INSERT INTO dbo.Visits VALUES
(1,'2024-06-10','Office Visit','Dr. Robert Chen','1234567890','Cardiology','2024-06-10',NULL,'I50.9','Heart failure unspecified',NULL,NULL,NULL),
(2,'2024-07-01','Emergency Room','Dr. Lisa Tran','N/A','Emergency','2024-07-01','2024-07-03','I21.3','STEMI of unspecified site','I50.9','280',2),    -- invalid NPI
(3,'2024-07-15','Telehealth','Dr. Amy Patel','5551234567','Primary Care','2024-07-15',NULL,'Z00.00','General adult medical exam',NULL,NULL,NULL);

INSERT INTO dbo.Claims VALUES
(1,'2024-06-10','99214',350.00,'Blue Cross','BCBS-WA',280.00,70.00,'Paid'),
(2,'2024-07-01','99285',8500.00,'Medicare','MCARE',6800.00,1700.00,'Approved'),
(3,'2024-07-15','99213',175.00,'Medicaid','MCAID',140.00,35.00,'In Review');
GO

PRINT '=== All 3 legacy campus databases created ===';
PRINT 'Key issues to resolve during migration:';
PRINT '  - Alice Johnson exists in all 3 systems with different IDs';
PRINT '  - ICD-9 codes in Memorial pre-2015 encounters';
PRINT '  - Invalid/missing NPI numbers at Riverside';
PRINT '  - Inconsistent encounter type codes across campuses';
PRINT '  - Non-standardized payer codes and claim statuses';
GO
