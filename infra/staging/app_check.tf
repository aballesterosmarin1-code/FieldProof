# Registered apps and App Check. Firestore and Storage start UNENFORCED: the
# App Check metrics show how many requests carry valid tokens before anyone
# flips var.app_check_enforcement to ENFORCED (docs/operations/staging.md).

resource "google_firebase_android_app" "mobile" {
  provider      = google-beta
  project       = google_firebase_project.staging.project
  display_name  = "FieldProof mobile (staging)"
  package_name  = var.android_package_name
  sha256_hashes = var.android_sha256_fingerprints

  deletion_policy = "DELETE"
}

resource "google_firebase_web_app" "console" {
  provider     = google-beta
  project      = google_firebase_project.staging.project
  display_name = "FieldProof console (staging)"

  deletion_policy = "DELETE"
}

resource "google_firebase_app_check_play_integrity_config" "mobile" {
  provider  = google-beta
  project   = google_firebase_project.staging.project
  app_id    = google_firebase_android_app.mobile.app_id
  token_ttl = "3600s"

  depends_on = [google_project_service.services]
}

resource "google_recaptcha_enterprise_key" "console" {
  provider     = google-beta
  project      = google_firebase_project.staging.project
  display_name = "FieldProof console App Check (staging)"
  labels       = local.labels

  web_settings {
    integration_type  = "SCORE"
    allow_all_domains = false
    allowed_domains = concat(
      ["${var.project_id}.web.app", "${var.project_id}.firebaseapp.com"],
      var.console_domains,
    )
  }

  depends_on = [google_project_service.services]
}

resource "google_firebase_app_check_recaptcha_enterprise_config" "console" {
  provider  = google-beta
  project   = google_firebase_project.staging.project
  app_id    = google_firebase_web_app.console.app_id
  site_key  = google_recaptcha_enterprise_key.console.name
  token_ttl = "3600s"
}

resource "google_firebase_app_check_service_config" "services" {
  provider = google-beta
  for_each = toset(["firestore.googleapis.com", "firebasestorage.googleapis.com"])

  project          = google_firebase_project.staging.project
  service_id       = each.value
  enforcement_mode = var.app_check_enforcement

  depends_on = [google_firestore_database.default, google_firebase_storage_bucket.photos]
}
