# Photo pipeline

How a photo goes from the technician's camera to a stored, metadata-free
JPEG. What may be photographed and how long photos are kept is in the
[photo policy](policy.md).

```mermaid
sequenceDiagram
    participant App as Mobile app
    participant Q as Photo queue (SQLite)
    participant S as Cloud Storage
    participant F as onPhotoUploaded
    participant D as Firestore

    App->>Q: copy JPEG to private folder, queue (photo ID = ULID)
    loop until stored or refused
        Q->>S: upload to orgs/{org}/inspections/{id}/uploads/{photoId}
        S-->>Q: stored / refused by rules / network error (retry later)
    end
    Q->>Q: remove entry, delete local file
    S->>F: object finalized
    F->>D: inspection still open, uploader still assigned?
    F->>F: real JPEG? size and pixel limits? re-encode upright, no metadata
    F->>S: photos/{photoId}/photo.jpg + thumb.jpg
    F->>D: create photos/{photoId} (accepted or rejected + reason)
    F->>S: delete the upload
```

## On the device

- The camera is opened through `image_picker` with a 2048 px long side and
  JPEG quality 85 (`photoCaptureMaxSide`, `photoCaptureQuality`).
- Before queuing, `checkPhotoFile` applies the Storage rules' limits: not
  empty, at most 8 MiB, JPEG magic bytes. A file that fails is deleted at
  once and the technician is asked to take it again.
- The file is copied into the app's support directory (`photos/`, not
  backed up or shown to the user) and queued in `photo_queue.sqlite` before
  the first attempt, so it survives the app being killed and days offline.
- Each attempt uploads the whole file to the same path; the Storage SDK
  resumes chunks within an attempt. Temporary errors are retried after 5 s,
  doubling up to 10 min (`photoRetryDelay`), and on start, on reconnect and
  with **Retry now** on the sync status screen. One attempt per photo runs
  at a time.
- A refusal by the rules keeps the photo as `refused` until it is retried or
  discarded. Because the rules accept a photo ID only once, a retry after a
  lost acknowledgement is refused too; the uploader then checks
  `photos/{photoId}` on the server and treats an existing record as done.
  Before the third attempt it waits instead of refusing, in case the
  function has not finished yet.
- **Retake** discards the question's photos that have not started uploading
  (entry and file). A photo already uploaded stays; the newest photo of a
  question is the one shown.
- Once uploaded, the queue entry and the local file are deleted.

## Storage rules

`firebase/storage.rules`, tested in `tests/rules/storage.test.ts`:

| Path | Who | What |
|---|---|---|
| `orgs/{org}/inspections/{id}/uploads/{photoId}` | technician of the org, listed in `assignees`, inspection `assigned` or `in_progress` | create once; JPEG content type, 1 B – 8 MiB, ULID photo ID, custom metadata exactly `questionId` (`^[A-Za-z0-9_-]{1,64}$`) and `uploadedBy` = caller |
| same | everyone | no read, overwrite or delete |
| `orgs/{org}/inspections/{id}/photos/{photoId}/photo.jpg`, `thumb.jpg` | assignees, supervisors and admins of the org | get only |
| anything else | everyone | denied |

Assignment and status are read from the inspection document with
`firestore.get`, the same source as the Firestore rules.

## The function

`onPhotoUploaded` (`functions/src/photos/`) runs for every finalized object
and ignores anything outside `uploads/`. Object names must match
`orgs/{org}/inspections/{id}/uploads/{ULID}` exactly, with the org ID in
the claims' format and a plain inspection ID, so names with `.`/`..`
segments, encoded slashes, spaces or suffixes are ignored before any path
is built from them. Assignment is checked in the org of the path.

1. **Idempotency.** Storage events arrive at least once. If
   `photos/{photoId}` exists, or the upload is already gone, it only removes
   the upload. The record is created last with `create()`, so of concurrent
   deliveries exactly one records the photo; the processed files are the
   same bytes for the same upload.
2. **Assignment.** The inspection must still exist, be open and list the
   uploader; otherwise the upload is rejected (`inspection_not_found`,
   `inspection_closed`, `not_assigned`). Malformed metadata is
   `bad_metadata`.
3. **Image checks** (`processPhoto`): the bytes, not the content type, must
   be a JPEG (`not_jpeg`); it must decode (`unreadable`, also for truncated
   files); at most 12,000 px per side and 50 MP, checked from the header
   before decoding (`too_many_pixels`); at least 64 px on the short side
   (`too_small`); at most 8 MiB (`too_large`), empty files `empty`.
4. **Metadata removal.** The image is decoded, turned upright from its EXIF
   orientation, scaled to at most 2048 px (photo) and 320 px (thumbnail) and
   encoded again as JPEG (quality 82). Nothing from the original file is
   copied: no EXIF (camera, owner, time), GPS, XMP, IPTC, ICC profile,
   comments, embedded thumbnails or data appended after the image; CMYK
   photos are stored as sRGB. `photos.test.ts` and `photoAbuse.test.ts`
   check that no APP1, APP13, APP14, APP15 or COM segment and none of the
   hidden text remains.
5. **Record.** `photos/{photoId}` holds `status`, `questionId`,
   `uploadedBy`, `uploadedAt` and either the paths, size, SHA-256 and
   dimensions (`accepted`) or the `reason` (`rejected`). It is readable by
   the inspection's readers and never written by clients.
6. The upload is deleted in both cases. Logs carry IDs and the outcome only.

The function runs with 1 GiB memory and a 120 s timeout. Accepted photos do
not count towards required photos in the fold yet; that comes with
submission.

## Photo status

- **Runner.** Under the photo button the technician sees the state of the
  question's newest photo: *waiting to upload* (on the device), *uploaded,
  being checked* (left the device, no record yet), *Photo accepted*, or
  *Photo refused:* with the reason in plain words
  (`PhotoRejectionReason.message`) and a retake hint when a retake can
  help. The status comes from the live `photos/` records, so it also shows
  photos uploaded in an earlier session.
- **Console.** Assignments → Inspections lists the latest inspections;
  **Photos** opens the gallery: photos grouped by question in template
  order (oldest first), accepted ones as thumbnails that open the full
  cleaned photo with its size and SHA-256, refused uploads with the reason,
  uploader and time. The console reads thumbnails and photos from Cloud
  Storage under the rules above.
