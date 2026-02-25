/*
=============================================================================
  SSRS BACKWARD-COMPATIBLE VIEW LAYER
  
  Purpose: Existing SSRS reports were built against legacy flat schemas.
  These views present EDW star schema data in a format that matches
  the legacy column names and structure, allowing reports to work with
  minimal changes (just update the data source connection).
  
  This ensures BUSINESS CONTINUITY during the migration period.
  
  Over time (Phase 2), reports will be rebuilt in Power BI using
  proper star schema joins. These views are a bridge.
=============================================================================
*/

USE MeridianHealth_EDW;
GO

-- =====================================================
-- VIEW: Patient Encounters (replaces Memorial dbo.encounters join)
-- Used by: 12 SSRS reports including Daily Census, LOS Report,
--          Readmission Dashboard, Department Volume
-- =====================================================
CREATE OR ALTER VIEW rpt.vw_patient_encounters
AS
SELECT
    -- Match legacy column names for SSRS compatibility
    fe.source_encounter_id    AS encounter_id,
    dp.empi_id                AS patient_id,
    phi.full_name             AS patient_name,
    dp.gender,
    dp.payer_type             AS insurance_type,
    d_enc.full_date           AS encounter_date,
    d_adm.full_date           AS admit_date,
    d_dc.full_date            AS discharge_date,
    fe.encounter_type_code    AS enc_type,
    fe.encounter_type_name    AS encounter_type,
    prov.provider_name        AS attending_physician,
    prov.npi                  AS attending_npi,
    fac.campus_name           AS facility,
    fac.department_name       AS department,
    dx.icd_code               AS diagnosis_code,
    dx.description            AS diagnosis_description,
    dx.icd_version,
    fe.drg_code,
    fe.length_of_stay,
    fe.source_campus,
    -- Pre-computed fields legacy reports calculate inline
    d_enc.year_number         AS encounter_year,
    d_enc.month_number        AS encounter_month,
    d_enc.month_name,
    d_enc.quarter_name,
    d_enc.fiscal_year,
    d_enc.fiscal_quarter,
    d_enc.day_name            AS day_of_week,
    d_enc.is_weekend
FROM dw.fact_encounter fe
JOIN dw.dim_patient dp        ON fe.patient_key = dp.patient_key
LEFT JOIN phi.patient_phi phi ON dp.patient_key = phi.patient_key
JOIN dw.dim_date d_enc        ON fe.encounter_date_key = d_enc.date_key
LEFT JOIN dw.dim_date d_adm   ON fe.admit_date_key = d_adm.date_key
LEFT JOIN dw.dim_date d_dc    ON fe.discharge_date_key = d_dc.date_key
JOIN dw.dim_provider prov     ON fe.provider_key = prov.provider_key
JOIN dw.dim_diagnosis dx      ON fe.primary_dx_key = dx.diagnosis_key
JOIN dw.dim_facility fac      ON fe.facility_key = fac.facility_key
WHERE dp.is_current = 1;
GO


-- =====================================================
-- VIEW: Claims / Billing (replaces Memorial dbo.billing join)
-- Used by: 8 SSRS reports including Revenue Dashboard,
--          Denial Report, Payer Mix Analysis, AR Aging
-- =====================================================
CREATE OR ALTER VIEW rpt.vw_claims_billing
AS
SELECT
    fc.source_claim_id        AS claim_id,
    fe.source_encounter_id    AS encounter_id,
    dp.empi_id                AS patient_id,
    phi.full_name             AS patient_name,
    d_svc.full_date           AS service_date,
    fc.cpt_code,
    pm.payer_name,
    pm.payer_type,
    pm.payer_code,
    fc.charge_amount,
    fc.paid_amount,
    fc.adjustment_amount,
    fc.patient_balance,
    fc.claim_status,
    fac.campus_name           AS facility,
    fac.department_name       AS department,
    prov.provider_name        AS attending_physician,
    fe.encounter_type_name    AS encounter_type,
    dx.icd_code               AS diagnosis_code,
    dx.description            AS diagnosis_description,
    -- Pre-computed date fields
    d_svc.year_number         AS service_year,
    d_svc.month_number        AS service_month,
    d_svc.quarter_name,
    d_svc.fiscal_year,
    fc.source_campus
FROM dw.fact_claim fc
JOIN dw.fact_encounter fe     ON fc.encounter_key = fe.encounter_key
JOIN dw.dim_patient dp        ON fc.patient_key = dp.patient_key
LEFT JOIN phi.patient_phi phi ON dp.patient_key = phi.patient_key
JOIN dw.dim_date d_svc        ON fc.service_date_key = d_svc.date_key
JOIN ref.payer_master pm      ON fc.payer_key = pm.payer_key
JOIN dw.dim_facility fac      ON fc.facility_key = fac.facility_key
JOIN dw.dim_provider prov     ON fe.provider_key = prov.provider_key
JOIN dw.dim_diagnosis dx      ON fe.primary_dx_key = dx.diagnosis_key
WHERE dp.is_current = 1;
GO


-- =====================================================
-- VIEW: Provider Summary (for credentialing reports)
-- =====================================================
CREATE OR ALTER VIEW rpt.vw_provider_summary
AS
SELECT
    prov.npi,
    prov.provider_name,
    prov.specialty,
    prov.campus_affiliation,
    COUNT(DISTINCT fe.encounter_key)                 AS total_encounters,
    COUNT(DISTINCT fe.patient_key)                   AS unique_patients,
    AVG(CASE WHEN fe.encounter_type_code = 'IP'
        THEN CAST(fe.length_of_stay AS DECIMAL) END) AS avg_los_inpatient,
    SUM(fc.charge_amount)                            AS total_charges,
    SUM(fc.paid_amount)                              AS total_collected
FROM dw.dim_provider prov
LEFT JOIN dw.fact_encounter fe ON prov.provider_key = fe.provider_key
LEFT JOIN dw.fact_claim fc     ON fe.encounter_key = fc.encounter_key
WHERE prov.is_current = 1 AND prov.provider_key > 0
GROUP BY prov.npi, prov.provider_name, prov.specialty, prov.campus_affiliation;
GO


-- =====================================================
-- VIEW: Daily Census (most-used operational report)
-- =====================================================
CREATE OR ALTER VIEW rpt.vw_daily_census
AS
SELECT
    d.full_date               AS census_date,
    fac.campus_name,
    fac.department_name,
    COUNT(*)                  AS patient_count,
    SUM(CASE WHEN fe.encounter_type_code = 'IP' THEN 1 ELSE 0 END) AS inpatient_count,
    SUM(CASE WHEN fe.encounter_type_code = 'ED' THEN 1 ELSE 0 END) AS ed_count,
    SUM(CASE WHEN fe.encounter_type_code = 'OP' THEN 1 ELSE 0 END) AS outpatient_count
FROM dw.fact_encounter fe
JOIN dw.dim_date d ON fe.encounter_date_key = d.date_key
JOIN dw.dim_facility fac ON fe.facility_key = fac.facility_key
GROUP BY d.full_date, fac.campus_name, fac.department_name;
GO


-- =====================================================
-- SECURITY: Grant read access on rpt schema to BI role
-- =====================================================
-- In production:
-- GRANT SELECT ON SCHEMA::rpt TO [MeridianHealth\BI_Developers];
-- GRANT SELECT ON SCHEMA::rpt TO [MeridianHealth\SSRS_Service];

PRINT '=== SSRS-compatible reporting views created in rpt schema ===';
PRINT 'Update SSRS shared data sources to: MeridianHealth_EDW';
PRINT 'Reports can query rpt.vw_* views with existing SQL unchanged.';
GO
