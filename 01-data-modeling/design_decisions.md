# Data Model Design Decisions

## 1. PHI Isolation via Schema Separation

**Decision**: Split patient data into `phi.patient_phi` (identifiable) and `dw.dim_patient` (de-identified).

**Rationale**: HIPAA's Minimum Necessary Rule requires that analysts only access the PHI they need. Most reporting (encounter volume, claim amounts, LOS trends) doesn't require patient names or SSNs.

- `dw.dim_patient` contains only `gender`, `age_at_first_enc`, `zip3`, and `payer_type` — sufficient for population health analytics while meeting HIPAA Safe Harbor de-identification standards.
- `phi.patient_phi` is restricted to the patient access team and clinical users with a documented business need.
- SQL Server Row-Level Security or Dynamic Data Masking can be layered on for additional controls.

**When I'd choose differently**: In a small clinic with 2-3 analysts who all have BAAs (Business Associate Agreements), the schema separation might be overkill.

---

## 2. Enterprise Master Patient Index (EMPI)

**Decision**: Create a separate `dw.patient_crossref` table that maps all source patient IDs to a single `empi_id`, rather than merging records directly.

**Rationale**: Patient matching is inherently uncertain. Alice Johnson at Memorial (MRN: MEM-100001) is the same person as Alice Johnson at Lakeside (ID: 6789-001) and Riverside (ID: 1). Rather than destructively merging, we:

- Preserve every source record with its original ID
- Link them through `patient_crossref` with a `match_confidence` score
- Allow manual verification by HIM (Health Information Management) staff
- Support easy un-merging if a match is later found to be incorrect

This is how Epic, Cerner, and other major EHR systems handle the Master Patient Index problem.

---

## 3. ICD-9 → ICD-10 Crosswalk (Not Conversion)

**Decision**: Historical ICD-9 diagnoses are crosswalked to ICD-10 equivalents using the CMS General Equivalence Mappings (GEMs), but the original ICD-9 code is preserved in the lineage.

**Rationale**: The US mandated ICD-10 adoption on October 1, 2015. Memorial has pre-2015 encounters with ICD-9 codes. Simply replacing them would lose clinical specificity (ICD-10 has ~70,000 codes vs ICD-9's ~14,000).

- `dim_diagnosis` stores both ICD-9 and ICD-10 entries with an `icd_version` flag
- The crosswalk maps ICD-9 → ICD-10 for unified reporting
- One-to-many mappings are flagged for clinical review rather than silently picking one
- This enables both historical accuracy and forward-looking analytics

---

## 4. Star Schema for Healthcare (Encounter-Centric)

**Decision**: Two fact tables — `fact_encounter` (clinical grain) and `fact_claim` (financial grain) — sharing conformed dimensions.

**Rationale**: Healthcare naturally separates into clinical and financial domains:

- **Clinical analysts** ask: "What's our readmission rate for heart failure patients by provider?"  
  → `fact_encounter` with `dim_patient`, `dim_provider`, `dim_diagnosis`

- **Revenue cycle analysts** ask: "What's our denial rate by payer for ED claims?"  
  → `fact_claim` with `payer_master`, `dim_facility`, `dim_date`

- **Executives** ask questions spanning both: "How does length of stay correlate with claim denials?"  
  → Join `fact_encounter` to `fact_claim` via `encounter_key`

Conformed dimensions (patient, provider, date, facility) ensure consistent results across both.

---

## 5. Surrogate Keys for All Dimensions

**Decision**: Auto-increment `INT` surrogate keys decouple the warehouse from source system IDs.

**Healthcare-specific rationale**: Hospital systems frequently change — EHR migrations, acquisitions, MRN reassignments. If Riverside's PatientID auto-increment was used as a FK in fact tables, any source system migration would cascade into the warehouse. Surrogate keys absorb this instability.

---

## 6. Provider Validation with Unknown Sentinel

**Decision**: Provider NPI is validated (10-digit Luhn-checkable format). Invalid NPIs map to `provider_key = 0` (Unknown).

**Rationale**: Riverside has providers with `NPI = 'N/A'` and `NPI = 'pending'`. These are real encounters that need to be loaded — we can't reject them. The Unknown provider sentinel:

- Preserves the encounter/claim data
- Makes the data gap visible and queryable: `WHERE provider_key = 0`
- Triggers a data quality alert for the credentialing team to resolve

---

## 7. Reporting View Layer (rpt schema)

**Decision**: Create backward-compatible views in the `rpt` schema that present data in the format existing SSRS reports expect.

**Rationale**: MeridianHealth has 40+ existing SSRS reports built against the legacy schemas. Rewriting all reports simultaneously creates risk and consumes analyst time. Instead:

- `rpt.vw_patient_encounters` presents a flattened view that looks like the old `encounters` table
- SSRS reports update their data source to the EDW but their queries remain largely unchanged
- Over time, reports are migrated to use star schema joins directly (or rebuilt in Power BI)

This is a phased approach that ensures **business continuity** during migration.

---

## 8. Fiscal Year Starting July 1

**Decision**: The `dim_date.fiscal_year` starts in July, not January.

**Rationale**: Many US healthcare organizations align their fiscal year with the federal fiscal year (October) or use a July start to align with residency program cycles. MeridianHealth uses July. Pre-computing fiscal attributes eliminates errors in quarterly reports and avoids every analyst writing their own fiscal logic.

---

## 9. Stakeholder Decisions Documented

The following decisions required stakeholder input and are recorded here for traceability:

| Decision | Stakeholder | Resolution |
|---|---|---|
| How to handle patients seen at multiple campuses | VP of HIM | Use EMPI with Tier 1/2 auto-merge, Tier 3 manual review |
| Keep ICD-9 or convert everything to ICD-10 | Chief Medical Officer | Crosswalk to ICD-10 for reporting; preserve ICD-9 in lineage |
| What constitutes an "Outpatient" encounter | Clinical Informatics | Office visits + telehealth = Outpatient; ED = separate category |
| Acceptable claim status values | Revenue Cycle Director | Four standardized values: Paid, Denied, Pending, Appealed |
| Who can access PHI in the warehouse | Privacy Officer | Only HIM staff and credentialed clinical users with signed BAA |
| SSRS report migration timeline | BI Manager | Phase 1: view layer (day 1). Phase 2: rebuild in Power BI (6 months) |
