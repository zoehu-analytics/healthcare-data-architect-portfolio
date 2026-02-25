/*
=============================================================================
  POST-MIGRATION RECONCILIATION QUERIES
  
  Healthcare-specific validation suite. Every check must PASS before
  the Revenue Cycle Director and HIM Director sign off on go-live.
=============================================================================
*/

USE MeridianHealth_EDW;
GO

PRINT '============================================';
PRINT '  POST-MIGRATION RECONCILIATION SUITE';
PRINT '  MeridianHealth EDW Validation';
PRINT '============================================';

-- =====================================================
-- CHECK 1: Patient Count Reconciliation
-- Expect: EDW unique patients < sum of all sources (due to dedup)
-- =====================================================
PRINT '';
PRINT '--- CHECK 1: Patient Count Reconciliation ---';

SELECT
    'Source totals' AS layer,
    (SELECT COUNT(*) FROM MeridianHealth_Memorial.dbo.patients) AS memorial,
    (SELECT COUNT(*) FROM MeridianHealth_Lakeside.dbo.patient_master) AS lakeside,
    (SELECT COUNT(*) FROM MeridianHealth_Riverside.dbo.Patients) AS riverside,
    (SELECT COUNT(*) FROM MeridianHealth_Memorial.dbo.patients)
    + (SELECT COUNT(*) FROM MeridianHealth_Lakeside.dbo.patient_master)
    + (SELECT COUNT(*) FROM MeridianHealth_Riverside.dbo.Patients) AS total_source_rows

UNION ALL

SELECT
    'EDW (deduplicated)',
    NULL, NULL, NULL,
    (SELECT COUNT(*) FROM dw.dim_patient WHERE is_current = 1);

-- EMPI merge verification: how many patients were matched across campuses?
SELECT
    match_method,
    COUNT(*) AS crossref_entries,
    COUNT(DISTINCT empi_id) AS unique_patients
FROM dw.patient_crossref
GROUP BY match_method;

-- Verify all source patients have a crossref entry
SELECT
    'Memorial patients without crossref' AS check_name,
    COUNT(*) AS missing_count,
    CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM MeridianHealth_Memorial.dbo.patients p
WHERE NOT EXISTS (
    SELECT 1 FROM dw.patient_crossref x
    WHERE x.source_campus = 'Memorial' AND x.source_patient_id = p.mrn
)
AND p.mrn IS NOT NULL;


-- =====================================================
-- CHECK 2: Encounter Count — Exact Match Expected
-- (No deduplication at encounter level)
-- =====================================================
PRINT '';
PRINT '--- CHECK 2: Encounter Count Reconciliation ---';

SELECT
    source_campus,
    source_encounter_count,
    edw_encounter_count,
    CASE WHEN source_encounter_count = edw_encounter_count
        THEN 'PASS' ELSE 'FAIL — missing encounters'
    END AS result
FROM (
    SELECT 'Memorial' AS source_campus,
        (SELECT COUNT(*) FROM MeridianHealth_Memorial.dbo.encounters) AS source_encounter_count,
        (SELECT COUNT(*) FROM dw.fact_encounter WHERE source_campus = 'Memorial') AS edw_encounter_count
    UNION ALL
    SELECT 'Lakeside',
        (SELECT COUNT(*) FROM MeridianHealth_Lakeside.dbo.clinical_encounters),
        (SELECT COUNT(*) FROM dw.fact_encounter WHERE source_campus = 'Lakeside')
    UNION ALL
    SELECT 'Riverside',
        (SELECT COUNT(*) FROM MeridianHealth_Riverside.dbo.Visits),
        (SELECT COUNT(*) FROM dw.fact_encounter WHERE source_campus = 'Riverside')
) counts;


-- =====================================================
-- CHECK 3: Financial Reconciliation (CRITICAL)
-- Total charges per campus must match within ±$1.00
-- =====================================================
PRINT '';
PRINT '--- CHECK 3: Revenue Reconciliation (±$1.00 tolerance) ---';

SELECT
    source_campus,
    source_total_charges,
    edw_total_charges,
    ABS(source_total_charges - edw_total_charges) AS variance,
    CASE
        WHEN ABS(source_total_charges - edw_total_charges) <= 1.00
        THEN 'PASS'
        ELSE 'FAIL — revenue mismatch exceeds $1.00'
    END AS result
FROM (
    SELECT 'Memorial' AS source_campus,
        (SELECT SUM(charge_amount) FROM MeridianHealth_Memorial.dbo.billing) AS source_total_charges,
        (SELECT SUM(charge_amount) FROM dw.fact_claim WHERE source_campus = 'Memorial') AS edw_total_charges
    UNION ALL
    SELECT 'Lakeside',
        (SELECT SUM(amount) FROM MeridianHealth_Lakeside.dbo.charges),
        (SELECT SUM(charge_amount) FROM dw.fact_claim WHERE source_campus = 'Lakeside')
    UNION ALL
    SELECT 'Riverside',
        (SELECT SUM(ChargeAmount) FROM MeridianHealth_Riverside.dbo.Claims),
        (SELECT SUM(charge_amount) FROM dw.fact_claim WHERE source_campus = 'Riverside')
) rev;


-- =====================================================
-- CHECK 4: Referential Integrity
-- No orphaned foreign keys in fact tables
-- =====================================================
PRINT '';
PRINT '--- CHECK 4: Referential Integrity ---';

