# Point Transfer Fraud Detection — Business Process Flow

## 1. Purpose

When a member submits a request to transfer loyalty points to another member, the
business needs to decide — automatically and within seconds — whether the request
is **safe to approve**, **needs human review**, or is **likely fraud**.

This solution combines:

- **Salesforce Loyalty Management** — the system of record for members and
  point transfers.
- **Salesforce Data Cloud (Data Lake Model)** — the historical mobile-app
  behaviour for each member (location, device, VPN usage, channel, etc.).
- **Einstein Discovery / CDP ML** — a trained classification model that scores
  each transfer's fraud likelihood (0–100).
- **Einstein Generative AI (Prompt Builder)** — generates a plain-English
  explanation of *why* the score was given, ready for an investigation agent
  to read. The prompt template is bound to an LLM through the Einstein Trust
  Layer; the choice of model (Anthropic, OpenAI, Gemini, etc.) is a config
  setting on the template, not a code dependency.

The output of the process is a fully classified `Point_Transfer_Request__c`
record with a risk score, risk category, top contributing factors, and a written
investigation summary.

---

## 2. Actors and systems

| Actor / System | Role in the process |
|---|---|
| **Loyalty Member** | Initiates the point transfer in the mobile app or web portal. |
| **Mobile App / Web** | Captures the transactional details and the contextual signals (geo, device, channel, VPN status). |
| **Data Cloud** (`MApp_Data__dlm`) | *Recommended* historical signal source — mobile-app event store providing the contextual features to the ML model. Swappable for any other DLM (or even removed entirely) by retraining the model and updating the Data Cloud Batch Data Transform; see Step 4 below. |
| **Salesforce CRM** (`Point_Transfer_Request__c`) | System of record for the request itself. |
| **Apex pipeline** (`PointTransferRequestTriggerHandler` → `FraudDetectionQueueable` → `FraudDetectionService`) | Orchestrates the AI workflow asynchronously, off the user's save thread. |
| **CDP ML model** (`Predicted_Transfer_Status_CM_…`) | Returns the fraud probability score (0–100) and the top contributing predictors. |
| **Einstein Prompt Template** (`Fraud_Reasoning_Generator`) | Generates the human-readable investigation summary. |
| **Investigation Agent / Reviewer** | Consumes the `AI_Investigation_Summary__c` to decide on the request. |

---

## 3. End-to-end flow

```mermaid
flowchart TD
    A[Member initiates point transfer] --> B[Web/Mobile app sends event to Salesforce]
    B --> C[Point_Transfer_Request__c inserted]
    C --> D{Before-insert trigger}
    D -->|populate Initiation_Hour, defaults| E[After-insert trigger fires]
    E --> F[PointTransferRequestTriggerHandler.handleFraudDetection]
    F --> G{Recursion guard:<br/>same record already processed?}
    G -->|yes| END1((Skip))
    G -->|no| H[Enqueue FraudDetectionQueueable<br/>chunked at 95 records/job]
    H --> I[Queueable.execute]
    I --> J[Service: query PTR + Loyalty Member info]
    J --> K[Service: query Data Cloud<br/>for matching MApp_Data__dlm]
    K --> L{Mobile data found<br/>for this member?}
    L -->|no| END2((Skip — no signals))
    L -->|yes| M[Build ML payload:<br/>Geo, App/OS, VPN, Known Device]
    M --> N[POST to CDP ML model<br/>Predicted_Transfer_Status_CM_…]
    N --> O[Receive prediction 0–100<br/>+ top contributing factors]
    O --> P[POST to Einstein Prompt Template<br/>Fraud_Reasoning_Generator]
    P --> Q{Prompt call succeeded?}
    Q -->|yes| R[Use LLM-generated summary]
    Q -->|no| R2[Fallback summary:<br/>'Risk score: X. Top predictors: …']
    R --> S[Update record:<br/>AI_Fraud_Risk_Score, AI_Top_Predictors,<br/>AI_Reasoning, AI_Investigation_Summary, AI_Risk_Category]
    R2 --> S
    S --> T{AI_Risk_Category}
    T -->|Low <40| U1[Auto-approve eligible]
    T -->|Medium 40–69| U2[Queue for human review]
    T -->|High ≥70| U3[Hold and investigate]
```

