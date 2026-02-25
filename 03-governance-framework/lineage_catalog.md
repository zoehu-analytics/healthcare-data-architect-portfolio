# Data Lineage Catalog — MeridianHealth EDW

## How to Read This Document

Each section traces columns from the EDW target back to the 3 campus source systems. Healthcare-specific transformations (ICD crosswalk, NPI validation, EMPI matching, SSN hashing) are highlighted.

**Legend**: 🟢 Direct | 🔵 Transformed | 🟡 Derived/Computed | 🔴 System-generated | ⚕️ Healthcare-specific logic

---

## dw.dim_patient (De-identified Analytical Layer)

| Target Column | Memorial Source | Lakeside Source | Riverside Source | Transformation | Type |
|---|---|---|---|---|---|
| `patient_key` | — | — | — | Auto-increment identity | 🔴 |
| `empi_id` | `patients.mrn` | `patient_master.patient_id` | `Patients.PatientID` | ⚕️ **EMPI Matching**: Tier 1 (SSN4+DOB+Name), Tier 2 (DOB+Name prefix). Matched patients across campuses receive the same EMPI. | ⚕️🔵 |
| `gender` | `patients.gender` | `patient_master.sex` | `Patients.Gender` | Normalize: Male/M→'M', Female/F→'F', Non-Binary→'X', else→'U' | 🔵 |
| `age_at_first_enc` | DOB + encounter dates | DOB + encounter dates | DOB + encounter dates | `DATEDIFF(YEAR, dob, earliest_encounter_date)` | 🟡 |
| `zip3` | `patients.zip_code` | `patient_master.zip` | `Patients.ZipCode` | ⚕️ `LEFT(zip, 3)` — HIPAA Safe Harbor de-identification (full zip is PHI) | ⚕️🔵 |
| `payer_key` | `patients.insurance_id` | `patient_master.payer_id` | `Patients.InsurancePolicyNum` | Map to `ref.payer_master` via standardization rules | 🔵 |
| `source_campus` | — | — | — | Constant per source | 🔴 |
| `source_patient_id` | `mrn` | `patient_id` (prefixed) | `PatientID` (prefixed) | Prefix: 'MEM-', 'LKS-', 'RVS-' | 🔵 |

---

## phi.patient_phi (HIPAA-Protected Layer)

| Target Column | Primary Source | Transformation | Type |
|---|---|---|---|
| `full_name` | Best record from EMPI group | `first_name + ' ' + last_name`, proper case | 🔵 |
| `date_of_birth` | Multi-source DOB fields | Multi-format parse: ISO, MM/DD/YYYY, strip time component | 🔵 |
| `ssn_hash` | Memorial: `patients.ssn` | ⚕️ `HASHBYTES('SHA2_256', ssn)` — plaintext SSN **never stored** in EDW | ⚕️🔵 |
| `ssn_last4` | Memorial: SSN, Lakeside: `ssn_last4`, Riverside: `SSN4` | Strip dashes/spaces, validate 4 numeric digits | 🔵 |
| `phone_normalized` | Various phone columns | Strip all non-digits: `(206) 555-0101` → `2065550101` | 🔵 |

---

## dw.fact_encounter

| Target Column | Memorial | Lakeside | Riverside | Transformation | Type |
|---|---|---|---|---|---|
| `encounter_date_key` | `encounters.encounter_date` | `clinical_encounters.service_date` | `Visits.VisitDate` | `FORMAT(date, 'yyyyMMdd')` → INT | 🔵 |
| `patient_key` | `encounters.mrn` | `clinical_encounters.patient_id` | `Visits.PatientID` | ⚕️ Lookup: source_id → `patient_crossref` → EMPI → `dim_patient.patient_key` | ⚕️🔵 |
| `provider_key` | `encounters.attending_npi` | `clinical_encounters.provider_npi` | `Visits.AttendingNPI` | ⚕️ Validate NPI (10 digits). Valid → lookup `dim_provider`. Invalid → key 0 (Unknown) | ⚕️🔵 |
| `primary_dx_key` | `encounters.diagnosis_code` | `clinical_encounters.primary_dx` | `Visits.PrimaryDiagnosis` | ⚕️ **ICD-9 Crosswalk** (Memorial pre-2015): `diagnosis_code` → `ref.icd9_to_icd10_crosswalk` → `dim_diagnosis`. Post-2015: direct ICD-10 lookup. | ⚕️🔵 |
| `encounter_type_code` | `encounters.encounter_type` | `clinical_encounters.enc_type_code` | `Visits.VisitType` | Map via `ref.encounter_type_map`: 'Inpatient'/'IP'→'IP', 'ER'/'ED'/'Emergency Room'→'ED', etc. | 🔵 |
| `drg_code` | `encounters.drg_code` | `clinical_encounters.drg` | `Visits.DRGCode` | Direct; NULL if outpatient | 🟢 |
| `length_of_stay` | `encounters.length_of_stay` | `clinical_encounters.los_days` | `Visits.StayDays` | Direct; NULL for outpatient | 🟢 |

