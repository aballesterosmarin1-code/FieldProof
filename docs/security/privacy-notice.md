# Privacy and data retention

What FieldProof stores about people, why, who sees it and how long it is
kept. The organization using FieldProof (the "org") decides why inspections
are done and is the data controller; FieldProof processes the data on its
behalf. Staging and the emulators hold synthetic data only.

## What is stored

| Data | About | Why | Who can read it |
|---|---|---|---|
| Account: e-mail, password hash (Firebase Auth), `org_id`, `role`, `client_id` claims | staff and client viewers | sign-in and access control | the person; org admins through `setUserRole` results; operators |
| Inspection events: answers, notes, signature strokes, author UID, device ID, device and server times | technicians | the inspection record and offline sync | the inspection's assignees, supervisors and admins of the org |
| Photos of equipment (re-encoded, no EXIF/GPS/camera data) | none intended — the [photo policy](../photos/policy.md) forbids people | evidence of the asset's condition | the inspection's readers; client viewers only through an approved report |
| Report drafts and approved reports (PDF + SHA-256) | the technician and reviewer by UID | the inspection outcome for the client | supervisors and admins; the client's viewers for approved reports |
| AI usage counters per org and day | none | the daily AI budget | nobody through the apps (functions only) |
| Logs (IDs, codes, error classes; no note text, answers or photos) | UIDs | operating and securing the service | operators |

Device IDs are random install IDs created by the app, not hardware
identifiers. Sites store a name, an area label and a client ID — never
coordinates.

## AI processing

Report drafts are written from the submitted inspection's facts. Before a
model sees them, e-mail addresses in notes and text answers are replaced
with `[email]` and runs of 7 or more digits with `[phone]`. Author UIDs,
device IDs and account e-mails are not part of the facts; a name a
technician types into a note is. The default model (`mock-report@1`) runs
inside the functions; no data leaves the project. A hosted model is added only with an
agreement that it does not keep or train on the data, and this notice is
updated before it is turned on. A person reviews every draft; nothing a
model writes reaches a client without approval.

## Retention

| Data | Kept | Status |
|---|---|---|
| Unsent events and photos on the device | until sent, retaken or dismissed | enforced by the app queues |
| Original photo uploads | minutes (deleted after checking) | enforced by `onPhotoUploaded` |
| Unprocessed uploads | 7 days | planned sweeper |
| Inspections, events, accepted photos, reports | 24 months after approval by default; an org may set another period | **not enforced yet**: no retention job exists, so nothing is deleted automatically |
| Report drafts (invalid, rejected, superseded) | 90 days after the decision | not enforced yet |
| Accounts | until an org admin asks for removal | manual (operator) |
| Point-in-time recovery / daily backups / photo soft delete | 7 days / 14 days / 7 days | enforced by Firestore and Cloud Storage settings |

A deletion reaches backups only when they expire, so data is fully gone at
most 14 days after it is deleted from the live database.

## People's rights

Requests (access, correction, deletion) go to the org, which asks the
operator. Events are append-only, so a correction is a new event or a
resolution, not an edit; deleting a person's data means deleting the
inspections they worked on or replacing their UID and notes, decided per
request with the org. Answers to requests and their dates are kept in the
incident/request record.

## Changes

This notice changes in the same commit as any new collection, field about
people, model provider or retention period, together with the
[threat model](threat-model.md) and the [role matrix](role-matrix.md).
