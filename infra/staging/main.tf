locals {
  # APIs the staging project needs: Firebase products, the services behind
  # 2nd-gen functions (Cloud Run, Build, Artifact Registry, Eventarc, Pub/Sub),
  # App Check attestation providers, budgets and keyless CI deploys.
  services = toset([
    "androidpublisher.googleapis.com",
    "artifactregistry.googleapis.com",
    "billingbudgets.googleapis.com",
    "cloudbilling.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudfunctions.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "compute.googleapis.com",
    "eventarc.googleapis.com",
    "firebase.googleapis.com",
    "firebasehosting.googleapis.com",
    "firebaseappcheck.googleapis.com",
    "firebaserules.googleapis.com",
    "firebasestorage.googleapis.com",
    "firestore.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "identitytoolkit.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "playintegrity.googleapis.com",
    "pubsub.googleapis.com",
    "recaptchaenterprise.googleapis.com",
    "run.googleapis.com",
    "serviceusage.googleapis.com",
    "storage.googleapis.com",
    "sts.googleapis.com",
  ])

  labels = {
    app         = "fieldproof"
    environment = "staging"
    managed-by  = "terraform"
  }

  photo_bucket = "${var.project_id}-photos"
}

resource "google_project" "staging" {
  project_id      = var.project_id
  name            = var.project_name
  billing_account = var.billing_account
  folder_id       = var.folder_id == "" ? null : var.folder_id
  labels          = merge(local.labels, { firebase = "enabled" })

  auto_create_network = false
  # Destroying the project would take every inspection and photo with it.
  deletion_policy = "PREVENT"
}

resource "google_project_service" "services" {
  for_each = local.services

  project = google_project.staging.project_id
  service = each.value

  disable_on_destroy = false
}

resource "google_firebase_project" "staging" {
  provider = google-beta
  project  = google_project.staging.project_id

  depends_on = [google_project_service.services]
}

# Firebase Auth (Identity Platform): e-mail and password only, like the
# emulator setup. Accounts are created by an operator; nobody signs up.
resource "google_identity_platform_config" "auth" {
  project = google_firebase_project.staging.project

  sign_in {
    allow_duplicate_emails = false

    email {
      enabled           = true
      password_required = true
    }
  }

  client {
    permissions {
      disabled_user_signup   = true
      disabled_user_deletion = true
    }
  }

  authorized_domains = concat(
    ["localhost", "${var.project_id}.firebaseapp.com", "${var.project_id}.web.app"],
    var.console_domains,
  )
}

resource "google_firestore_database" "default" {
  project     = google_firebase_project.staging.project
  name        = "(default)"
  location_id = var.region
  type        = "FIRESTORE_NATIVE"

  concurrency_mode                  = "PESSIMISTIC"
  point_in_time_recovery_enablement = "POINT_IN_TIME_RECOVERY_ENABLED"
  delete_protection_state           = "DELETE_PROTECTION_ENABLED"
  deletion_policy                   = "ABANDON"
}

# Daily backups for the restore rehearsal (roadmap week 12). PITR above covers
# the last 7 days at minute granularity; backups reach further back.
resource "google_firestore_backup_schedule" "daily" {
  project  = google_firebase_project.staging.project
  database = google_firestore_database.default.name

  retention = "${var.backup_retention_days * 86400}s"

  daily_recurrence {}
}

# Photos: uploads, cleaned photos and thumbnails (docs/photos/pipeline.md).
# The functions read the name from functions/.env.staging.
resource "google_storage_bucket" "photos" {
  project  = google_firebase_project.staging.project
  name     = local.photo_bucket
  location = upper(var.region)
  labels   = local.labels

  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  # Soft delete keeps deleted photos restorable for a week.
  soft_delete_policy {
    retention_duration_seconds = 7 * 86400
  }

  # Multipart uploads a device abandoned never become objects but still cost
  # storage until aborted.
  lifecycle_rule {
    condition {
      age = 1
    }
    action {
      type = "AbortIncompleteMultipartUpload"
    }
  }
}

resource "google_firebase_storage_bucket" "photos" {
  provider  = google-beta
  project   = google_firebase_project.staging.project
  bucket_id = google_storage_bucket.photos.name
}
