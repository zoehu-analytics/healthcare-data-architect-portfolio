# SSIS Package Migration Guide

## Overview

MeridianHealth has 15 existing SSIS packages that extract data from the legacy campus databases for downstream processes (nightly reporting loads, data exports to payers, CMS quality submission files). These packages must be updated to work with the new EDW.

---

## Migration Strategy

**Approach**: Update connection managers and source queries, not package logic.

Most SSIS packages use OLE DB Source components with SQL queries against legacy tables. The `rpt.*` views in the EDW are designed to return data in the same column structure, so changes are minimal.

---

## Step-by-Step Per Package

### 1. Update Connection Managers

| Setting | Legacy Value | New Value |
|---|---|---|
| Server | `MEMORIAL-SQL14` / `LAKESIDE-SQL14` / `RIVERSIDE-SQL16` | `MERIDIAN-EDW-SQL22` |
| Database | `MeridianHealth_Memorial` (etc.) | `MeridianHealth_EDW` |
| Authentication | SQL Auth (legacy) | Windows Auth (Active Directory) |
| Encryption | None | `Encrypt=Yes;TrustServerCertificate=No` |

### 2. Update Source Queries

Replace legacy table references with `rpt.*` views:

| Legacy Reference | EDW Replacement |
|---|---|
| `dbo.encounters` | `rpt.vw_patient_encounters` |
| `dbo.billing` | `rpt.vw_claims_billing` |
| `dbo.patients JOIN dbo.encounters` | `rpt.vw_patient_encounters` (already joined) |
| `dbo.billing JOIN dbo.encounters` | `rpt.vw_claims_billing` (already joined) |

### 3. Verify Column Mappings

The `rpt.*` views use the same column names as legacy tables where possible. However, check for:

- **Renamed columns**: `mrn` → `patient_id` (EMPI-based), `payer_code` → `payer_code` (standardized)
- **New columns available**: `source_campus`, `fiscal_year`, `fiscal_quarter` (can enhance reports)
- **Removed columns**: `ssn` is never exposed. If any package exports SSN, it must be redesigned with Privacy Officer approval.

### 4. Test Data Flow

For each package:
1. Run in SSMS with a `SELECT TOP 100` from the new source
2. Compare output columns and data types to legacy output
3. Execute package in SSIS development environment
4. Compare row counts and spot-check values against legacy run

---

## Package Inventory & Migration Status

| Package | Purpose | Source Change | Complexity | Status |
|---|---|---|---|---|
| `PKG_NightlyDashboard.dtsx` | Load BI dashboard staging | `encounters` → `rpt.vw_patient_encounters` | Low | To Do |
| `PKG_PayerExport_BCBS.dtsx` | Weekly claims export to BCBS | `billing` → `rpt.vw_claims_billing` | Low | To Do |
| `PKG_PayerExport_UHC.dtsx` | Weekly claims export to UHC | Same as above | Low | To Do |
| `PKG_CMS_QualitySubmit.dtsx` | Quarterly CMS quality measures | Custom query → rewrite needed | High | To Do |
| `PKG_DailyCensus.dtsx` | Morning census report data load | `encounters` → `rpt.vw_daily_census` | Low | To Do |
| `PKG_ARAgingReport.dtsx` | AR aging for revenue cycle | `billing` → `rpt.vw_claims_billing` | Medium | To Do |
| `PKG_ProviderScore.dtsx` | Provider performance scorecards | Multiple sources → `rpt.vw_provider_summary` | Medium | To Do |

---

## SSIS-Specific Gotchas

**Data type changes to watch for**:
- Legacy `MONEY` → EDW `DECIMAL(12,2)`: May cause implicit conversion warnings. Update SSIS column mappings explicitly.
- Legacy `DATETIME` → EDW `DATE` or `DATETIME2`: Some Expression Tasks may need `DT_DBTIMESTAMP2` instead of `DT_DBTIMESTAMP`.
- `patient_balance` is a computed column — it cannot be used in SSIS "INSERT" destinations if targeting the fact table directly. Use the view layer instead.

**Connection resiliency**: SQL Server 2022 supports connection retry. Add to connection string:
```
ConnectRetryCount=3;ConnectRetryInterval=10
```

**TLS requirement**: The EDW enforces TLS 1.3. Ensure the SSIS server's .NET framework supports TLS 1.3 (requires .NET 4.8+ or .NET 6+).

---

## Timeline

| Phase | Duration | Action |
|---|---|---|
| Week 1 | 3 days | Update connection managers for all 15 packages |
| Week 2 | 5 days | Update source queries + column mappings |
| Week 3 | 5 days | Test each package in dev environment |
| Week 4 | 3 days | Parallel-run: execute against both legacy and EDW, compare |
| Week 5 | 2 days | Cutover to EDW-only execution |
