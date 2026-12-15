# Hosting for the web console and the checks that watch staging once it is
# public: an uptime check on the console, one on the `health` callable, and
# an alert on errors logged by the functions. Alerts go to the same e-mail
# channels as the budget (budget.tf).

# The project's default Hosting site (<project>.web.app); `firebase deploy
# --only hosting:console` publishes apps/console/build/web to it.
resource "google_firebase_hosting_site" "console" {
  provider = google-beta
  project  = google_firebase_project.staging.project
  site_id  = google_project.staging.project_id
  app_id   = google_firebase_web_app.console.app_id
}

locals {
  console_host   = "${google_project.staging.project_id}.web.app"
  functions_host = "${var.region}-${google_project.staging.project_id}.cloudfunctions.net"
  alert_channels = [for c in google_monitoring_notification_channel.budget : c.id]
}

resource "google_monitoring_uptime_check_config" "console" {
  project      = google_project.staging.project_id
  display_name = "FieldProof console (staging)"
  timeout      = "10s"
  period       = "300s"

  http_check {
    path         = "/"
    port         = 443
    use_ssl      = true
    validate_ssl = true
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = google_project.staging.project_id
      host       = local.console_host
    }
  }

  # index.html carries the app title; a Hosting 404 page would not.
  content_matchers {
    content = "<title>FieldProof Console</title>"
    matcher = "CONTAINS_STRING"
  }

  depends_on = [google_project_service.services]
}

# The same request the deploy workflow's health step sends: a callable POST
# that answers {"result":{"status":"ok","emulator":false}}.
resource "google_monitoring_uptime_check_config" "health" {
  project      = google_project.staging.project_id
  display_name = "FieldProof health callable (staging)"
  timeout      = "10s"
  period       = "300s"

  http_check {
    path                = "/health"
    port                = 443
    use_ssl             = true
    validate_ssl        = true
    request_method      = "POST"
    content_type        = "USER_PROVIDED"
    custom_content_type = "application/json"
    body                = base64encode("{\"data\":{}}")
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = google_project.staging.project_id
      host       = local.functions_host
    }
  }

  content_matchers {
    content = "\"status\":\"ok\""
    matcher = "CONTAINS_STRING"
  }

  depends_on = [google_project_service.services]
}

resource "google_monitoring_alert_policy" "uptime" {
  project      = google_project.staging.project_id
  display_name = "FieldProof staging unreachable"
  combiner     = "OR"

  dynamic "conditions" {
    for_each = {
      console = google_monitoring_uptime_check_config.console.uptime_check_id
      health  = google_monitoring_uptime_check_config.health.uptime_check_id
    }

    content {
      display_name = "Uptime check failing: ${conditions.key}"

      condition_threshold {
        filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${conditions.value}\" AND resource.type=\"uptime_url\""
        comparison      = "COMPARISON_GT"
        threshold_value = 1
        duration        = "600s"

        aggregations {
          alignment_period     = "1200s"
          per_series_aligner   = "ALIGN_NEXT_OLDER"
          cross_series_reducer = "REDUCE_COUNT_FALSE"
          group_by_fields      = ["resource.label.host"]
        }

        trigger {
          count = 1
        }
      }
    }
  }

  notification_channels = local.alert_channels

  documentation {
    mime_type = "text/markdown"
    content   = "More than one checker region failed for 10 minutes. Runbook: docs/release/publishing.md#monitoring"
  }
}

# Every function runs on Cloud Run (2nd gen); nothing else runs there.
resource "google_logging_metric" "function_errors" {
  project = google_project.staging.project_id
  name    = "fieldproof_function_errors"
  filter  = "resource.type=\"cloud_run_revision\" AND severity>=ERROR"

  metric_descriptor {
    metric_kind  = "DELTA"
    value_type   = "INT64"
    unit         = "1"
    display_name = "FieldProof function errors"
  }

  depends_on = [google_project_service.services]
}

resource "google_monitoring_alert_policy" "function_errors" {
  project      = google_project.staging.project_id
  display_name = "FieldProof staging function errors"
  combiner     = "OR"

  conditions {
    display_name = "More than ${var.function_error_threshold} errors in 5 minutes"

    condition_threshold {
      filter          = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.function_errors.name}\" AND resource.type=\"cloud_run_revision\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.function_error_threshold
      duration        = "0s"

      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_SUM"
        cross_series_reducer = "REDUCE_SUM"
      }

      trigger {
        count = 1
      }
    }
  }

  notification_channels = local.alert_channels

  alert_strategy {
    auto_close = "1800s"
  }

  documentation {
    mime_type = "text/markdown"
    content   = "Functions logged errors (error codes and classes only, never inspection content). Runbook: docs/release/publishing.md#monitoring"
  }
}
