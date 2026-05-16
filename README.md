# Point Transfer Fraud Detection on Salesforce

An AI-powered fraud detection reference solution for **loyalty point transfers**, built on Salesforce Loyalty Management, Data Cloud, Einstein Discovery (CDP ML), and Einstein Generative AI (Prompt Builder). The prompt template is bound to an LLM at deploy time via the Einstein Trust Layer — swap the model without touching code.

When a member submits a request to transfer loyalty points, the pipeline decides — automatically and within seconds — whether the request is **safe to approve**, **needs human review**, or is **likely fraud**, and writes back a plain-English investigation summary for reviewers.

---

## Table of contents

- [Architecture at a glance](#architecture-at-a-glance)
- [How it works](#how-it-works)
- [Repository layout](#repository-layout)
- [Data model](#data-model)
- [Risk scoring](#risk-scoring)
- [Prerequisites](#prerequisites)
- [Setup](#setup)
- [Deploying to a scratch / sandbox org](#deploying-to-a-scratch--sandbox-org)
- [Running tests](#running-tests)
- [Limits and SLAs](#limits-and-slas)
- [Documentation](#documentation)
- [License](#license)

---

## Architecture at a glance

```mermaid
flowchart LR
    A[Member submits<br/>point transfer] --> B[Point_Transfer_Request__c<br/>inserted in Salesforce]
    B --> C[Apex Trigger +<br/>Queueable]
    C --> D[Data Cloud<br/>MApp_Data__dlm]
    C --> E[Einstein CDP ML<br/>Predicted_Transfer_Status]
    E --> F[Einstein Prompt Template<br/>Fraud_Reasoning_Generator<br/>LLM via Trust Layer]
    F --> G[Update record:<br/>AI score, category,<br/>predictors, summary]
    G --> H{Risk Category}
    H -->|Low| I1[Auto-approve]
    H -->|Medium| I2[Human review queue]
    H -->|High| I3[Hold &amp; investigate]
```

The pipeline is **fully asynchronous** — the user's save returns immediately and AI work happens in a `Queueable` chunked at 95 records per job.

## How it works

1. A `Point_Transfer_Request__c` is inserted (web or mobile channel).
2. An after-insert trigger enqueues `FraudDetectionQueueable` (with a recursion guard so the AI write-back doesn't re-fire the pipeline).
3. `FraudDetectionService` pulls contextual signals from Data Cloud (`MApp_Data__dlm`) — geo, app/OS, VPN, known-device — and POSTs a single batched payload to the CDP ML model.
4. For each prediction the service calls the `Fraud_Reasoning_Generator` prompt template, which returns a 2-sentence investigation summary from the LLM bound to the template (configured via Einstein Trust Layer — Anthropic, OpenAI, Gemini, etc. are all swappable). A deterministic fallback string is used if the prompt call fails, so the record is never left blank.
5. Five AI fields are written back in one bulk DML, and `AI_Risk_Category__c` (Low / Medium / High) drives the downstream routing decision.

A more detailed walkthrough — including the Mermaid sequence diagram — lives in [`BUSINESS_PROCESS_FLOW.md`](./BUSINESS_PROCESS_FLOW.md).

## Repository layout

```
force-app/main/default/
├── classes/
│   ├── FraudDetectionQueueable.cls          # Async orchestration, chunked at 95 records
│   ├── FraudDetectionService.cls            # Data Cloud query, ML callout, prompt callout, DML
│   ├── PointTransferRequestTriggerHandler.cls
│   ├── TestDataFactory.cls
│   └── *Test.cls                            # Apex unit tests
├── triggers/
│   └── PointTransferRequestTrigger.trigger
├── objects/
│   └── Point_Transfer_Request__c/           # Custom object + 15 fields
├── genAiPromptTemplates/
│   └── Fraud_Reasoning_Generator.genAiPromptTemplate-meta.xml
├── flows/  flowDefinitions/  layouts/  permissionsets/
├── lwc/  aura/  applications/  tabs/  flexipages/  contentassets/  staticresources/
manifest/
├── package.xml
└── destructiveChanges*.xml
BUSINESS_PROCESS_FLOW.md                     # End-to-end functional design
```

## Data model

Custom object: **`Point_Transfer_Request__c`**

| Field | Purpose |
|---|---|
| `Loyalty_Member__c` | Sender (lookup to Loyalty Member) |
| `Recipient_Member_ID__c` | Target member |
| `Transfer_Amount__c` | Points to transfer |
| `Transfer_Channel__c` | Web / Mobile / API |
| `Transfer_Status__c` | Lifecycle status |
| `Initiation_Hour__c` | 0–23, defaulted on insert |
| `Days_Since_Password_Change__c` | Account-hygiene signal |
| `Transfers_In_Last_24_Hours__c` | Velocity signal |
| `Is_Known_Recipient__c` | Sender ↔ recipient relationship flag |
| `Related_Case__c` | Investigation case link |
| `AI_Fraud_Risk_Score__c` | 0–100 (output) |
| `AI_Risk_Category__c` | Low / Medium / High (output) |
| `AI_Top_Predictors__c` | Top contributing features (output) |
| `AI_Reasoning__c` | LLM reasoning, kept for audit (output) |
| `AI_Investigation_Summary__c` | Human-readable summary for reviewers (output) |

Data Cloud DLM consumed at runtime: `MApp_Data__dlm` (mobile-app behaviour — geo, app version, VPN flag, known-device flag), joined to the request by `Membership_Number__c`.

> **On the mobile-app signal source:** mobile-app behaviour is the **recommended** input because device, geo, and VPN signals are highly predictive of point-transfer fraud — but it is **not strictly required**. If you don't ingest mobile-app logs, you can retarget this pipeline to any other Data Cloud DLM (web-session telemetry, IVR/call-centre logs, payment-fraud feed, etc.) or to PTR transactional fields alone. Doing so requires two changes outside the Apex layer:
>
> 1. **Retrain the Einstein Predictive model** (Einstein Studio / Einstein Discovery) on the alternative feature set so it exposes the new `param_…` inputs.
> 2. **Update the Batch Data Transform (BDT)** in Data Cloud that feeds the model so the new features are joined and materialised.
>
> The Apex layer (`FraudDetectionService.getBatchPredictions`) only needs its `param_…` map updated to match the retrained model's input schema. Everything else — the trigger, queueable, prompt template, and write-back — stays unchanged.

## Risk scoring

The CDP ML model returns a 0–100 fraud likelihood. The service maps it to a category:

| Category | Score | Suggested action |
|---|---|---|
| **Low** | `< 40` | Eligible for auto-approval |
| **Medium** | `40 – 69` | Route to a fraud reviewer's queue |
| **High** | `≥ 70` | Hold the transfer, open an investigation |

The four signals the live model actually consumes today are `Geo_City_Country__c`, `App_Version_OS__c`, `Is_VPN_Proxy__c`, and `Is_Known_Device__c`. PTR transactional fields (amount, hour, velocity, etc.) are **not** model inputs in the current build — see Section 5 of `BUSINESS_PROCESS_FLOW.md` for the rationale and remediation options.

## Prerequisites

- [Salesforce CLI](https://developer.salesforce.com/tools/sfdxcli) (`sf`)
- Node.js 18+ and npm
- A Salesforce org with **Loyalty Management**, **Data Cloud**, **Einstein Discovery / CDP ML**, and **Einstein Prompt Builder** enabled
- A trained CDP ML model exposing a `Predicted_Transfer_Status_CM_…` action
- **Recommended:** a `MApp_Data__dlm` Data Lake Object populated with mobile-app events keyed by `Membership_Number__c`. Optional if you retrain the model and update the BDT to use a different signal source — see the note in the Data Model section above.

## Setup

```bash
git clone https://github.com/amar-kumar9/FraudDetection.git
cd FraudDetection
npm install
```

Authenticate the CLI to your target org and set it as the default for this project:

```bash
sf org login web --alias my-org --set-default
```

## Deploying to a scratch / sandbox org

Deploy the metadata listed in `manifest/package.xml`:

```bash
sf project deploy start --manifest manifest/package.xml
```

Or push everything in `force-app/`:

```bash
sf project deploy start --source-dir force-app
```

After deploy, you'll typically need to:

1. Assign the bundled permission set(s) to running users.
2. Configure the Named Credential / External Service used by the ML and Prompt callouts.
3. Confirm the `Fraud_Reasoning_Generator` prompt template is **Active**.
4. Insert a few sample `Point_Transfer_Request__c` records with matching `MApp_Data__dlm` rows to see the pipeline produce scores.

## Running tests

LWC Jest:

```bash
npm test
```

Apex tests:

```bash
sf apex run test --code-coverage --result-format human --wait 10
```

Lint and format:

```bash
npm run lint
npm run prettier:verify
```

## Limits and SLAs

| Concern | Behaviour |
|---|---|
| User-perceived latency | Zero — the pipeline is async; the save returns immediately |
| Throughput | Up to **95 records per Queueable job**; larger volumes chain automatically |
| External callouts | Per chunk: **1 batched ML call** + **1 Prompt call per record** |
| Failure recovery | Failed Prompt → deterministic fallback summary. Failed ML → exception logged; records remain unscored and can be re-queued |
| Idempotency | Recursion guard prevents AI write-back from re-firing the pipeline |

## Documentation

- [`BUSINESS_PROCESS_FLOW.md`](./BUSINESS_PROCESS_FLOW.md) — End-to-end functional design with sequence diagram, signal-by-signal model behaviour, and operational notes.

## License

This project is provided as a reference implementation. Add a license file (for example `LICENSE`) before using it in a public or production setting.