---

## 4. Step-by-step narrative

### Step 1 — Member initiates a point transfer
The member uses the mobile app or web portal to send loyalty points to another
member. The originating channel collects the amount, recipient, and contextual
metadata about the session (geo, device, VPN status, etc.).

### Step 2 — Record created in Salesforce
A `Point_Transfer_Request__c` row is inserted. The `before-insert` trigger
defaults `Initiation_Hour__c` to the current hour if not provided.

### Step 3 — Trigger enqueues async work
The `after-insert` trigger calls `PointTransferRequestTriggerHandler` which:

- Skips records already in flight (recursion guard, so the AI write-back doesn't
  re-fire the pipeline).
- Skips updates where only AI-output fields changed.
- Otherwise enqueues a single `FraudDetectionQueueable` job for up to 95 records
  per chunk.

The user's save returns immediately; nothing the user sees is blocked by the AI
work.

### Step 4 — Pull contextual signals from Data Cloud
The queueable runs in async context. The service queries the matching
`MApp_Data__dlm` row(s) by `Membership_Number__c` for every PTR in the chunk in
**one** SOQL — bulkified. The matched mobile-app record contributes the
following four signals that the model actually consumes:

| Signal | Examples |
|---|---|
| `Geo_City_Country__c` | "New York, US", "St. Petersburg, RU" |
| `App_Version_OS__c` | "iOS 17.4 / App v5.1", "Android 14 / App v5.1", "Web Browser / Chrome", "API / Script" |
| `Is_VPN_Proxy__c` | True / False |
| `Is_Known_Device__c` | True / False |

If no mobile data exists for a member, the request is skipped (the model has
nothing to score against).

> **Mobile-app data is recommended, not mandatory.** Device/geo/VPN signals
> are the strongest predictors we've found for this use case, so ingesting
> mobile-app logs into Data Cloud is the **preferred path**. However, the
> architecture does not depend on it. If you don't have mobile-app telemetry,
> you can retarget the pipeline to any other Data Cloud DLM (web-session
> telemetry, IVR/call-centre logs, payment fraud feed, third-party device
> intelligence) or to PTR transactional fields alone, by:
>
> 1. **Retraining the Einstein Predictive model** (Einstein Studio /
>    Einstein Discovery) on the alternative feature set so it exposes a new
>    set of `param_…` inputs.
> 2. **Updating the Batch Data Transform (BDT)** in Data Cloud that feeds the
>    model, so the new features are joined and materialised on the same key
>    (`Membership_Number__c` or whichever join key the new model expects).
>
> The Apex layer is intentionally thin around the model contract — only the
> `param_…` map in `FraudDetectionService.getBatchPredictions` and the SOQL
> in `getBulkMobileAppData` need to change. The trigger, queueable, prompt
> template, fallback summary, and write-back logic stay unchanged.

### Step 5 — ML scoring
The service POSTs **one batched callout** containing all members' signals to
the CDP ML model. The model returns, per record:

- `prediction` — a fraud likelihood on a **0–100** scale.
- `factors` — the top three features that pushed the score up or down, with
  signed contributions.

### Step 6 — Generative-AI explanation
For each prediction the service POSTs the score and the top predictors to the
`Fraud_Reasoning_Generator` prompt template. The Einstein prompt-templates
REST endpoint routes the request to whichever foundation model the template
is bound to and returns a 2-sentence investigation summary written for a
human reviewer.

If the prompt call fails for any reason (entitlement, transient error,
timeout), the service falls back to a deterministic
`"Risk Score: X. Top Predictors: …"` string so the record is never left blank.

### Step 7 — Persist the AI output
Five fields are written back in a single bulk DML:

| Field | Purpose |
|---|---|
| `AI_Fraud_Risk_Score__c` | 0–100 numeric score |
| `AI_Top_Predictors__c` | Comma-separated list of top contributing features |
| `AI_Reasoning__c` | Same LLM text as Investigation Summary, kept for audit |
| `AI_Investigation_Summary__c` | Human-readable summary shown to reviewers |
| `AI_Risk_Category__c` | **Low**, **Medium**, or **High** picklist |

