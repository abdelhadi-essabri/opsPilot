output "docker_repository_uri" {
  description = "Base URI for pushing and pulling Docker images."
  value       = google_artifact_registry_repository.docker.registry_uri
}

output "python_repository_uri" {
  description = "Base URI of the internal Python package repository."
  value       = google_artifact_registry_repository.python.registry_uri
}

output "deployer_service_account_email" {
  description = "Email of the CI deployer service account (used by the WIF setup and the GitHub workflow)."
  value       = google_service_account.deployer.email
}