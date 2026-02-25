/*
=============================================================================
  SLOW QUERIES — Legacy Healthcare System Performance Problems
  
  Common analyst and executive queries that performed poorly against
  the legacy Memorial database due to:
    - String-typed dates and amounts
    - No indexes on clinical code columns
    - Cross-table joins on free-text fields
    - Correlated subqueries for patient history lookups
=============================================================================
*/

USE MeridianHealth_Memorial;
GO

-- =====================================================
-- QUERY 1: Heart Failure Readmission Rate
-- "What % of heart failure patients return within 30 days?"
-- Problem: Self-join on string dates, no index on diagnosis_code
-- Legacy runtime: ~180 seconds on 500K encounters
-- =====================================================
SELECT
    COUNT(DISTINCT initial.mrn) AS hf_patients,
    COUNT(DISTINCT readmit.mrn) AS readmitted_patients,
    CAST(COUNT(DISTINCT readmit.mrn) * 100.0 / NULLIF(COUNT(DISTINCT initial.mrn), 0)
        AS DECIMAL(5,2)) AS readmission_rate_pct
FROM dbo.encounters initial
LEFT JOIN dbo.encounters readmit
    ON initial.mrn = readmit.mrn                                -- string join
    AND readmit.encounter_date > initial.discharge_date
    AND DATEDIFF(DAY, initial.discharge_date, readmit.encounter_date) <= 30
    AND readmit.encounter_type IN ('Inpatient', 'IP', 'ER', 'ED')
WHERE initial.diagnosis_code IN ('428.0', 'I50.9')              -- mixed ICD-9/10
  AND initial.encounter_type IN ('Inpatient', 'IP')
  AND initial.discharge_date IS NOT NULL;


-- =====================================================
-- QUERY 2: Revenue by Payer and Department
-- Problem: Joining billing to encounters on unindexed INT,
--          string currency amounts, inconsistent payer codes
-- Legacy runtime: ~90 seconds
-- =====================================================
SELECT
    e.department,
    b.payer_name,
    SUM(b.charge_amount) AS total_charges,
    SUM(b.payment_amount) AS total_payments,
    SUM(b.charge_amount) - SUM(b.payment_amount) - SUM(ISNULL(b.adjustment_amount, 0))
        AS outstanding_balance,
    COUNT(*) AS claim_count
FROM dbo.billing b
JOIN dbo.encounters e ON b.encounter_id = e.encounter_id
GROUP BY e.department, b.payer_name
ORDER BY total_charges DESC;


-- =====================================================
-- QUERY 3: Patient Encounter History
-- "Show me all encounters for a specific patient"
-- Problem: Table scan on every query, no patient index
-- Legacy runtime: ~15 seconds (should be <100ms)
-- =====================================================
SELECT
    p.first_name + ' ' + p.last_name AS patient_name,
    e.encounter_date,
    e.encounter_type,
    e.department,
    e.diagnosis_code,
    e.diagnosis_desc,
    e.attending_physician,
    e.length_of_stay,
    (SELECT SUM(charge_amount) FROM dbo.billing b WHERE b.encounter_id = e.encounter_id)
        AS total_charges     -- correlated subquery!
FROM dbo.patients p
JOIN dbo.encounters e ON p.mrn = e.mrn                          -- string join
WHERE p.last_name = 'Johnson' AND p.first_name = 'Alice'
ORDER BY e.encounter_date DESC;


-- =====================================================
-- QUERY 4: Monthly ED Volume with Average LOS
-- Problem: String encounter_type has 6 different representations
-- Legacy runtime: ~45 seconds
-- =====================================================
SELECT
    YEAR(encounter_date) AS yr,
    MONTH(encounter_date) AS mo,
    COUNT(*) AS ed_visits,
    AVG(CAST(length_of_stay AS FLOAT)) AS avg_los_days,
    COUNT(CASE WHEN diagnosis_code LIKE 'I2%' THEN 1 END) AS cardiac_cases
FROM dbo.encounters
WHERE encounter_type IN ('ER', 'ED', 'Emergency Room')         -- must list all variants
  AND encounter_date >= '2023-01-01'
GROUP BY YEAR(encounter_date), MONTH(encounter_date)
ORDER BY yr, mo;