### Step 8 — Routing decision
The risk category drives the downstream business decision:

| Category | Score range | Suggested action |
|---|---|---|
| **Low** | < 40 | Eligible for auto-approval |
| **Medium** | 40 – 69 | Route to a fraud reviewer's queue |
| **High** | ≥ 70 | Hold the transfer, open an investigation |

---

## 5. What the model considers (and what it does NOT)

### What it considers
Confirmed empirically by probing the live model with controlled inputs:

| Feature | Effect on score |
|---|---|
| **`Is_VPN_Proxy__c = true`** | **+21 to +23** — single biggest fraud signal. A VPN flag essentially guarantees a High score on its own. |
| `Geo_City_Country__c` (US city) | Strongly negative (–8 to –14). Familiar US geos drive the score down. |
| `Geo_City_Country__c` (foreign or unknown city) | Positive (+4 to +10). Unknown cities are bucketed as foreign. |
| `App_Version_OS__c` | Small effect. Mobile/web channels are roughly neutral. |
| `Is_Known_Device__c = false` | Small positive effect on its own; amplifies other risk signals when combined. |

### What it does NOT consider (current limitation)
The model does **not** take any of the following PTR transactional fields as
input today:

- `Transfer_Amount__c`
- `Initiation_Hour__c`
- `Days_Since_Password_Change__c`
- `Transfers_In_Last_24_Hours__c`
- `Is_Known_Recipient__c`
- `Recipient_Member_ID__c`

These appear on the record's page layout, which can mislead reviewers into
believing they influenced the score. They do not. Two options to address:

1. **Retrain the model** to accept these features and re-wire
   `FraudDetectionService.getBatchPredictions()` to send them as `param_…`
   inputs.
2. **Hide these fields** from the page layout until they are wired in, to
   avoid implying a relationship that isn't there.

---

## 6. Operational flow at a glance

```mermaid
sequenceDiagram
    actor M as Member
    participant App as Mobile/Web App
    participant SF as Salesforce CRM
    participant Q as Queueable
    participant DC as Data Cloud (MApp_Data__dlm)
    participant ML as Einstein ML Model
    participant GPT as Einstein Prompt (LLM)

    M->>App: Submit point transfer
    App->>SF: Create Point_Transfer_Request__c
    SF-->>App: 200 OK (returns immediately)
    SF->>Q: Enqueue FraudDetectionQueueable
    Q->>SF: SOQL — load PTR + Loyalty Member
    Q->>DC: SOQL — load MApp_Data__dlm by membership
    Q->>ML: POST batched payload (all records)
    ML-->>Q: prediction + top factors per record
    loop Per record
        Q->>GPT: POST score + predictors
        GPT-->>Q: Plain-English summary
    end
    Q->>SF: UPDATE records with AI fields
    Note over SF: AI_Risk_Category drives routing<br/>Low / Medium / High
```

---

## 7. SLAs and limits

| Concern | Behaviour |
|---|---|
| User-perceived latency | Zero — pipeline is async. The save returns immediately. |
| Throughput | Up to **95 records per Queueable job**. Larger volumes chain into additional jobs automatically. |
| External callouts per record | 2 (ML batched once per chunk; one Prompt call per record). |
| Failure recovery | A failed Prompt call falls back to a deterministic summary. A failed ML call raises an exception logged to the debug log; the records remain unscored and can be re-queued. |
| Idempotency | Recursion guard prevents the AI write-back from re-firing the pipeline. AI-only updates are detected and skipped. |

---

## 8. Glossary

| Term | Meaning |
|---|---|
| **PTR** | Point Transfer Request — the `Point_Transfer_Request__c` record. |
| **DLM** | Data Lake Model — a Data Cloud object (`__dlm` suffix) holding ingested mobile-app data. |
| **CDP ML** | Customer Data Platform Machine Learning — the Einstein Discovery model exposed as an action callout. |
| **Prompt Template** | A managed Generative-AI configuration (Einstein Prompt Builder) that calls the underlying LLM with structured inputs. |
| **Top predictors / factors** | The features the ML model identified as most influential for a given prediction. |
| **Fallback reasoning** | Deterministic summary written when the Generative-AI call fails, so the record is never blank. |
