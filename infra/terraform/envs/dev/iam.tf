# Identity used by the GitHub Actions CI (through Workload Identity Federation, step 3e).
resource "google_service_account" "deployer" {
  account_id   = "opspilot-deployer"
  display_name = "OpsPilot deployer"
  description  = "Identity used by the GitHub Actions CI to publish artifacts (${var.environment})."
}

# Least privilege: write access on each repository only, no project-level role.
resource "google_artifact_registry_repository_iam_member" "deployer_docker_writer" {
  location   = google_artifact_registry_repository.docker.location
  repository = google_artifact_registry_repository.docker.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.deployer.member
}

resource "google_artifact_registry_repository_iam_member" "deployer_python_writer" {
  location   = google_artifact_registry_repository.python.location
  repository = google_artifact_registry_repository.python.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.deployer.member
}