# Migration Runbook: Three Campus Databases → MeridianHealth EDW

## Migration Overview

| Item | Detail |
|------|--------|
| **Sources** | MeridianHealth_Memorial (SQL Server 2014), MeridianHealth_Lakeside (SQL Server 2014), MeridianHealth_Riverside (SQL Server 2016) |
| **Target** | MeridianHealth_EDW (SQL Server 2022) |
| **Strategy** | Phased ETL migration with 30-day parallel run |
| **Data Volume** | ~5M encounters, ~15M claim lines, ~800K unique patients |
| **Compliance** | HIPAA: PHI encrypted in transit (TLS 1.3) and at rest (TDE) |
| **Rollback Window** | 48 hours per phase; full rollback available for 30 days |

---

## Phase 1: Reference Data & Dimensions (Weekend 1)

**Duration**: 4 hours | **Risk**: Low

1. Deploy EDW schema (`unified_data_model.sql`)
2. Load reference tables: `ref.icd10_codes`, `ref.icd9_to_icd10_crosswalk`, `ref.payer_master`, `ref.encounter_type_map`
3. Populate `dw.dim_date` (2010–2030)
4. Load `dw.dim_facility` from all 3 campus department lists
5. Validate: row counts, referential integrity, spot checks

**Rollback**: Drop and recreate EDW database from backup.

---

## Phase 2: Patient EMPI & Provider Master (Weekend 2)

**Duration**: 8 hours | **Risk**: Medium (patient matching is the hardest step)

### Step 2a: Data Profiling (pre-migration)
Run `data_profiling_queries.sql` against all 3 sources. Review results with HIM team.

### Step 2b: Patient Matching
1. Extract all patients from 3 campuses into `stg.patient_staging`
2. Run Tier 1 matching (exact SSN4 + DOB + normalized last name)
3. Run Tier 2 matching (DOB + name prefix) on unmatched records
4. Flag Tier 3 candidates for manual review queue
5. Generate EMPI IDs for all matched groups and singletons
6. Load `dw.dim_patient`, `phi.patient_phi`, `dw.patient_crossref`

### Step 2c: Provider Master
1. Extract distinct providers from all encounter tables
2. Validate NPI format (10 digits, Luhn check)
3. Deduplicate by NPI (same provider may appear at multiple campuses)
4. Load `dw.dim_provider`, map invalid NPIs to Unknown (key=0)

### Step 2d: Validate
- EMPI count vs. expected unique patients (accounting for cross-campus overlap)
- Provider NPI validity rate (target: ≥95%)
- Cross-reference spot checks: verify 20 known cross-campus patients

**Rollback**: Truncate patient/provider dimensions and crossref table. Re-run from Step 2b.

---

## Phase 3: Clinical Encounters (Weekend 3)

**Duration**: 6 hours | **Risk**: Medium

1. Migrate Memorial encounters (oldest first — includes ICD-9 crosswalk)
2. Migrate Lakeside encounters
3. Migrate Riverside encounters
4. Each campus migration:
   - Standardize encounter type via `ref.encounter_type_map`
   - Crosswalk ICD-9 → ICD-10 for pre-2015 records
   - Look up dimension keys (patient via crossref, provider via NPI, diagnosis, facility)
   - Log to `audit.load_log` per batch

### Validate
- Row count: source encounter totals vs. `fact_encounter` (expect exact match — no dedup at encounter level)
- Date range check: no encounters before 2010 or after today
- FK integrity: all dimension keys resolve
- ICD-9 crosswalk audit: count of exact vs. approximate vs. unmapped

**Rollback**: Truncate `fact_encounter`. Dimensions remain intact.

---

## Phase 4: Claims/Billing (Weekend 4)

**Duration**: 6 hours | **Risk**: Medium-High (financial reconciliation is critical)

1. Migrate Memorial billing
2. Migrate Lakeside charges
3. Migrate Riverside claims
4. Each campus:
   - Standardize payer codes via mapping table
   - Standardize claim status
   - Validate CPT code format
   - Resolve encounter FK (claim must link to a migrated encounter)
   - Log orphaned claims (no matching encounter) for review

### Validate (most critical step)
- **Revenue reconciliation**: Total charges per campus must match within ±$1.00
- **Claim count**: Source claim counts vs. `fact_claim` (expect exact or documented rejections)
- **Payer distribution**: Verify payer mix percentages are consistent pre/post migration
- **Status distribution**: Paid/Denied/Pending ratios should be stable

**Rollback**: Truncate `fact_claim`. Re-run from step 1 of Phase 4.

---

## Phase 5: Reporting Cutover (Week 5)

**Duration**: 5 business days (parallel run)

### Day 1: Deploy Reporting Layer
- Create `rpt.*` views (see `05-downstream-compatibility/ssrs_view_layer.sql`)
- Update SSRS data sources to point to EDW
- Update SSIS connection managers
- Refresh Power BI dataset connections

### Days 2–5: Parallel Validation
- Run every SSRS report against both legacy and EDW sources
- Compare outputs — flag any discrepancies
- Resolve discrepancies (most will be due to deduplication being correct in EDW)
- Sign-off from BI Manager and Revenue Cycle Director

### Day 5: Go-Live Decision
- If all validations pass: Set legacy databases to READ_ONLY
- If critical issues remain: Extend parallel run by 1 week
- Communicate go-live to all stakeholders

---

## Post-Migration (Month 1)

- [ ] Monitor daily incremental ETL for errors
- [ ] Track SSRS report execution for query timeouts
- [ ] Resolve remaining Tier 3 patient matches from manual review queue
- [ ] Address invalid NPI providers with credentialing team
- [ ] Begin Power BI dashboard migration (Phase 2 of BI roadmap)
- [ ] Schedule legacy database decommission (after 90-day retention)

---

## Emergency Contacts

| Role | Name | Escalation |
|------|------|-----------|
| Data Architect | Zoe Hu | First contact for any migration issue |
| DBA | (TBD) | Database performance, backup/restore |
| HIM Director | (TBD) | Patient matching disputes |
| Revenue Cycle Director | (TBD) | Financial reconciliation sign-off |
| Privacy Officer | (TBD) | Any PHI exposure concern (immediate escalation) |
