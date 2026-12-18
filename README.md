# OpsPilot

> GenAI assistant for IT support ticket analysis — built and industrialized end-to-end on **Google Cloud Platform**.

OpsPilot is a showcase of **Data Cloud Ops** practices applied to a realistic AI use case:

- **Data Engineering** — ingest, validate and transform IT support tickets from Cloud Storage into BigQuery.
- **MLOps** — train, track, register and serve a ticket priority/category classifier (Vertex AI).
- **Generative AI** — a **LangGraph** agent powered by **Gemini** that answers operator questions using
  RAG over resolved tickets, analytical SQL on BigQuery, and the ML classifier as a tool.
- **DevOps** — everything as code (Terraform), containerized services on Cloud Run,
  CI/CD with GitHub Actions and keyless authentication (Workload Identity Federation).
- **Observability** — structured logs, distributed traces, dashboards, alerts and LLM cost tracking.

See [docs/architecture.md](docs/architecture.md) for the target architecture.

## Repository layout

```
.
├── infra/terraform/        # Infrastructure as Code (modules + dev/prod environments)
├── libs/common/            # Shared Python package: config, logging, GCP clients
├── services/
│   ├── ingestion/          # Cloud Run Job: GCS -> validate -> transform -> BigQuery
│   ├── ml/                 # Classifier training, evaluation and scoring API
│   └── agent/              # LangGraph agent + FastAPI
├── tests/                  # unit / integration / e2e / eval (LLM evaluation suite)
├── docs/                   # architecture, ADRs, per-sprint design documents
└── .github/workflows/      # CI/CD pipelines
```

The Python code is organized as a **uv workspace**: each folder under `libs/` and `services/` is an
independent package with its own dependencies, while a single `uv.lock` keeps versions consistent.

## Prerequisites

| Tool | Purpose |
|---|---|
| [uv](https://docs.astral.sh/uv/) | Python version, dependencies and virtual environments |
| [gcloud CLI](https://cloud.google.com/sdk/docs/install) | GCP authentication and resource inspection |
| [Terraform](https://developer.hashicorp.com/terraform/install) ≥ 1.9 | Infrastructure as Code |
| git | Version control |

## Quick start

```bash
# Install Python 3.12, create .venv and install all workspace packages + dev tools
uv sync --all-packages

# Lint, type-check and test
uv run ruff check .
uv run ruff format --check .
uv run mypy libs services
uv run pytest
```

## Documentation

- [Architecture](docs/architecture.md)
- [Architecture Decision Records](docs/adr/)
- [Sprint design documents](docs/sprints/)

## Delivery model

The project is delivered in sprints. Each sprint ships three deliverables:

1. a **technical design document** (`docs/sprints/sprint-N.md`),
2. the **source code** implementing it,
3. the **tests** guaranteeing its quality.

| Sprint | Scope |
|---|---|
| 0 | Foundations: GCP project, budget, Terraform bootstrap, repo skeleton, CI |
| 1 | Data Engineering: ingestion pipeline GCS → BigQuery |
| 2 | MLOps: classifier training, registry, scoring API, quality gate |
| 3 | GenAI agent: LangGraph, RAG, tools, streaming API |
| 4 | Production readiness: observability, alerting, prod environment, progressive rollout |
