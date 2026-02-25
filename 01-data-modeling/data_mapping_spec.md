# Data Mapping Specification — Source to Target

## Document Purpose

This specification defines the **column-level mapping** from each source campus system to the unified MeridianHealth EDW. It serves as the contract between the Data Architect, ETL developers, and QA validators.

---

## 1. Patient Mapping → dw.dim_patient + phi.patient_phi

### Enterprise Master Patient Index (EMPI) Strategy

Patients are matched across campuses using a **deterministic + probabilistic** approach:

| Match Tier | Criteria | Confidence | Action |
|---|---|---|---|
| **Tier 1: Exact** | SSN-last-4 + DOB + Last Name (normalized) all match | 99%+ | Auto-merge |
| **Tier 2: Strong** | DOB + First 3 chars of Last Name + First 3 chars of First Name | 90-98% | Auto-merge with flag |
| **Tier 3: Possible** | DOB matches + phonetic last name (Soundex) | 70-89% | Queue for manual review |
| **Tier 4: No match** | No criteria met | — | New EMPI assigned |

EMPI IDs are generated as `EMPI-` + 6-digit sequence (e.g., `EMPI-000001`).

### Column Mapping: phi.patient_phi

| Target Column | Memorial | Lakeside | Riverside | Transformation |
|---|---|---|---|---|
| `patient_key` | — | — | — | FK from `dw.dim_patient` |
| `full_name` | `first_name + ' ' + last_name` | `fname + ' ' + lname` | `FirstName + ' ' + LastName` | Proper case via `fn_proper_case()` |
| `date_of_birth` | `date_of_birth` | `dob` | `DateOfBirth` | Multi-format parse: `TRY_CAST` → `TRY_CONVERT(,101)` → strip time component |
| `ssn_hash` | `HASHBYTES('SHA2_256', ssn)` | — (only last 4 available) | — | Memorial: hash full SSN, then discard. Others: NULL |
| `ssn_last4` | `RIGHT(ssn, 4)` | `ssn_last4` | `SSN4` | Strip dashes/spaces, validate 4 digits |
| `address_line1` | `address_line1` | `street` | `Address` | `LTRIM(RTRIM())` |
| `city` | `city` | `city` | `City` | `LTRIM(RTRIM())` |
| `state_code` | `state` | `st` | `State` | `fn_normalize_state()`: full names → 2-letter codes |
| `zip_code` | `zip_code` | `zip` | `ZipCode` | First 5 digits only |
| `phone_normalized` | `phone` | `mobile_phone` | `Phone` | Strip all non-digits |

### Column Mapping: dw.dim_patient (de-identified analytical layer)

| Target Column | Source(s) | Transformation |
|---|---|---|
| `empi_id` | Generated | `'EMPI-' + FORMAT(sequence, '000000')` |
| `gender` | Memorial: `gender`, Lakeside: `sex`, Riverside: `Gender` | Standardize: Male/M→'M', Female/F→'F', Non-Binary/X→'X', else→'U' |
| `age_at_first_enc` | `date_of_birth` + earliest encounter date | `DATEDIFF(YEAR, dob, first_encounter_date)` |
| `zip3` | `zip_code` | `LEFT(zip_code, 3)` — de-identification per HIPAA Safe Harbor |
| `payer_key` | Insurance fields | Map to `ref.payer_master` via standardization lookup |
| `source_campus` | — | Constant per source: 'Memorial', 'Lakeside', 'Riverside' |
| `source_patient_id` | `mrn` / `patient_id` / `PatientID` | Prefixed: 'MEM-100001', 'LKS-6789-001', 'RVS-1' |

---

## 2. Encounter Mapping → dw.fact_encounter

