terraform {
  backend "gcs" {
    bucket = "opspilot-dev-518111-tfstate"
    prefix = "envs/dev"
  }
}