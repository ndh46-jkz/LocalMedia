# Current decision — Practical Engine & UX (user-approved)

This decision supersedes conflicting clauses in the uploaded Master Decision/Master
Task and previous handoffs, including the absolute no-delete rule, metadata/association
allowlists and exhaustive metadata preservation. Earlier handoffs are historical evidence.

- Personal on-device compressor. Keep four presets and existing Vietnamese UI/gallery.
  Prefer simple native processing of primary video/audio. Ordinary unknown Apple metadata
  identifiers/associations do not veto Camera video. Omit analysis annotations; retain basic
  date/offset/GPS, favorite where possible, orientation and necessary color information.
- Preserve static preferredTransform and known constant timed orientation. Reject actual
  changing/conflicting/unreadable orientation until a correct display composition exists.
  Continue blocking encryption, unsupported audiovisual geometry/color/codec or complex
  content; never silently discard video/audio/captions as if they were metadata.
- No metadata field ratios, exhaustive snapshots, association graph or PCM fingerprints.
  Validate successful native encode, complete output pixel/PCM decode, frame submissions
  according to the actual encoder plan, endpoints/A/V offsets, geometry/orientation/color.
  Keep the proven VFR writer timing/common clock. NO_SAVINGS blocks save AND replacement.
- Photos: offer Save copy or Replace original. Replacement creates a new PHAsset, verifies
  the saved resource against the validated ready file and basic Photos properties, then
  re-reads/hashes both exact source and saved copy before any delete. IDs must be distinct;
  source/destination modification dates must still match. Delete exact source localIdentifier
  only after explicit app confirmation and the system's PhotoKit authorization/confirmation.
  Never overwrite source data or touch Recently Deleted. Failed/unverified/unknown save,
  failed verification, cancellation or no savings never authorize source deletion.
- Batch replacement uses up to 20 verified copies from results reviewed/saved in this session.
  It verifies again and deletes only eligible exact sources after one explicit batch confirmation.
  It is not unattended compression or automatic next-item processing. Consume each request
  once; recovery NEVER replays saving/deletion. Uncertain deletion reports uncertainty.
- Keep capture date via creationDate/location; favorite best effort. New copies may appear
  first in Recently Added. No PhotoKit/database hacks to preserve insertion order.
- iCloud implementation from the previous task stays: local read first; only documented
  PHPhotosErrorDomain/3164 offers selected-original download with consent/progress/cancel.
  Wi-Fi route guard is simple and best effort: PhotoKit has no per-request cellular switch.
  No thumbnail/library prefetch, media upload, backend, analytics, telemetry or external encoder.
- Native image zoom: fit initially, pinch/pan, double tap zoom/reset, same viewport across A/B.
- Files import remains HOLD. No MiniCC changes, new dependencies, FFmpeg or unrelated features.
- DEVICE_PENDING until the user confirms real iPhone 11/iOS 18.7/LiveContainer behavior,
  including Camera, screen recording save and authorized replacement. Synthetic CI is not device acceptance.

## Current amendment — Compression Tracking & Automatic Batch

The user's latest task replaces the fixed 5%/4 KB saving rule and session-only/manual
batch restrictions. Encoding constants remain unchanged. Defaults are 15/30/45/60%,
configurable 0–100 in steps of 5. Compare actual byte ratios before UI rounding. Manual
positive savings below threshold may be saved deliberately; automatic mode skips them.
No repeated encoding or quality reduction to reach a threshold.

Use a persistent local verified-output index and optional LocalMedia/schema/preset marker.
Never label a source merely because it was processed. No global metadata scan, private
fileSize KVC, cloud size probes, or cloud index sync. Unknown sizes sort last. Manual queue
retains its cap; automatic sessions snapshot unique source IDs and have no 20/50 cap.

Automatic sessions freeze configuration, process one item at a time, save/verify during
execution and delete nothing until an explicit end-of-session confirmation. Checkpoint
saving intent before PhotoKit and persist placeholder IDs when available. Reconcile known
IDs using saved-output hashes; unresolved commit windows need review and are never blindly
saved again. No exactly-once claim across filesystem/PhotoKit. Recovery never auto-deletes.
Source/output revalidation and public PhotoKit confirmation remain mandatory. Deletion can
sync through iCloud Photos; Recently Deleted means capacity need not be physically free yet.
