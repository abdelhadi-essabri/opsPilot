# ADR 0002 — Cloud Run over GKE for compute

- **Status:** Accepted
- **Date:** 2026-12-18

## Context

OpsPilot runs four kinds of workloads:

1. a batch ingestion job triggered by file uploads,
2. a stateless ML scoring API,
3. a stateless LangGraph agent API with streaming responses (state lives in Firestore),
4. occasional model training jobs.

Traffic is low and bursty: a demo or portfolio project is idle most of the time. Operational effort
and idle cost must be minimal, while still demonstrating containerization and production practices.

## Decision

- **Cloud Run services** run the scoring API and the agent API.
- **Cloud Run Jobs** run the ingestion pipeline.
- **Vertex AI Custom Training** runs model training.

We do **not** use GKE.

## Rationale

| Criterion | Cloud Run | GKE (Autopilot / Standard) |
|---|---|---|
| Idle cost | Scales to zero, so $0 when idle | Standard: cluster management fee plus at least one running node. Autopilot: charged per running pod, so always-on services keep billing |
| Ops effort | No cluster, nodes or upgrades to manage | Cluster upgrades, node pools, ingress and networking |
| Deployment unit | Container image, the same as for Kubernetes | Container image plus manifests or Helm |
| Progressive rollout | Built-in revision traffic splitting | Requires a service mesh or Argo Rollouts |
| Streaming (SSE) | Supported | Supported |
| Fit for this workload | Stateless HTTP and batch jobs | Better for long-running or stateful workloads, GPUs and complex networking |

## Alternatives considered

- **GKE Autopilot:** valuable Kubernetes skills, but it brings cost and complexity this workload does not need.
- **Cloud Functions:** too constrained for a FastAPI + LangGraph app and for multi-step ingestion jobs.
- **Vertex AI Endpoints for the classifier:** a deployed endpoint keeps at least one node running and
  billed 24/7. A small scikit-learn model is served cheaper from Cloud Run. Vertex AI is still used for
  training, tracking and the model registry.

## Consequences

- Services must stay **stateless** and start fast. Images are kept small, which the uv workspace enables
  with one image per service.
- Cold starts add latency on the first request. Setting `min-instances=1` on `prod` is possible if needed, at a cost.
- If needs grow (GPUs, self-hosted models, sidecars), migrating to GKE is straightforward because the
  deployment unit is already a standard container.
