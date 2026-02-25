# MeridianHealth Data Governance Charter (HIPAA-Aligned)

## 1. Purpose & Scope

This charter establishes data governance for the MeridianHealth Enterprise Data Warehouse. It ensures compliance with HIPAA (Privacy Rule, Security Rule, and Breach Notification Rule), supports clinical quality reporting, and enables trusted analytics.

---

## 2. HIPAA-Specific Controls

### Protected Health Information (PHI) Handling

| Control | Implementation |
|---------|---------------|
| **PHI Isolation** | All identifiable patient data stored in `phi` schema; analytical queries use de-identified `dw` schema |
| **Encryption at Rest** | Transparent Data Encryption (TDE) enabled on MeridianHealth_EDW database |
| **Encryption in Transit** | All connections require TLS 1.3 minimum |
| **Access Auditing** | Every SELECT against `phi.*` logged to `audit.phi_access_log` via database trigger |
| **Minimum Necessary** | Analysts access `dw` schema only; `phi` schema requires documented business justification |
| **De-identification** | `dw.dim_patient` contains only: gender, age_at_first_enc, zip3, payer_type (Safe Harbor compliant) |
| **SSN Protection** | SSNs hashed (SHA-256) on ingest; plaintext SSN never stored in EDW |
| **Breach Response** | Data steward notifies Privacy Officer within 1 hour of suspected PHI exposure |

### PHI Access Audit Trigger

```sql
CREATE OR ALTER TRIGGER audit.trg_phi_access
ON DATABASE
FOR SELECT
AS
BEGIN
    IF EXISTS (SELECT 1 FROM sys.dm_exec_sql_text(
        (SELECT most_recent_sql_handle FROM sys.dm_exec_connections WHERE session_id = @@SPID))
        WHERE text LIKE '%phi.%')
    BEGIN
        INSERT INTO audit.phi_access_log (user_name, action_type, table_accessed)
        VALUES (ORIGINAL_LOGIN(), 'SELECT', 'phi schema');
    END
END;
```

---

## 3. Data Ownership & Stewardship

| Data Domain | Data Owner | Data Steward | Classification |
|---|---|---|---|
| Patient PHI | Chief Privacy Officer | HIM Director | **HIPAA Protected** |
| Clinical Encounters | Chief Medical Officer | Clinical Informatics Lead | Restricted |
| Claims & Billing | CFO | Revenue Cycle Director | Restricted |
| Provider Master | VP of Medical Affairs | Credentialing Manager | Internal |
| Reference Data (ICD-10, CPT) | Data Architect | Data Engineer | Public (CMS-sourced) |

---

## 4. Data Quality Standards

| Dimension | Healthcare Standard | Threshold | Monitoring |
|---|---|---|---|
| **Completeness** | Patient records: name, DOB, gender required | ≥ 99.5% | Daily automated checks |
| **Validity** | All ICD-10 codes exist in CMS reference | 100% | Pre-load validation |
| **Validity** | All NPIs pass 10-digit format check | ≥ 95% | Provider load + daily scan |
| **Uniqueness** | One current EMPI per patient | 0 duplicates | Weekly EMPI integrity scan |
| **Timeliness** | Encounters loaded within 24 hours of discharge | ≥ 98% | ETL monitoring |
| **Consistency** | Revenue totals match source systems | ±$1.00/campus | Daily reconciliation |
| **Accuracy** | Claim status reflects actual payer adjudication | Spot-check quarterly | Revenue cycle audit |

---

## 5. Role-Based Access Control

| Role | `stg` | `phi` | `dw` | `ref` | `audit` | `rpt` |
|------|-------|-------|------|-------|---------|-------|
| Clinical Analyst | — | SELECT (with BAA) | SELECT | SELECT | — | SELECT |
| BI Developer / SSRS | — | — | SELECT | SELECT | — | SELECT |
| Revenue Cycle Analyst | — | — | SELECT | SELECT | — | SELECT |
| Data Engineer / ETL | READ/WRITE | READ/WRITE | READ/WRITE | READ | WRITE | READ/WRITE |
| Data Architect | ALL | ALL | ALL | ALL | ALL | ALL |
| Privacy Officer | — | AUDIT only | — | — | SELECT | — |

---

## 6. Data Retention (HIPAA + State Requirements)

| Data Category | Retention | Legal Basis | Action After |
|---|---|---|---|
| Adult patient records | 10 years from last encounter | WA State RCW 70.41.190 | Archive to cold storage |
| Minor patient records | Until age 21 + 3 years | WA State | Archive |
| Claims/billing data | 7 years | IRS + CMS | Archive |
| Audit logs (PHI access) | 6 years | HIPAA §164.530(j) | Archive |
| Staging data | 90 days | Internal policy | Purge |
| De-identified analytics | 10 years | Aligned with clinical | Archive |

---

## 7. Issue Resolution & Escalation

### Data Issue Categories

| Severity | Definition | Response Time | Escalation |
|---|---|---|---|
| **Critical** | PHI exposure, revenue reconciliation failure, patient misidentification | 1 hour | Privacy Officer + CIO |
| **High** | ETL failure, >1% missing encounter data, invalid NPI on loaded records | 4 hours | Data Architect + Steward |
| **Medium** | Claim status inconsistency, ICD-9 crosswalk gaps, SSRS report discrepancy | 24 hours | Data Steward |
| **Low** | Cosmetic data issues, non-critical missing fields | 5 business days | Data Engineer |

### Stakeholder Resolution Process

When a data issue is identified that requires a business decision (not just a technical fix):

1. Data Steward documents the issue with examples
2. Impacted Data Owner is notified with a recommendation
3. Resolution meeting scheduled within SLA (by severity)
4. Decision documented in the governance log
5. ETL/schema updated to prevent recurrence
6. Post-fix validation confirms the fix

---

## 8. Governance Review Schedule

| Meeting | Frequency | Key Agenda |
|---|---|---|
| Data Quality Standup | Weekly | Review automated check failures, ETL errors |
| EMPI Review Board | Bi-weekly | Resolve Tier 3 patient match candidates |
| Governance Committee | Monthly | Quality scorecards, policy updates, access reviews |
| HIPAA Compliance Audit | Annually | PHI access log review, risk assessment |
