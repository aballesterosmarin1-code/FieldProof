# Plans the staging configuration against mocked providers: no credentials,
# no network, nothing created. Run with `terraform test` in infra/staging.

mock_provider "google" {
  mock_resource "google_project" {
    defaults = {
      number = "123456789012"
    }
  }
  mock_data "google_storage_project_service_account" {
    defaults = {
      member = "serviceAccount:service-123456789012@gs-project-accounts.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      member = "serviceAccount:mock-account@fieldproof-staging.iam.gserviceaccount.com"
      name   = "projects/fieldproof-staging/serviceAccounts/mock-account@fieldproof-staging.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_iam_workload_identity_pool" {
    defaults = {
      name = "projects/123456789012/locations/global/workloadIdentityPools/github"
    }
  }
}

mock_provider "google-beta" {
  mock_data "google_firebase_web_app_config" {
    defaults = {
      api_key = "AIzaSyMockWebKey"
    }
  }
  mock_data "google_firebase_android_app_config" {
    defaults = {
      # base64 of a google-services.json reduced to what the outputs read
      config_file_contents = "eyJjbGllbnQiOlt7ImFwaV9rZXkiOlt7ImN1cnJlbnRfa2V5IjoiQUl6YVN5TW9ja0FuZHJvaWRLZXkifV19XX0="
    }
  }
}

variables {
  billing_account     = "012345-6789AB-CDEF01"
  budget_alert_emails = ["ops@example.org"]
  github_repository   = "example/FieldProof"
}

# apply (against the mocks) so computed values such as the project number
# are known to the assertions.
run "defaults" {
  command = apply

  assert {
    condition     = google_project.staging.deletion_policy == "PREVENT"
    error_message = "The staging project must be protected against destroy."
  }

  assert {
    condition     = google_firestore_database.default.delete_protection_state == "DELETE_PROTECTION_ENABLED" && google_firestore_database.default.point_in_time_recovery_enablement == "POINT_IN_TIME_RECOVERY_ENABLED"
    error_message = "Firestore needs delete protection and point-in-time recovery."
  }

  assert {
    condition     = google_firestore_database.default.location_id == "europe-west1" && google_storage_bucket.photos.location == "EUROPE-WEST1"
    error_message = "Data must live in the functions' region."
  }

  assert {
    condition     = google_firestore_backup_schedule.daily.retention == "1209600s"
    error_message = "Daily backups are kept 14 days by default."
  }

  assert {
    condition     = google_storage_bucket.photos.name == "fieldproof-staging-photos" && google_storage_bucket.photos.public_access_prevention == "enforced" && google_storage_bucket.photos.uniform_bucket_level_access
    error_message = "The photo bucket must be private and match functions/.env.staging."
  }

  assert {
    condition     = google_service_account.functions.account_id == "fieldproof-functions"
    error_message = "The runtime account must match FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT in functions/.env.staging."
  }

  assert {
    condition     = alltrue([for c in google_firebase_app_check_service_config.services : c.enforcement_mode == "UNENFORCED"]) && length(google_firebase_app_check_service_config.services) == 2
    error_message = "App Check starts in monitoring mode for Firestore and Storage."
  }

  assert {
    condition     = google_identity_platform_config.auth.client[0].permissions[0].disabled_user_signup
    error_message = "Self sign-up must stay off: accounts are created by an operator."
  }

  assert {
    condition     = google_billing_budget.staging.amount[0].specified_amount[0].units == "25" && google_billing_budget.staging.amount[0].specified_amount[0].currency_code == "EUR"
    error_message = "Default budget is 25 EUR a month."
  }

  assert {
    condition     = length(google_billing_budget.staging.threshold_rules) == 4 && contains([for r in google_billing_budget.staging.threshold_rules : r.spend_basis], "FORECASTED_SPEND")
    error_message = "Budget alerts at 50/90/100 % plus a forecast alert."
  }

  assert {
    condition     = length(google_billing_budget.staging.budget_filter[0].projects) == 1 && contains(google_billing_budget.staging.budget_filter[0].projects, "projects/123456789012")
    error_message = "The budget must watch only the staging project."
  }

  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "assertion.repository == 'example/FieldProof'") && strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "assertion.ref == 'refs/heads/main'") && strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "assertion.environment == 'staging'")
    error_message = "Only the repository's main branch in the staging environment may deploy."
  }

  assert {
    condition     = !contains(keys(google_project_iam_member.deployer), "roles/owner") && !contains(keys(google_project_iam_member.deployer), "roles/editor") && !contains(keys(google_project_iam_member.functions), "roles/editor")
    error_message = "Neither account gets basic roles."
  }

  assert {
    condition     = google_storage_bucket_iam_member.functions_photos.role == "roles/storage.objectAdmin" && !anytrue([for r in keys(google_project_iam_member.functions) : startswith(r, "roles/storage.")])
    error_message = "The runtime account reaches Cloud Storage through the photo bucket only."
  }
}

