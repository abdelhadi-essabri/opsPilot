variable "project_id" {
  description = "GCP project ID hosting the dev environment."
  type        = string
}

variable "region" {
  description = "Default GCP region for regional resources."
  type        = string
  default     = "europe-west1"
}

variable "environment" {
  description = "Environment name, used in labels and resource names."
  type        = string
  default     = "dev"
}