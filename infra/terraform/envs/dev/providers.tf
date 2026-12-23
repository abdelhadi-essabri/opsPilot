provider "google" {
  project = var.project_id
  region  = var.region

  default_labels = {
    project     = "opspilot"
    environment = var.environment
    managed_by  = "terraform"
  }
}