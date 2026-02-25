# Power BI Semantic Model Design — MeridianHealth EDW

## Purpose

This document defines how Power BI connects to the MeridianHealth EDW and specifies the semantic model (dataset) structure for clinical and financial dashboards. This is the **Phase 2 BI strategy** — replacing legacy SSRS reports with interactive Power BI dashboards.

---

## Connection Architecture

```
┌──────────────┐    DirectQuery     ┌──────────────────┐
│  Power BI    │◄──────────────────►│  MeridianHealth  │
│  Service     │    (live queries)  │  EDW (SQL 2022)  │
│              │                    │                  │
│  Dashboards: │    Import Mode     │  Schemas:        │
│  • Clinical  │◄──────────────────►│  • dw.*  (facts) │
│  • Financial │  (scheduled refresh│  • ref.* (dims)  │
│  • Executive │   every 4 hours)   │  • rpt.* (views) │
└──────────────┘                    └──────────────────┘
```

**Mode recommendation**:
- **Import** for most dashboards (better performance, 4-hour refresh is acceptable)
- **DirectQuery** only for the operational Daily Census dashboard (needs near-real-time)

---

## Semantic Model: Star Schema Tables

### Data Source: Connect directly to `dw.*` and `ref.*` schemas (not the `rpt.*` views)

Power BI's Tabular model is optimized for star schemas. Import the following tables:

| Table | Role | Relationship | Notes |
|---|---|---|---|
| `dw.fact_encounter` | Fact | Many-to-one → all dims | Primary clinical fact table |
| `dw.fact_claim` | Fact | Many-to-one → all dims; Many-to-one → fact_encounter | Financial fact table |
| `dw.dim_date` | Dimension | One-to-many → fact_encounter (3 roles), fact_claim | Mark as Date Table in PBI |
| `dw.dim_patient` | Dimension | One-to-many → both facts | Filter: `is_current = 1` |
| `dw.dim_provider` | Dimension | One-to-many → fact_encounter | Filter: `is_current = 1` |
| `dw.dim_diagnosis` | Dimension | One-to-many → fact_encounter | |
| `dw.dim_facility` | Dimension | One-to-many → both facts | |
| `ref.payer_master` | Dimension | One-to-many → fact_claim | |

### Relationships

```
dim_date ──────────┐
  (date_key)       │
                   │ encounter_date_key
dim_patient ───────┼──── fact_encounter ──── fact_claim
  (patient_key)    │         │                  │
                   │         │ encounter_key     │
dim_provider ──────┤         └──────────────────┘
  (provider_key)   │
                   │
dim_diagnosis ─────┤
  (diagnosis_key)  │
                   │
dim_facility ──────┘
  (facility_key)

ref.payer_master ──── fact_claim
  (payer_key)
```

### Role-Playing Date Dimension

`dw.dim_date` connects to `fact_encounter` via three relationships:
- `encounter_date_key` (active — default filter context)
- `admit_date_key` (inactive — activate with `USERELATIONSHIP()`)
- `discharge_date_key` (inactive)

In DAX measures that need admit or discharge dates:
```dax
Avg LOS by Admit Month = 
CALCULATE(
    AVERAGE(fact_encounter[length_of_stay]),
    USERELATIONSHIP(fact_encounter[admit_date_key], dim_date[date_key])
)
```

---

## Key DAX Measures

### Clinical Measures

```dax
// Total Encounters
Total Encounters = COUNTROWS(fact_encounter)

// ED Volume
ED Visits = CALCULATE(COUNTROWS(fact_encounter), fact_encounter[encounter_type_code] = "ED")

// Average Length of Stay (Inpatient)
Avg LOS Inpatient = 
CALCULATE(
    AVERAGE(fact_encounter[length_of_stay]),
    fact_encounter[encounter_type_code] = "IP"
)

// 30-Day Readmission Rate (simplified)
Readmission Rate = 
VAR TotalDischarges = CALCULATE(
    COUNTROWS(fact_encounter),
    fact_encounter[encounter_type_code] = "IP",
    NOT(ISBLANK(fact_encounter[discharge_date_key]))
)
VAR Readmissions = CALCULATE(
    COUNTROWS(fact_encounter),
    fact_encounter[encounter_type_code] IN {"IP", "ED"},
    -- Logic for 30-day window would use a calculated table
    TRUE()
)
RETURN DIVIDE(Readmissions, TotalDischarges, 0)
```

### Financial Measures

```dax
// Total Charges
Total Charges = SUM(fact_claim[charge_amount])

// Total Collected
Total Collected = SUM(fact_claim[paid_amount])

// Collection Rate
Collection Rate = DIVIDE([Total Collected], [Total Charges], 0)

// Denial Rate
Denial Rate = 
DIVIDE(
    CALCULATE(COUNTROWS(fact_claim), fact_claim[claim_status] = "Denied"),
    COUNTROWS(fact_claim),
    0
)

// Average Claim Value
Avg Claim Value = AVERAGE(fact_claim[charge_amount])
```

---

## Planned Dashboards

| Dashboard | Audience | Key Visuals | Refresh |
|---|---|---|---|
| **Executive Summary** | C-Suite | KPI cards, trend lines, payer mix donut | 4 hours |
| **Clinical Operations** | CMO, Dept Heads | ED volume by hour, LOS distribution, readmission trend | 4 hours |
| **Revenue Cycle** | CFO, Rev Cycle | AR aging waterfall, denial by payer/reason, collection trend | 4 hours |
| **Provider Scorecard** | VP Medical Affairs | Provider comparison table, volume/LOS/denials per provider | Daily |
| **Daily Census** | Nurse Managers | Current inpatient count by unit, admit/discharge flow | DirectQuery |
| **Population Health** | Quality Team | Diagnosis prevalence, chronic disease cohorts, payer distribution | Weekly |

---

## Row-Level Security (RLS)

Implement RLS so campus administrators see only their campus data:

```dax
// RLS Role: Memorial Campus
[source_campus] = "Memorial" || [campus_name] = "Memorial"

// RLS Role: Lakeside Campus  
[source_campus] = "Lakeside" || [campus_name] = "Lakeside"

// RLS Role: System-Wide (executives)
// No filter — sees all data
```

Apply RLS roles to `fact_encounter`, `fact_claim`, and `dim_facility`.

---

## PHI Considerations in Power BI

- **Do NOT import `phi.patient_phi`** into the general Power BI dataset
- Patient-identifiable dashboards require a separate, restricted dataset with PHI
- Use Power BI sensitivity labels: mark PHI datasets as "Highly Confidential"
- Disable export-to-Excel and print for PHI-containing reports
- All PHI dataset access must be logged (Power BI audit log + EDW audit.phi_access_log)
