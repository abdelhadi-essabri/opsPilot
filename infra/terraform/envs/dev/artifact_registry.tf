# Docker images of the OpsPilot services, pulled by Cloud Run.
resource "google_artifact_registry_repository" "docker" {
  repository_id = "opspilot-docker"
  location      = var.region
  format        = "DOCKER"
  mode          = "STANDARD_REPOSITORY"
  description   = "Docker images of the OpsPilot services (${var.environment})."

  docker_config {
    immutable_tags = true
  }

  vulnerability_scanning_config {
    enablement_config = "DISABLED"
  }

  cleanup_policy_dry_run = false

  cleanup_policies {
    id     = "delete-older-than-30d"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "2592000s" # 30 days
    }
  }

  cleanup_policies {
    id     = "keep-10-most-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }
}

# Internal Python packages (opspilot-common), published by the CI.
resource "google_artifact_registry_repository" "python" {
  repository_id = "opspilot-python"
  location      = var.region
  format        = "PYTHON"
  mode          = "STANDARD_REPOSITORY"
  description   = "Internal Python packages of OpsPilot (${var.environment})."

  vulnerability_scanning_config {
    enablement_config = "DISABLED"
  }
}