---

## dw.fact_claim

| Target Column | Memorial | Lakeside | Riverside | Transformation | Type |
|---|---|---|---|---|---|
| `service_date_key` | `billing.charge_date` | `charges.service_dt` | `Claims.ServiceDate` | `FORMAT(date, 'yyyyMMdd')` → INT | 🔵 |
| `encounter_key` | `billing.encounter_id` | `charges.enc_id` | `Claims.VisitID` | Lookup via `fact_encounter.source_encounter_id` (prefixed) | 🔵 |
| `payer_key` | `billing.payer_code` | `charges.payer_code` | `Claims.PayerID` | ⚕️ Standardize codes: 'BC-001'/'BCBS001'→'BCBS-WA', 'MCARE'→'MEDICARE', etc. → lookup `ref.payer_master` | ⚕️🔵 |
| `cpt_code` | `billing.cpt_code` | `charges.procedure_code` | `Claims.CPTCode` | Validate format (5 digits). Direct pass-through. | 🟢 |
| `charge_amount` | `billing.charge_amount` | `charges.amount` | `Claims.ChargeAmount` | Validate > 0; MONEY → DECIMAL(12,2) | 🔵 |
| `paid_amount` | `billing.payment_amount` | `charges.paid_amount` | `Claims.PaidAmount` | `COALESCE(value, 0)` | 🔵 |
| `adjustment_amount` | `billing.adjustment_amount` | `charges.write_off` | `Claims.AdjustmentAmt` | `COALESCE(value, 0)` | 🔵 |
| `claim_status` | `billing.claim_status` | `charges.status` | `Claims.ClaimStatus` | Standardize: 'Paid'/'PAID'/'Approved'→'Paid', 'Denied'/'DENIED'/'Rejected'→'Denied', etc. | 🔵 |
| `patient_balance` | — | — | — | `charge_amount - paid_amount - adjustment_amount` (computed column) | 🟡 |

---

## Lineage Diagram

```
┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐
│    MEMORIAL      │  │    LAKESIDE      │  │   RIVERSIDE      │
│  (SQL 2014)      │  │  (SQL 2014)      │  │  (SQL 2016)      │
│                  │  │                  │  │                  │
│ patients         │  │ patient_master   │  │ Patients         │
│ encounters       │  │ clinical_enc.    │  │ Visits           │
│ billing          │  │ charges          │  │ Claims           │
└───────┬──────────┘  └───────┬──────────┘  └───────┬──────────┘
        │                     │                     │
        └─────────────┬───────┴─────────────────────┘
                      │
           ┌──────────▼──────────────┐
           │   TRANSFORMATION LAYER   │
           │                          │
           │  ⚕️ EMPI Patient Match   │
           │  ⚕️ ICD-9→ICD-10 Xwalk  │
           │  ⚕️ NPI Validation       │
           │  ⚕️ SSN Hashing          │
           │  ⚕️ Payer Standardization│
           │  • Encounter Type Map    │
           │  • Claim Status Normalize│
           └──┬────┬────┬────┬───────┘
              │    │    │    │
    ┌─────────▼┐ ┌▼────▼─┐ ┌▼──────────────┐
    │dim_patient│ │dim_   │ │ref.payer_master│
    │phi.pat_phi│ │provider│ │ref.icd10_codes │
    │pat_crossref │dim_dx │ │ref.enc_type_map│
    └─────┬─────┘ └──┬───┘ └───────┬────────┘
          │          │              │
          └──────────┼──────────────┘
                     │
        ┌────────────┼────────────┐
        │            │            │
   ┌────▼──────┐ ┌───▼──────┐  ┌─▼──────────┐
   │fact_       │ │fact_     │  │rpt.* views │
   │encounter   │ │claim     │  │(SSRS/PBI)  │
   └────────────┘ └──────────┘  └────────────┘
```
