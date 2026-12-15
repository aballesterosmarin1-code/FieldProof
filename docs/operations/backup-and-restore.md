# Backup and restore

How FieldProof's Firestore data is backed up, how it is restored, and how a
restore is proved complete before anyone switches to it.

## What protects the data

| Layer | Covers | Kept | Where configured |
|---|---|---|---|
| Point-in-time recovery | every document version, minute granularity | 7 days | `infra/staging/main.tf` (`point_in_time_recovery_enablement`) |
| Daily backups | the whole `(default)` database once a day | `backup_retention_days` (14, max 98) | `google_firestore_backup_schedule.daily` |
| Delete protection | the database itself | — | `delete_protection_state` |
| Photo bucket soft delete | deleted photo objects | 7 days | `google_storage_bucket.photos` |

Firestore backups do not include Cloud Storage. Deleted photo objects are
restored from soft delete within 7 days.

The append-only design limits what a restore has to fix: events, reports
and conflicts are never changed by clients, inspections are re-folded from
their event log, and approved reports carry the SHA-256 of their PDF, so a
restored report can be checked against its file.

## Rehearsal on the emulators (runs in CI)

```bash
npm run rehearse:restore            # add -- --keep to keep the export
```

`scripts/restore-rehearsal.mjs`:

1. starts an empty Firestore emulator, loads the synthetic seed (2 orgs,
   6 sites, 300 assets) and a sample submitted inspection whose events and
   photo record use every value type the app stores (string, bool, integer,
   double, null, timestamp with microseconds, array, map, bytes, non-ASCII
   text), records a digest of the whole database and exports it on exit;
2. starts a fresh emulator from that export and checks that the database
   has the same number of documents and the same digest, then changes one
   field to confirm the digest notices it, and puts it back.

`scripts/firestore-digest.mjs` walks every collection and subcollection
(including documents under a path with no parent document), sorts
documents by path and fields by name, and hashes path + field values with
their Firestore types. Create and update times are left out, because an
import rewrites them. It only reads emulators on a loopback address.

Last run (2026-12-15): 314 documents, digest
`fc86b213a1b4d4937698356dae766edd00eaa310e6bbf5cbf75943cc6cc57b1c` before
export and after import. A seeded database without the sample (308
documents) is reported as different.

## Restoring staging

**Never restore over the live database.** Restore into a new database,
compare, then decide.

1. Pick the source:
   - a daily backup:
     `gcloud firestore backups list --project <project> --location europe-west1`
   - or a moment within the last 7 days (point-in-time recovery).
2. Restore it into a new database named after the date:

   ```bash
   # From a backup
   gcloud firestore databases restore --project <project> \
     --source-backup=projects/<project>/locations/europe-west1/backups/<backup-id> \
     --destination-database=restore-20261215

   # From a point in time: export that moment, then import it into a new database
   gcloud firestore export gs://<project>-restore/pitr-20261215 --project <project> \
     --snapshot-time=2026-12-15T08:00:00Z
   ```

   The export bucket `<project>-restore` is created by hand for the
   rehearsal and deleted afterwards; it is not in Terraform because it holds
   a full copy of the data.
3. Compare the restored database with what it should contain:
   - document counts per collection for every org (`gcloud firestore`
     or the console's usage tab);
   - for each approved report, the PDF's SHA-256 against `pdfSha256`;
   - for a sample of inspections, `revision` equals the number of events
     in their log (the fold counts every event).
4. Act only if the comparison is clean. The apps and functions use the
   `(default)` database, which cannot be swapped for another, so the
   missing or damaged documents are copied back from the restored database
   with an Admin SDK script reviewed by a second person. Record what was restored, from which source, and the
   comparison results in the incident record ([playbook](incident-playbook.md)).
5. Delete the restore database and the export once the incident is closed.

**Status:** the emulator rehearsal runs in CI on every push. The staging
procedure has not been run, because staging has not been applied to a real
Google Cloud account yet ([staging runbook](staging.md)); the first staging
rehearsal is recorded here when it happens.

## Targets

| | Target | Basis |
|---|---|---|
| Recovery point | ≤ 1 minute within 7 days; ≤ 24 h up to 14 days back | point-in-time recovery; daily backups |
| Recovery time | ≤ 4 h to a compared, restored database | restore + comparison steps above |

Devices keep unsent events in their local queue, so writes made while the
server data is being restored are sent again afterwards; event IDs are
ULIDs and rewrites are idempotent ([sync protocol](../sync/protocol.md)).