SELECT check_name, orphan_count,
    CASE WHEN orphan_count = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM (
    SELECT 'fact_encounter: orphaned patient_key' AS check_name,
        (SELECT COUNT(*) FROM dw.fact_encounter f
         LEFT JOIN dw.dim_patient p ON f.patient_key = p.patient_key
         WHERE p.patient_key IS NULL) AS orphan_count
    UNION ALL
    SELECT 'fact_encounter: orphaned provider_key (excl Unknown)',
        (SELECT COUNT(*) FROM dw.fact_encounter f
         LEFT JOIN dw.dim_provider p ON f.provider_key = p.provider_key
         WHERE p.provider_key IS NULL)
    UNION ALL
    SELECT 'fact_encounter: orphaned diagnosis_key',
        (SELECT COUNT(*) FROM dw.fact_encounter f
         LEFT JOIN dw.dim_diagnosis d ON f.primary_dx_key = d.diagnosis_key
         WHERE d.diagnosis_key IS NULL)
    UNION ALL
    SELECT 'fact_claim: orphaned encounter_key',
        (SELECT COUNT(*) FROM dw.fact_claim c
         LEFT JOIN dw.fact_encounter e ON c.encounter_key = e.encounter_key
         WHERE e.encounter_key IS NULL)
) checks;


-- =====================================================
-- CHECK 5: ICD-9 Crosswalk Audit
-- How many pre-2015 encounters were successfully crosswalked?
-- =====================================================
PRINT '';
PRINT '--- CHECK 5: ICD-9 → ICD-10 Crosswalk Results ---';

SELECT
    CASE
        WHEN dd.icd_version = 10 AND dd.icd_code <> 'UNKNOWN' THEN 'Mapped to ICD-10'
        WHEN dd.icd_version = 9 THEN 'Kept as ICD-9 (no crosswalk available)'
        WHEN dd.diagnosis_key = 0 THEN 'Unknown (unmapped)'
        ELSE 'Other'
    END AS crosswalk_status,
    COUNT(*) AS encounter_count
FROM dw.fact_encounter fe
JOIN dw.dim_diagnosis dd ON fe.primary_dx_key = dd.diagnosis_key
JOIN dw.dim_date d ON fe.encounter_date_key = d.date_key
WHERE d.full_date < '2015-10-01'
  AND fe.source_campus = 'Memorial'
GROUP BY
    CASE
        WHEN dd.icd_version = 10 AND dd.icd_code <> 'UNKNOWN' THEN 'Mapped to ICD-10'
        WHEN dd.icd_version = 9 THEN 'Kept as ICD-9 (no crosswalk available)'
        WHEN dd.diagnosis_key = 0 THEN 'Unknown (unmapped)'
        ELSE 'Other'
    END;


-- =====================================================
-- CHECK 6: Provider NPI Validity
-- What % of encounters have a valid (non-Unknown) provider?
-- =====================================================
PRINT '';
PRINT '--- CHECK 6: Provider Coverage ---';

SELECT
    source_campus,
    COUNT(*) AS total_encounters,
    SUM(CASE WHEN provider_key = 0 THEN 1 ELSE 0 END) AS unknown_provider,
    CAST(SUM(CASE WHEN provider_key > 0 THEN 1 ELSE 0 END) * 100.0 / COUNT(*) AS DECIMAL(5,2))
        AS valid_provider_pct,
    CASE
        WHEN CAST(SUM(CASE WHEN provider_key > 0 THEN 1 ELSE 0 END) * 100.0 / COUNT(*) AS DECIMAL(5,2)) >= 95.0
        THEN 'PASS (≥95%)' ELSE 'WARN (<95%)'
    END AS result
FROM dw.fact_encounter
GROUP BY source_campus;


-- =====================================================
-- CHECK 7: Spot Check — Trace One Patient Across Campuses
-- Verify Alice Johnson's EMPI unification
-- =====================================================
PRINT '';
PRINT '--- CHECK 7: Cross-Campus Patient Spot Check ---';

-- Find Alice's EMPI
SELECT
    xref.empi_id,
    xref.source_campus,
    xref.source_patient_id,
    xref.match_confidence,
    xref.match_method,
    phi.full_name,
    phi.date_of_birth
FROM dw.patient_crossref xref
JOIN dw.dim_patient dp ON xref.empi_id = dp.empi_id AND dp.is_current = 1
JOIN phi.patient_phi phi ON dp.patient_key = phi.patient_key
WHERE phi.full_name LIKE '%Alice%Johnson%';

-- All of Alice's encounters across all campuses
SELECT
    fe.source_campus,
    d.full_date AS encounter_date,
    fe.encounter_type_name,
    prov.provider_name,
    dx.icd_code,
    dx.description AS diagnosis
FROM dw.fact_encounter fe
JOIN dw.dim_patient dp ON fe.patient_key = dp.patient_key
JOIN phi.patient_phi phi ON dp.patient_key = phi.patient_key
JOIN dw.dim_date d ON fe.encounter_date_key = d.date_key
JOIN dw.dim_provider prov ON fe.provider_key = prov.provider_key
JOIN dw.dim_diagnosis dx ON fe.primary_dx_key = dx.diagnosis_key
WHERE phi.full_name LIKE '%Alice%Johnson%'
ORDER BY d.full_date;


PRINT '';
PRINT '============================================';
PRINT '  RECONCILIATION COMPLETE';
PRINT '  All FAIL results require resolution';
PRINT '  before go-live sign-off.';
PRINT '============================================';
GO
