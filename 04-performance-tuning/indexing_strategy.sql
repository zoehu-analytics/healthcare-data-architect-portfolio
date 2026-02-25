/*
=============================================================================
  INDEXING STRATEGY — MeridianHealth EDW
  
  Healthcare-specific index decisions:
    - Columnstore on both fact tables for analytical workloads
    - Filtered indexes on SCD2 is_current for dimension lookups
    - Composite indexes aligned with clinical and financial queries
    - EMPI crossref index for patient resolution during ETL
=============================================================================
*/

USE MeridianHealth_EDW;
GO

-- =====================================================
-- FACT: fact_encounter — Primary analytical workload
-- =====================================================

-- Columnstore: Powers all aggregate analytics (readmission, LOS, volume)
CREATE NONCLUSTERED COLUMNSTORE INDEX ncci_fact_encounter
ON dw.fact_encounter (
    encounter_date_key, admit_date_key, discharge_date_key,
    patient_key, provider_key, primary_dx_key, facility_key,
    encounter_type_code, length_of_stay
);

-- B-tree: Patient encounter history lookups
-- Used by: Query 3 (patient timeline), clinical dashboards
CREATE NONCLUSTERED INDEX ix_fact_encounter_patient_date
ON dw.fact_encounter (patient_key, encounter_date_key DESC)
INCLUDE (encounter_type_code, primary_dx_key, provider_key, facility_key, length_of_stay);

-- B-tree: Encounter type + date for department volume queries
CREATE NONCLUSTERED INDEX ix_fact_encounter_type_date
ON dw.fact_encounter (encounter_type_code, encounter_date_key)
INCLUDE (patient_key, primary_dx_key, length_of_stay);

-- B-tree: Source encounter lookup (used during claims ETL)
CREATE NONCLUSTERED INDEX ix_fact_encounter_source
ON dw.fact_encounter (source_campus, source_encounter_id)
INCLUDE (encounter_key, patient_key);


-- =====================================================
-- FACT: fact_claim — Financial analytics
-- =====================================================

-- Columnstore: Revenue analysis, payer comparisons, denial trends
CREATE NONCLUSTERED COLUMNSTORE INDEX ncci_fact_claim
ON dw.fact_claim (
    service_date_key, patient_key, provider_key, encounter_key,
    payer_key, facility_key, charge_amount, paid_amount,
    adjustment_amount, claim_status
);

-- B-tree: Claims by encounter (join from fact_encounter)
CREATE NONCLUSTERED INDEX ix_fact_claim_encounter
ON dw.fact_claim (encounter_key)
INCLUDE (charge_amount, paid_amount, adjustment_amount, claim_status);

-- B-tree: Payer analysis queries
CREATE NONCLUSTERED INDEX ix_fact_claim_payer_date
ON dw.fact_claim (payer_key, service_date_key)
INCLUDE (charge_amount, paid_amount, claim_status, facility_key);


-- =====================================================
-- DIMENSION: dim_patient — EMPI lookups
-- =====================================================

-- Filtered index: current patient by EMPI (ETL and reporting)
CREATE UNIQUE NONCLUSTERED INDEX uix_dim_patient_empi_current
ON dw.dim_patient (empi_id)
WHERE is_current = 1;

-- Patient crossref: source-to-EMPI resolution during ETL
CREATE NONCLUSTERED INDEX ix_crossref_empi
ON dw.patient_crossref (empi_id)
INCLUDE (source_campus, source_patient_id, match_confidence);


-- =====================================================
-- DIMENSION: dim_provider — NPI lookups
-- =====================================================

CREATE NONCLUSTERED INDEX ix_dim_provider_npi_current
ON dw.dim_provider (npi)
INCLUDE (provider_name, specialty)
WHERE is_current = 1;


-- =====================================================
-- DIMENSION: dim_diagnosis — ICD code lookups
-- =====================================================

CREATE NONCLUSTERED INDEX ix_dim_diagnosis_icd
ON dw.dim_diagnosis (icd_code, icd_version)
INCLUDE (description, category);


-- =====================================================
-- PHI: patient_phi — Restricted access name search
-- =====================================================

CREATE NONCLUSTERED INDEX ix_phi_patient_name
ON phi.patient_phi (full_name)
INCLUDE (date_of_birth, ssn_last4);

-- Note: Access to this index triggers PHI audit logging


-- =====================================================
-- AUDIT: Quality results — Daily check lookups
-- =====================================================

CREATE NONCLUSTERED INDEX ix_quality_results_date
ON audit.data_quality_results (check_date, status)
INCLUDE (check_category, table_name, pass_rate);


PRINT '=== Healthcare EDW indexing strategy deployed ===';
GO
