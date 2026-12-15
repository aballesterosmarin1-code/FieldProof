variable "project_id" {
  description = "ID of the staging Google Cloud / Firebase project (created by this configuration)."
  type        = string
  default     = "fieldproof-staging"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id)) && !can(regex("^demo-", var.project_id))
    error_message = "project_id must be a valid project ID (6–30 lower-case letters, digits, hyphens) and must not start with demo- (reserved for the emulators)."
  }
}

variable "project_name" {
  description = "Display name of the staging project."
  type        = string
  default     = "FieldProof staging"
}

variable "billing_account" {
  description = "Billing account ID (XXXXXX-XXXXXX-XXXXXX) charged for the project and watched by the budget."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "billing_account must look like 012345-6789AB-CDEF01."
  }
}

variable "folder_id" {
  description = "Optional folder (numeric ID) to create the project in. Leave empty to create it without a parent organization folder."
  type        = string
  default     = ""
}

variable "region" {
  description = "Region of Firestore, the photo bucket and the functions. Must match setGlobalOptions in functions/src/index.ts."
  type        = string
  default     = "europe-west1"

  validation {
    condition     = var.region == "europe-west1"
    error_message = "The functions are deployed to europe-west1 (functions/src/index.ts); keep the data in the same region."
  }
}

variable "budget_amount" {
  description = "Monthly budget for the staging project, in budget_currency. Alerts only: Google Cloud budgets never stop spending."
  type        = number
  default     = 25

  validation {
    condition     = var.budget_amount > 0 && var.budget_amount <= 500 && floor(var.budget_amount) == var.budget_amount
    error_message = "budget_amount must be a whole number between 1 and 500."
  }
}

variable "budget_currency" {
  description = "Currency of the billing account (budgets must use it)."
  type        = string
  default     = "EUR"

  validation {
    condition     = can(regex("^[A-Z]{3}$", var.budget_currency))
    error_message = "budget_currency must be an ISO 4217 code such as EUR or USD."
  }
}

variable "budget_alert_emails" {
  description = "Addresses that receive budget alerts (in addition to the billing account's admins)."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) >= 1 && alltrue([for e in var.budget_alert_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "budget_alert_emails needs at least one valid e-mail address."
  }
}

variable "app_check_enforcement" {
  description = "App Check mode for Firestore and Storage: UNENFORCED (monitor only) until the apps send tokens, then ENFORCED."
  type        = string
  default     = "UNENFORCED"

  validation {
    condition     = contains(["UNENFORCED", "ENFORCED"], var.app_check_enforcement)
    error_message = "app_check_enforcement must be UNENFORCED or ENFORCED."
  }
}

variable "android_package_name" {
  description = "Application ID of the Android app (apps/mobile/android/app/build.gradle.kts)."
  type        = string
  default     = "dev.fieldproof.fieldproof_mobile"
}

variable "android_sha256_fingerprints" {
  description = "SHA-256 fingerprints of the Android signing certificates (upload key and Play app signing key). Play Integrity only vouches for builds signed with these."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for f in var.android_sha256_fingerprints : can(regex("^[0-9a-f]{64}$", f))])
    error_message = "Fingerprints must be 64 lower-case hex characters without colons."
  }
}

variable "console_domains" {
  description = "Domains allowed to load the web console (reCAPTCHA Enterprise key for App Check, Auth authorized domains)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for d in var.console_domains : can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", d))])
    error_message = "console_domains are bare host names such as console.example.org (no scheme, port or path)."
  }
}

variable "github_repository" {
  description = "owner/repo allowed to deploy with Workload Identity Federation."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must be owner/repo."
  }
}

variable "deploy_ref" {
  description = "Git ref the deploy workflow must run on; tokens from other branches cannot impersonate the deployer."
  type        = string
  default     = "refs/heads/main"
}

variable "backup_retention_days" {
  description = "Days daily Firestore backups are kept."
  type        = number
  default     = 14

  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 98
    error_message = "Daily Firestore backups can be kept for 1 to 98 days."
  }
}

variable "function_error_threshold" {
  description = "Errors logged by the functions within 5 minutes before the error alert fires."
  type        = number
  default     = 5

  validation {
    condition     = var.function_error_threshold >= 1 && var.function_error_threshold <= 1000 && floor(var.function_error_threshold) == var.function_error_threshold
    error_message = "function_error_threshold must be a whole number between 1 and 1000."
  }
}
