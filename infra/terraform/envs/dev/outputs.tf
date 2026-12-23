output "docker_repository_uri" {
  description = "Base URI for pushing and pulling Docker images."
  value       = google_artifact_registry_repository.docker.registry_uri
}

output "python_repository_uri" {
  description = "Base URI of the internal Python package repository."
  value       = google_artifact_registry_repository.python.registry_uri
}