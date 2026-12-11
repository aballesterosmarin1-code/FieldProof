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
