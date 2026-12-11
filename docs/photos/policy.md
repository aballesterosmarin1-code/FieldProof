# Photo policy

What technicians may photograph, what the server keeps, and for how long.
How photos travel and are cleaned is in [pipeline.md](pipeline.md).

FieldProof photos are evidence about equipment: a seal, a gauge, a label,
a hose. They are not a record of people or places beyond the asset.

## What to photograph

- **Only the asset and its immediate surroundings** needed to answer the
  question (for example the pressure gauge, the tamper seal, blocked
  access in front of the cabinet).
- **No people.** No faces, bodies, reflections of people, or groups in the
  background. Ask people to step out of the frame or take the photo from
  another angle.
- **No personal details.** No vehicle plates, ID badges, screens, notice
  boards, delivery notes or other documents with names, phone numbers or
  addresses. Asset labels and serial numbers are fine.
- **No unrelated areas** of the client's site (offices, desks, security
  systems).

The runner repeats the short form under every photo button: *Photograph
the equipment only: no people, faces, vehicle plates or documents with
personal details.* Supervisors who find a photo that breaks the policy in
the console gallery ask the technician to retake it; deleting an accepted
photo is an admin task that is not built yet (see Retention).

All photos in this repository, the emulator seed and the staging project
are staged photos of equipment with no people.

## What the server removes

Every accepted photo is a new JPEG made by the photo function from the
decoded pixels only (pipeline step 4). The stored copy and its thumbnail
carry **no** EXIF (camera, owner, capture time), GPS position, XMP, IPTC,
ICC profile, comments, maker notes or embedded thumbnails, and nothing
appended after the image data. Upload time and uploader come from Cloud
Storage and the Storage rules, not from the file.

`functions/test/photoAbuse.test.ts` checks this against files with text
hidden in each of these places, and against files that are not what they
claim (PNG, WebP, GIF, SVG, HEIC, PDF or executables sent as
`image/jpeg`, HTML behind JPEG magic bytes, oversized files and
decompression bombs).

## Retention

| What | Where | Kept | Enforced by |
|---|---|---|---|
| Captured photo, not uploaded yet | device, app support folder + `photo_queue.sqlite` | until uploaded, retaken or dismissed | mobile `PhotoQueue` (deletes the file after upload) |
| Photo refused by the Storage rules | device | until **Retry now** or **Dismiss** on the sync status screen | mobile `PhotoQueue` |
| Upload (original file with its metadata) | Storage `…/uploads/{photoId}` | minutes: deleted by the photo function after the check, accepted or not | `onPhotoUploaded` |
| Upload the function never processed (crash, outage) | same | **7 days**, then deleted | planned: scheduled sweeper with the retention job (roadmap week 12) — Cloud Storage lifecycle rules match name prefixes only and uploads sit under `orgs/{org}/inspections/{id}/`, so a bucket rule cannot select them. Staging keeps deleted objects restorable for 7 days (soft delete, `infra/staging`) |
| Rejected photo record (reason code, no image) | Firestore `photos/{photoId}` | as long as the inspection | — |
| Accepted photo + thumbnail (cleaned) | Storage `…/photos/{photoId}/` + Firestore record | while the inspection is open, then **24 months after approval** by default; an org may ask for a different period | planned: retention job with the privacy notice (roadmap week 12) |

Nothing deletes accepted photos automatically yet. Until the retention job
exists, the periods above are the policy for demo and staging data, and
the emulators are reset instead (`docs/setup.md`).

Client viewers never see raw photos: they see only what an approved report
contains (roadmap weeks 9–10).

## Who sees photos

Same readers as the inspection (role matrix, Storage table): the assigned
technicians, supervisors and admins of the org. Other orgs, client viewers
and unassigned technicians get no access to records or files. Nobody can
read the uploads folder; no client can write anything except its own
uploads.
