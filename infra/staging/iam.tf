# Service accounts: one the functions run as (least privilege instead of the
# default compute account, which has Editor) and one CI deploys with through
# Workload Identity Federation, so no key file exists anywhere.

resource "google_service_account" "functions" {
  project      = google_project.staging.project_id
  account_id   = "fieldproof-functions"
  display_name = "FieldProof Cloud Functions runtime"

  depends_on = [google_project_service.services]
}

locals {
  functions_roles = toset([
    "roles/datastore.user",     # Firestore reads/writes (fold, callables)
    "roles/firebaseauth.admin", # setUserRole sets custom claims; claims lookups
    "roles/logging.logWriter",
    "roles/eventarc.eventReceiver", # Firestore and Storage triggers
    "roles/run.invoker",            # Eventarc delivers trigger events to the function services
  ])

  deployer_roles = toset([
    "roles/cloudfunctions.developer",
    "roles/firebase.viewer",
    "roles/firebaserules.admin",  # Firestore and Storage rules releases
    "roles/datastore.indexAdmin", # firestore.indexes.json
    "roles/serviceusage.serviceUsageConsumer",
    "roles/artifactregistry.reader",
    "roles/firebasehosting.admin", # hosting:console releases
  ])
}

resource "google_project_iam_member" "functions" {
  for_each = local.functions_roles

  project = google_project.staging.project_id
  role    = each.value
  member  = google_service_account.functions.member
}

# Photos only: the runtime account may read uploads and write cleaned photos
# in this bucket and nowhere else in Cloud Storage.
resource "google_storage_bucket_iam_member" "functions_photos" {
  bucket = google_storage_bucket.photos.name
  role   = "roles/storage.objectAdmin"
  member = google_service_account.functions.member
}

# Storage triggers are delivered through Pub/Sub by the Cloud Storage service
# agent; the Firebase CLI would otherwise try to grant this during a deploy.
data "google_storage_project_service_account" "gcs" {
  project = google_project.staging.project_id

  depends_on = [google_project_service.services]
}

resource "google_project_iam_member" "gcs_pubsub" {
  project = google_project.staging.project_id
  role    = "roles/pubsub.publisher"
  member  = data.google_storage_project_service_account.gcs.member
}

resource "google_service_account" "deployer" {
  project      = google_project.staging.project_id
  account_id   = "fieldproof-deployer"
  display_name = "FieldProof CI deployer (rules, indexes, functions)"

  depends_on = [google_project_service.services]
}

resource "google_project_iam_member" "deployer" {
  for_each = local.deployer_roles

  project = google_project.staging.project_id
  role    = each.value
  member  = google_service_account.deployer.member
}

# Deploying a function that runs as the runtime account needs actAs on it.
resource "google_service_account_iam_member" "deployer_acts_as_functions" {
  service_account_id = google_service_account.functions.name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.deployer.member
}

resource "google_iam_workload_identity_pool" "github" {
  project                   = google_project.staging.project_id
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"

  depends_on = [google_project_service.services]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = google_project.staging.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-actions"
  display_name                       = "GitHub Actions OIDC"

  attribute_mapping = {
    "google.subject"        = "assertion.sub"
    "attribute.repository"  = "assertion.repository"
    "attribute.ref"         = "assertion.ref"
    "attribute.environment" = "assertion.environment"
  }

  # Only this repository's deploy workflow, on the deploy branch, in the
  # `staging` GitHub environment, gets a token at all.
  attribute_condition = join(" && ", [
    "assertion.repository == '${var.github_repository}'",
    "assertion.ref == '${var.deploy_ref}'",
    "assertion.environment == 'staging'",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deployer_wif" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repository}"
}

# Uploads Android builds to the Play internal testing track
# (.github/workflows/android-internal.yml). It has no Google Cloud roles; an
# operator invites its e-mail in Play Console (Users and permissions) with
# "Release to testing tracks" for the FieldProof app only.
resource "google_service_account" "play_publisher" {
  project      = google_project.staging.project_id
  account_id   = "fieldproof-play-publisher"
  display_name = "FieldProof CI Play internal track uploads"

  depends_on = [google_project_service.services]
}

resource "google_service_account_iam_member" "play_publisher_wif" {
  service_account_id = google_service_account.play_publisher.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repository}"
}
