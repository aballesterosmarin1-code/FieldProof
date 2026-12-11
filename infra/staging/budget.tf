# Budget alerts. They notify; they do not cap spending. The hard limits are
# the functions' maxInstances (functions/src/index.ts) and the photo size and
# pixel limits (docs/photos/policy.md).

resource "google_monitoring_notification_channel" "budget" {
  for_each = toset(var.budget_alert_emails)

  project      = google_project.staging.project_id
  display_name = "FieldProof staging budget: ${each.value}"
  type         = "email"
  labels = {
    email_address = each.value
  }

  depends_on = [google_project_service.services]
}

resource "google_billing_budget" "staging" {
  billing_account = var.billing_account
  display_name    = "FieldProof staging (${var.project_id})"

  budget_filter {
    projects               = ["projects/${google_project.staging.number}"]
    credit_types_treatment = "INCLUDE_ALL_CREDITS"
    calendar_period        = "MONTH"
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.budget_amount)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
    spend_basis       = "CURRENT_SPEND"
  }
  threshold_rules {
    threshold_percent = 0.9
    spend_basis       = "CURRENT_SPEND"
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "CURRENT_SPEND"
  }
  # Warns before the month is over when the trend would cross the budget.
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [for c in google_monitoring_notification_channel.budget : c.id]
    disable_default_iam_recipients   = false
  }

  depends_on = [google_project_service.services]
}
