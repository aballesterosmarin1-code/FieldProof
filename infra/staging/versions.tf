terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.50"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 6.50"
    }
  }

  # State lives in a GCS bucket created by hand before the first apply (see
  # docs/operations/staging.md). Its name is passed at init time:
  #   terraform init -backend-config="bucket=<state bucket>"
  backend "gcs" {
    prefix = "fieldproof/staging"
  }
}

provider "google" {
  region                = var.region
  user_project_override = true
  billing_project       = var.project_id
}

provider "google-beta" {
  region                = var.region
  user_project_override = true
  billing_project       = var.project_id
}
