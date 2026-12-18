# ADR 0001 — Google Cloud Platform as cloud provider

- **Status:** Accepted
- **Date:** 2026-12-18

## Context

OpsPilot must demonstrate end-to-end industrialization of a Data & GenAI solution: data ingestion,
ML lifecycle, LLM-based agents, CI/CD, containerization and monitoring. It must run on a managed
cloud, at minimal cost (personal budget: GCP free trial credit), and use services whose patterns
transfer to Azure and AWS.

## Decision

We use **Google Cloud Platform** as the single cloud provider.

## Rationale

- **Integrated Data + AI stack:** BigQuery provides warehouse, embeddings and vector search in one
  serverless service, which avoids operating a separate vector database. Vertex AI covers training,
  experiment tracking, model registry and Gemini models.
- **Serverless by default:** Cloud Run (services and jobs) scales to zero, which keeps idle cost close to zero.
- **Keyless CI/CD:** Workload Identity Federation integrates natively with GitHub Actions OIDC.
- **Cost:** the free trial credit and the always-free tiers (BigQuery, Cloud Run, Cloud Storage, Firestore)
  cover the whole project.
- **Transferability:** every service has a direct Azure/AWS counterpart (see
  [architecture.md §4](../architecture.md#4-cloud-equivalence)), and Terraform is cloud-agnostic tooling.

## Alternatives considered

| Option | Why not chosen |
|---|---|
| Microsoft Azure | Strong fit (Azure OpenAI, Container Apps), but no free credit available for this project |
| AWS | Mature, but a comparable stack needs more services (S3 + Redshift + OpenSearch + SageMaker + Bedrock) and is more costly to run idle |
| Multi-cloud | Adds complexity without demonstrating more skills at this scale |

## Consequences

- The code isolates GCP SDK calls behind small adapters in `libs/common`, which keeps business logic portable.
- Infrastructure is written in Terraform, the same tool used on Azure and AWS.
- Team members need GCP IAM and gcloud knowledge; this is documented in each sprint design document.
