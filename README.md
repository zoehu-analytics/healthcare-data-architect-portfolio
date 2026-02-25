# MeridianHealth Data Platform Migration — Data Architect Portfolio Project

## Scenario

**MeridianHealth** is a regional health system with 3 hospital campuses (acquired over several years) that currently run separate legacy SQL Server 2014 databases for patient records, clinical encounters, and claims/billing. Leadership has mandated consolidation into a single **SQL Server 2022 enterprise data warehouse** to enable unified reporting, population health analytics, and regulatory compliance.

### The Problem

Each campus database has:
- Different patient ID schemes (Memorial uses MRNs, Lakeside uses SSN-based keys, Riverside uses auto-increment IDs)
- Inconsistent diagnosis coding (mix of ICD-9 and ICD-10, some free-text)
- Duplicate patient records across campuses (patients seen at multiple locations)
- No centralized provider master (NPI numbers sometimes missing or invalid)
- Claims data with varying payer code formats
- No HIPAA-compliant audit trail for PHI access
- Downstream SSRS reports and SSIS packages that must continue working post-migration

### Your Role: Data Architect

You are responsible for:

1. **Data mapping & transformation logic** — Define how 3 source schemas merge into one star schema
2. **Data quality rules** — Healthcare-specific validation (NPI format, ICD-10 codes, date logic)
3. **Data profiling, reconciliation & post-migration validation** — Prove the migration is accurate
4. **Downstream compatibility** — Ensure SSRS reports, SSIS packages, and Power BI dashboards work
5. **Stakeholder collaboration** — Resolve data issues (duplicate patients, missing providers)

---

## Project Structure

```
healthcare-data-architect-project/
│
├── README.md                              ← You are here
│
├── 01-data-modeling/
│   ├── legacy_schemas.sql                 ← 3 campus source schemas (the "before")
│   ├── unified_data_model.sql             ← Consolidated star schema (the "after")
│   ├── data_mapping_spec.md               ← Column-level source→target mapping
│   └── design_decisions.md                ← Architecture rationale
│
├── 02-migration-plan/
│   ├── migration_runbook.md               ← Phased rollout plan with rollback
│   ├── data_profiling_queries.sql         ← Pre-migration source data analysis
│   ├── transformation_etl.sql             ← ETL with healthcare-specific transforms
│   └── reconciliation_queries.sql         ← Post-migration validation suite
│
├── 03-governance-framework/
│   ├── governance_policy.md               ← HIPAA-aligned governance charter
│   ├── data_quality_rules.sql             ← Automated healthcare quality checks
│   └── lineage_catalog.md                 ← Full column-level lineage
│
├── 04-performance-tuning/
│   ├── slow_queries_before.sql            ← Legacy performance problems
│   ├── optimized_queries.sql              ← Tuned versions on new model
│   ├── indexing_strategy.sql              ← Index design with rationale
│   └── tuning_analysis.md                 ← Execution plan walkthrough
│
├── 05-downstream-compatibility/
│   ├── ssrs_view_layer.sql                ← Backward-compatible views for SSRS
│   ├── ssis_migration_guide.md            ← SSIS package update checklist
│   └── powerbi_semantic_model.md          ← Power BI dataset design notes
```

---

## Skills & Responsibilities Demonstrated

| Job Responsibility | Where Demonstrated | Key Evidence |
|---|---|---|
| Define data mapping, transformation logic, and data quality rules | `01-data-modeling/data_mapping_spec.md`, `02-migration-plan/transformation_etl.sql`, `03-governance-framework/data_quality_rules.sql` | Column-level mapping across 3 sources; ICD-9→ICD-10 crosswalk; NPI validation |
| Support data profiling, reconciliation, and post-migration validation | `02-migration-plan/data_profiling_queries.sql`, `02-migration-plan/reconciliation_queries.sql` | Source data quality assessment; row counts, revenue match, referential integrity |
| Partner with reporting teams (SSRS, SSIS, Power BI) | `05-downstream-compatibility/` | Backward-compatible view layer; SSIS migration guide; Power BI semantic model |
| Work with stakeholders to resolve data issues | `01-data-modeling/design_decisions.md`, `03-governance-framework/governance_policy.md` | Patient matching strategy; provider data cleanup; escalation matrix |
| SQL Server architecture and data modeling | `01-data-modeling/unified_data_model.sql` | Star schema, SCD Type 2, HIPAA-compliant schema separation |
| Database/platform migration planning | `02-migration-plan/migration_runbook.md` | 4-phase plan, rollback procedures, parallel-run validation |
| Data governance, lineage, and quality frameworks | `03-governance-framework/` | HIPAA governance charter, automated quality rules, column-level lineage |
| Advanced SQL and performance tuning | `04-performance-tuning/` | Columnstore indexing, query rewrites, execution plan analysis |

---

## Healthcare-Specific Considerations

This project addresses real-world healthcare data challenges:

- **HIPAA compliance**: PHI encryption, access auditing, role-based schema separation
- **Patient matching**: Probabilistic matching across campuses using name + DOB + SSN-last-4
- **Clinical coding**: ICD-9 to ICD-10 crosswalk for historical diagnosis data
- **Provider validation**: NPI format verification against CMS standards
- **Claims integrity**: Payer code standardization, charge amount reconciliation
- **Regulatory reporting**: CMS quality measures require accurate, timely data

---

## About the Author

**Zoe (Honglin) Hu** — MS Statistics, University of Washington  
Returning professional with experience at T-Mobile and Walmart in data analysis, statistical modeling, and data infrastructure. Building toward a Data Architect role by combining deep analytical expertise with healthcare data platform skills.
