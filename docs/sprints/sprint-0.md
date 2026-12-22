# Sprint 0 — Foundations

## Goal

Set up everything later sprints depend on: a reproducible repository, a secured and budgeted GCP
environment, Terraform with remote state, keyless CI/CD authentication and a first green CI pipeline.

## Scope

### 1. Repository skeleton (local)
- Git repository, `.gitignore` protecting secrets and Terraform state.
- uv workspace: `libs/common`, `services/{ingestion,ml,agent}` with `src/` layout.
- Shared tooling config in the root `pyproject.toml`: ruff, mypy (strict), pytest with markers.
- Documentation: README, architecture, ADR 0001 and 0002, this design document.

### 2. GCP project and guardrails
- Dedicated project `opspilot-dev-<suffix>` linked to the trial billing account.
- **Budget with alert thresholds** at 25%, 50%, 90% and 100%, created before any other resource.
- Enable only the required APIs.
- Local authentication: `gcloud auth login` and `gcloud auth application-default login`.

### 3. Terraform bootstrap
- **State bucket** (Cloud Storage): versioning on, uniform bucket-level access, public access prevention.
- `infra/terraform/envs/dev` using the GCS backend.
- **Artifact Registry** repositories: Docker (images) and Python (internal packages).
- **Workload Identity Federation**: pool + GitHub OIDC provider, restricted to this repository.
- **Deployer service account** with least-privilege roles, impersonable only through WIF.

### 4. CI pipeline
- `.github/workflows/ci.yml` on pull requests and pushes to `main`:
  ruff (lint + format check), mypy, pytest with coverage, `terraform fmt -check` and `terraform validate`.
- pre-commit hooks mirroring the CI checks locally.

## Out of scope
- Application code (Sprint 1+).
- The `prod` environment (Sprint 4).

## Security considerations

| Risk | Mitigation |
|---|---|
| Leaked service account key | No keys created; CI uses WIF short-lived tokens |
| Any GitHub repo impersonating the deployer | WIF provider `attribute_condition` restricted to this repository |
| Terraform state exposure | Private bucket, uniform access, public access prevention, never in Git |
| Unexpected spend | Budget alerts; scale-to-zero services only |

## Cost estimate

| Resource | Expected monthly cost |
|---|---|
| State bucket (a few KB, Standard, `europe-west1`) | < $0.01 (the Cloud Storage free tier only covers some US regions) |
| Artifact Registry (< 0.5 GB) | ~$0 (free tier) |
| WIF, IAM, budgets | Free |
| **Total** | **~$0** |

## Definition of done
- [ ] `uv sync --all-packages` works from a fresh clone.
- [ ] `uv run ruff check .`, `uv run mypy libs services` and `uv run pytest` pass locally.
- [ ] A budget with alerts exists on the billing account.
- [ ] `terraform plan` on `envs/dev` shows no drift after apply.
- [ ] A GitHub Actions run authenticates to GCP through WIF (no secrets stored in GitHub).
- [ ] CI pipeline is green on `main`.
- [ ] Documentation reviewed.

## Tests
- Smoke unit test in `tests/unit` proving the workspace packages import correctly.
- `terraform validate` and `terraform fmt -check` in CI.
- Manual verification commands for each GCP resource, documented in the steps above.