run "console_hosting_and_monitoring" {
  command = apply

  assert {
    condition     = google_firebase_hosting_site.console.site_id == "fieldproof-staging" && output.console_url == "https://fieldproof-staging.web.app"
    error_message = "The console is published to the project's default site (.firebaserc target console)."
  }

  assert {
    condition     = contains(keys(google_project_iam_member.deployer), "roles/firebasehosting.admin") && contains(local.services, "firebasehosting.googleapis.com")
    error_message = "The deployer may release Hosting."
  }

  assert {
    condition     = google_monitoring_uptime_check_config.console.monitored_resource[0].labels.host == "fieldproof-staging.web.app" && google_monitoring_uptime_check_config.console.http_check[0].use_ssl && google_monitoring_uptime_check_config.console.content_matchers[0].content == "<title>FieldProof Console</title>"
    error_message = "The console uptime check fetches the console over HTTPS and looks for its title."
  }

  assert {
    condition     = google_monitoring_uptime_check_config.health.monitored_resource[0].labels.host == "europe-west1-fieldproof-staging.cloudfunctions.net" && google_monitoring_uptime_check_config.health.http_check[0].request_method == "POST" && base64decode(google_monitoring_uptime_check_config.health.http_check[0].body) == "{\"data\":{}}"
    error_message = "The health check calls the health callable like the deploy workflow does."
  }

  assert {
    condition     = length(google_monitoring_alert_policy.uptime.conditions) == 2 && length(google_monitoring_alert_policy.uptime.notification_channels) == 1 && length(google_monitoring_alert_policy.function_errors.notification_channels) == 1
    error_message = "Both uptime checks alert, and every alert reaches the ops e-mail channel."
  }

  assert {
    condition     = google_monitoring_alert_policy.function_errors.conditions[0].condition_threshold[0].threshold_value == 5 && strcontains(google_logging_metric.function_errors.filter, "severity>=ERROR")
    error_message = "Function errors alert above 5 in 5 minutes by default."
  }

  assert {
    condition     = google_service_account.play_publisher.account_id == "fieldproof-play-publisher" && google_service_account_iam_member.play_publisher_wif.role == "roles/iam.workloadIdentityUser" && contains(local.services, "androidpublisher.googleapis.com")
    error_message = "CI uploads to Play as its own keyless account (Play Console grants its access)."
  }

  assert {
    condition     = output.console_build_defines.FIELDPROOF_FIREBASE == "project" && output.console_build_defines.FIREBASE_PROJECT_ID == "fieldproof-staging" && output.console_build_defines.FIREBASE_MESSAGING_SENDER_ID == "123456789012" && output.console_build_defines.FIREBASE_STORAGE_BUCKET == "fieldproof-staging-photos"
    error_message = "The console build defines point at the staging project and its photo bucket."
  }

  assert {
    condition     = output.console_build_defines.FIREBASE_API_KEY == "AIzaSyMockWebKey" && output.android_build_defines.FIREBASE_API_KEY == "AIzaSyMockAndroidKey" && output.android_build_defines.FIREBASE_PROJECT_ID == "fieldproof-staging" && !contains(keys(output.android_build_defines), "FIREBASE_AUTH_DOMAIN")
    error_message = "Each platform's defines carry its own app's API key."
  }

  assert {
    condition     = output.github_variables.STAGING_CONSOLE_API_KEY == output.console_build_defines.FIREBASE_API_KEY && output.github_variables.STAGING_ANDROID_API_KEY == output.android_build_defines.FIREBASE_API_KEY && output.github_variables.STAGING_PROJECT_NUMBER == "123456789012" && output.github_variables.STAGING_PHOTO_BUCKET == "fieldproof-staging-photos" && output.github_variables.STAGING_ANDROID_PACKAGE == "dev.fieldproof.fieldproof_mobile"
    error_message = "The GitHub environment variables carry the same build settings as the defines outputs."
  }
}

run "enforced_app_check" {
  command = plan

  variables {
    app_check_enforcement       = "ENFORCED"
    console_domains             = ["console.example.org"]
    android_sha256_fingerprints = ["0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"]
  }

  assert {
    condition     = alltrue([for c in google_firebase_app_check_service_config.services : c.enforcement_mode == "ENFORCED"])
    error_message = "ENFORCED applies to both services."
  }

  assert {
    condition     = contains(google_recaptcha_enterprise_key.console.web_settings[0].allowed_domains, "console.example.org") && contains(google_identity_platform_config.auth.authorized_domains, "console.example.org")
    error_message = "Console domains reach reCAPTCHA and Auth."
  }
}

run "rejects_demo_project_id" {
  command = plan
  variables {
    project_id = "demo-fieldproof"
  }
  expect_failures = [var.project_id]
}

run "rejects_bad_billing_account" {
  command = plan
  variables {
    billing_account = "not-an-account"
  }
  expect_failures = [var.billing_account]
}

run "rejects_missing_alert_email" {
  command = plan
  variables {
    budget_alert_emails = []
  }
  expect_failures = [var.budget_alert_emails]
}

run "rejects_unbounded_budget" {
  command = plan
  variables {
    budget_amount = 0
  }
  expect_failures = [var.budget_amount]
}

run "rejects_unknown_enforcement_mode" {
  command = plan
  variables {
    app_check_enforcement = "OFF"
  }
  expect_failures = [var.app_check_enforcement]
}

run "rejects_other_region" {
  command = plan
  variables {
    region = "us-central1"
  }
  expect_failures = [var.region]
}

run "rejects_bad_fingerprint" {
  command = plan
  variables {
    android_sha256_fingerprints = ["01:23:45"]
  }
  expect_failures = [var.android_sha256_fingerprints]
}

run "rejects_unbounded_error_threshold" {
  command = plan
  variables {
    function_error_threshold = 0
  }
  expect_failures = [var.function_error_threshold]
}
