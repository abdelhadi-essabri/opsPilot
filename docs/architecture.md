# OpsPilot — Target Architecture

## 1. Use case

IT operators handle a continuous flow of support tickets. OpsPilot helps them:

- **understand the history** — "Have we already solved a VPN timeout like this one?" (RAG),
- **analyze trends** — "How many network tickets were opened this month, by priority?" (SQL on BigQuery),
- **triage new tickets** — "What priority and category should this ticket get?" (ML classifier).

A LangGraph agent decides which capability to use for each question and composes the answer with Gemini.

## 2. High-level view

```mermaid
flowchart LR
    subgraph Sources
        SRC[Ticket exports<br/>CSV / JSON]
    end

    subgraph Data["Data Engineering"]
        GCS[(Cloud Storage<br/>raw/ processed/)]
        EVT[Eventarc]
        ING[Cloud Run Job<br/>ingestion]
        BQ[(BigQuery<br/>tickets + embeddings)]
    end

    subgraph ML["MLOps"]
        TRAIN[Vertex AI<br/>Custom Training]
        EXP[Vertex AI<br/>Experiments]
        REG[Vertex AI<br/>Model Registry]
        SCORE[Cloud Run<br/>scoring API]
    end

    subgraph GenAI["Generative AI"]
        AGENT[Cloud Run<br/>LangGraph agent API]
        GEM[Vertex AI<br/>Gemini]
        FS[(Firestore<br/>conversation memory)]
    end

    USER((Operator))

    SRC -->|upload| GCS
    GCS -->|object finalized| EVT --> ING
    ING -->|validated rows| BQ
    BQ -->|training data| TRAIN
    TRAIN --> EXP
    TRAIN --> REG --> SCORE

    USER -->|HTTPS| AGENT
    AGENT -->|LLM calls| GEM
    AGENT -->|RAG: VECTOR_SEARCH<br/>analytics: SQL| BQ
    AGENT -->|classify ticket| SCORE
    AGENT <-->|checkpoints| FS
```

### Cross-cutting platform

```mermaid
flowchart LR
    GH[GitHub repo] -->|push / PR| GHA[GitHub Actions]
    GHA -->|OIDC token| WIF[Workload Identity<br/>Federation]
    WIF -->|short-lived creds| SA[Deployer<br/>service account]
    SA --> TF[Terraform apply]
    SA --> AR[(Artifact Registry<br/>images + Python pkgs)]
    SA --> RUN[Cloud Run deploy]
    TF -.state.-> TFS[(GCS state bucket)]

    RUN -.logs.-> LOG[Cloud Logging]
    RUN -.traces.-> TRC[Cloud Trace]
    LOG --> MON[Cloud Monitoring<br/>dashboards + alerts]
    TRC --> MON
    SM[Secret Manager] -.secrets.-> RUN
```

## 3. Components

| Component | GCP service | Responsibility |
|---|---|---|
| Raw storage | Cloud Storage | Landing zone for ticket exports (`raw/`), archive of processed files (`processed/`) |
| Ingestion | Cloud Run Jobs + Eventarc + Cloud Scheduler | Validate (pydantic), clean, transform and load tickets into BigQuery, idempotently |
| Warehouse & vectors | BigQuery | Ticket tables, embeddings (`ML.GENERATE_EMBEDDING`) and similarity search (`VECTOR_SEARCH`) |
| Training & tracking | Vertex AI Training, Experiments | Train the scikit-learn classifier, log parameters and metrics |
| Model versioning | Vertex AI Model Registry | Versioned models with promotion through a quality gate |
| Model serving | Cloud Run (FastAPI) | Low-cost, scale-to-zero scoring API |
| LLM | Vertex AI — Gemini | Reasoning, tool selection, answer generation |
| Agent | LangGraph on Cloud Run (FastAPI, streaming) | Orchestrates router → tools → synthesis |
| Agent memory | Firestore | LangGraph checkpointer (conversation state per thread) |
| Artifacts | Artifact Registry | Docker images and private Python packages |
| Secrets | Secret Manager | Runtime secrets, never stored in code or images |
| IaC | Terraform (state in GCS) | All infrastructure, `dev` and `prod` environments |
| CI/CD | GitHub Actions + Workload Identity Federation | Lint, test, build, scan, deploy — without service account keys |
| Observability | Cloud Logging, Trace, Monitoring | Structured logs, OpenTelemetry traces, dashboards, alerts, LLM token/cost metrics |
| Cost guardrails | Cloud Billing budgets | Budget alerts; all compute scales to zero |

## 4. Cloud equivalence

The design relies on managed-service patterns that map directly to other clouds.

| Capability | GCP | Azure | AWS |
|---|---|---|---|
| Object storage | Cloud Storage | Blob Storage | S3 |
| Serverless containers | Cloud Run | Container Apps | App Runner / ECS Fargate |
| Batch containers | Cloud Run Jobs | Container Apps Jobs | AWS Batch / ECS tasks |
| Event routing | Eventarc | Event Grid | EventBridge |
| Data warehouse | BigQuery | Synapse / Fabric | Redshift |
| ML platform | Vertex AI | Azure Machine Learning | SageMaker |
| Foundation models | Vertex AI Gemini | Azure OpenAI | Bedrock |
| NoSQL document store | Firestore | Cosmos DB | DynamoDB |
| Container / package registry | Artifact Registry | Container Registry / Artifacts | ECR / CodeArtifact |
| Secrets | Secret Manager | Key Vault | Secrets Manager |
| Keyless CI auth | Workload Identity Federation | Workload identity federation (Entra ID) | IAM OIDC identity provider |
| Logs / metrics / traces | Cloud Logging / Monitoring / Trace | Azure Monitor / App Insights | CloudWatch / X-Ray |

## 5. Design principles

1. **Everything as code** — no manual console changes; infrastructure is reproducible from Terraform.
2. **Keyless security** — workload identities and least-privilege service accounts per service; no long-lived keys.
3. **Scale to zero** — serverless compute only; the platform costs close to nothing when idle.
4. **Small, independent services** — one container per responsibility, built from a shared uv workspace.
5. **Quality gates everywhere** — lint, types, tests and security scans on every PR; metric gates before model promotion.
6. **Observable by default** — every service emits structured logs and traces correlated by request ID.

## 6. Environments

| Environment | Purpose | Deployment |
|---|---|---|
| `dev` | Integration and experimentation | Automatic on merge to `main` |
| `prod` | Stable, demo-ready | Manual approval (GitHub Environments), progressive traffic rollout |

Each environment lives in its **own GCP project**, providing isolation of IAM, quotas and billing.