| Target Column | Memorial | Lakeside | Riverside | Transformation |
|---|---|---|---|---|
| `encounter_date_key` | `encounter_date` | `service_date` | `VisitDate` | `FORMAT(date, 'yyyyMMdd')` → INT |
| `admit_date_key` | `admit_date` | `admission_dt` | `AdmitDateTime` | Same; NULL if outpatient |
| `discharge_date_key` | `discharge_date` | `discharge_dt` | `DischargeDateTime` | Same; NULL if outpatient |
| `patient_key` | `mrn` → EMPI lookup | `patient_id` → EMPI lookup | `PatientID` → EMPI lookup | Join via `dw.patient_crossref` |
| `provider_key` | `attending_npi` | `provider_npi` | `AttendingNPI` | Validate NPI format → lookup `dim_provider`. Invalid → key 0 |
| `primary_dx_key` | `diagnosis_code` | `primary_dx` | `PrimaryDiagnosis` | If ICD-9: crosswalk to ICD-10 first. Then lookup `dim_diagnosis` |
| `encounter_type_code` | `encounter_type` | `enc_type_code` | `VisitType` | Map via `ref.encounter_type_map` |
| `length_of_stay` | `length_of_stay` | `los_days` | `StayDays` | Direct; NULL for outpatient |
| `drg_code` | `drg_code` | `drg` | `DRGCode` | Direct; NULL if not applicable |
| `source_encounter_id` | `encounter_id` | `enc_id` | `VisitID` | Prefixed: 'MEM-1', 'LKS-1', 'RVS-1' |

### ICD-9 to ICD-10 Crosswalk Logic

```
IF encounter_date < '2015-10-01' AND diagnosis_code matches ICD-9 pattern:
    Look up ref.icd9_to_icd10_crosswalk
    IF exact match: use mapped ICD-10 code
    IF approximate: use mapped ICD-10 code + flag in audit
    IF one-to-many: use first match + flag for clinical review
    IF no match: assign diagnosis_key = 0 (Unknown) + flag
ELSE:
    Use diagnosis_code directly as ICD-10
```

---

## 3. Claims Mapping → dw.fact_claim

| Target Column | Memorial | Lakeside | Riverside | Transformation |
|---|---|---|---|---|
| `service_date_key` | `charge_date` | `service_dt` | `ServiceDate` | `FORMAT(date, 'yyyyMMdd')` → INT |
| `patient_key` | via encounter → EMPI | via encounter → EMPI | via encounter → EMPI | Join chain: claim → encounter → patient_crossref → dim_patient |
| `encounter_key` | `encounter_id` | `enc_id` | `VisitID` | Lookup via `fact_encounter.source_encounter_id` |
| `payer_key` | `payer_code` | `payer_code` | `PayerID` | Standardize via payer mapping table → `ref.payer_master` |
| `cpt_code` | `cpt_code` | `procedure_code` | `CPTCode` | Direct (validate format: 5 digits or 4 digits + modifier) |
| `charge_amount` | `charge_amount` | `amount` | `ChargeAmount` | Validate > 0; negative → reject and log |
| `paid_amount` | `payment_amount` | `paid_amount` | `PaidAmount` | `COALESCE(value, 0)` |
| `adjustment_amount` | `adjustment_amount` | `write_off` | `AdjustmentAmt` | `COALESCE(value, 0)` |
| `claim_status` | `claim_status` | `status` | `ClaimStatus` | Standardize: see table below |

### Claim Status Standardization

| Source Values | Standard Value |
|---|---|
| 'Paid', 'PAID', 'paid', 'Approved' | **Paid** |
| 'Denied', 'DENIED', 'denied', 'Rejected' | **Denied** |
| 'Pending', 'pending', 'In Review' | **Pending** |
| 'appealed', 'Appealed' | **Appealed** |

### Payer Code Standardization

| Source (Memorial) | Source (Lakeside) | Source (Riverside) | Standard Code |
|---|---|---|---|
| 'BC-001', 'BCBS001' | 'BCBS-WA' | 'BCBS-WA' | **BCBS-WA** |
| 'UHC-5001' | 'UHC' | — | **UHC** |
| 'AETNA-001' | — | — | **AETNA** |
| — | 'PREMERA' | — | **PREMERA** |
| — | — | 'MCARE' | **MEDICARE** |
| — | — | 'MCAID' | **MEDICAID** |
