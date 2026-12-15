output "project_id" {
  description = "Staging project ID (the `staging` alias in .firebaserc must match)."
  value       = google_project.staging.project_id
}

output "photo_bucket" {
  description = "Value for FIELDPROOF_PHOTO_BUCKET in functions/.env.staging."
  value       = google_storage_bucket.photos.name
}

output "functions_service_account" {
  description = "Value for FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT in functions/.env.staging."
  value       = google_service_account.functions.email
}

output "github_variables" {
  description = "Variables of the `staging` GitHub environment read by .github/workflows/staging-deploy.yml."
  value = {
    STAGING_PROJECT_ID   = google_project.staging.project_id
    STAGING_WIF_PROVIDER = google_iam_workload_identity_pool_provider.github.name
    STAGING_DEPLOYER_SA  = google_service_account.deployer.email
    # Console build (staging-deploy.yml) and Android release workflow
    # (android-internal.yml); docs/release/publishing.md.
    STAGING_PROJECT_NUMBER    = google_project.staging.number
    STAGING_PHOTO_BUCKET      = google_storage_bucket.photos.name
    STAGING_CONSOLE_APP_ID    = google_firebase_web_app.console.app_id
    STAGING_CONSOLE_API_KEY   = data.google_firebase_web_app_config.console.api_key
    STAGING_ANDROID_APP_ID    = google_firebase_android_app.mobile.app_id
    STAGING_ANDROID_API_KEY   = local.android_config.client[0].api_key[0].current_key
    STAGING_ANDROID_PACKAGE   = var.android_package_name
    STAGING_PLAY_PUBLISHER_SA = google_service_account.play_publisher.email
  }
}

output "android_app_id" {
  description = "Firebase app ID of the Android app (for the app's staging options)."
  value       = google_firebase_android_app.mobile.app_id
}

output "console_app_id" {
  description = "Firebase app ID of the web console."
  value       = google_firebase_web_app.console.app_id
}

output "console_recaptcha_site_key" {
  description = "reCAPTCHA Enterprise site key the console passes to App Check."
  value       = google_recaptcha_enterprise_key.console.name
}

output "console_url" {
  description = "Where `firebase deploy --only hosting:console` publishes the web console."
  value       = "https://${google_firebase_hosting_site.console.site_id}.web.app"
}

data "google_firebase_web_app_config" "console" {
  provider   = google-beta
  project    = google_firebase_project.staging.project
  web_app_id = google_firebase_web_app.console.app_id
}

output "console_build_defines" {
  description = "Values for the console's --dart-define-from-file (docs/release/publishing.md). Web config is public by design; App Check and the rules protect the data."
  value = {
    FIELDPROOF_FIREBASE          = "project"
    FIREBASE_API_KEY             = data.google_firebase_web_app_config.console.api_key
    FIREBASE_PROJECT_ID          = google_project.staging.project_id
    FIREBASE_APP_ID              = google_firebase_web_app.console.app_id
    FIREBASE_MESSAGING_SENDER_ID = google_project.staging.number
    FIREBASE_STORAGE_BUCKET      = google_storage_bucket.photos.name
    FIREBASE_AUTH_DOMAIN         = "${google_project.staging.project_id}.firebaseapp.com"
  }
}

data "google_firebase_android_app_config" "mobile" {
  provider = google-beta
  project  = google_firebase_project.staging.project
  app_id   = google_firebase_android_app.mobile.app_id
}

locals {
  android_config = jsondecode(base64decode(data.google_firebase_android_app_config.mobile.config_file_contents))
}

output "android_build_defines" {
  description = "Values for the Android build's --dart-define-from-file (docs/release/publishing.md)."
  value = {
    FIELDPROOF_FIREBASE          = "project"
    FIREBASE_API_KEY             = local.android_config.client[0].api_key[0].current_key
    FIREBASE_PROJECT_ID          = google_project.staging.project_id
    FIREBASE_APP_ID              = google_firebase_android_app.mobile.app_id
    FIREBASE_MESSAGING_SENDER_ID = google_project.staging.number
    FIREBASE_STORAGE_BUCKET      = google_storage_bucket.photos.name
  }
}
