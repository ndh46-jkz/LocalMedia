# Tracking, gallery and automatic batch — DEVICE_PENDING

Version 0.3.0 (6). Baseline a40b5e140c6502e7e91974cd1335ce108a7cf0cb, branch feature/tracking-auto-batch.
Existing encoding quality/bitrate/resolution/FPS and validators remain unchanged; only
optional marker metadata is added. Manual and batch call CompressionJob and the same
ImageEngine/VideoEngine/PhotosAdapter. Files input remains HOLD. No MiniCC changes.

Implemented: verified-output preset/size index, optional IPTC keyword / QuickTime description
marker, on-access marker recovery, external-edit invalidation, status filters and stable
known-size ordering, select-all and selected-local-size measurement without cloud access.
Size measurement is explicit and sequential; no automatic whole-library metadata scan.
Manual gains below the captured preset threshold may be saved; replacement requires the
threshold. Defaults 15/30/45/60 and separate image/video preset preferences persist.

Automatic sessions snapshot unique IDs, freeze preset/threshold/action/cloud settings,
process sequentially and clean each job. Copy, replace-at-end and selective review modes
save verified qualifying outputs as they run. UI warns once at >=50. Pause waits for safe
item completion; background may cancel uncommitted work, while Photos commit is allowed
to resolve. End keeps completed results. No unbounded retries or fan-out Tasks.

Session journal is private atomic JSON outside recoverable job folders. Saving intent
includes expected hashes/bytes before commit; a separate current placeholder-ID record is
written from the PhotoKit change block when available. Recovery resets pre-save work,
reconciles uncertain saves by exact ID/hash, and never blindly saves another copy. Missing
or unresolvable IDs remain needsReview. This is not exactly-once across two stores.

Deletion reuses native verified-source deletion, releases each revalidation job before
checking the next, checkpoints eligible IDs as pending before the native call, and records
completion/denial/uncertainty. Uncertain deletion requires rechecking before another
explicit attempt. Never auto-delete on launch. UI separates potential savings, verified
replacement difference and extra copies; none claims immediately freed physical storage.

Limitations: one retained session journal (new sessions replace the current summary),
known size cache only (unknown sizes remain last), markers best effort, Photos/LiveContainer
permissions and actual iCloud transfer/deletion dialogs require physical-device checks.
No real 1,000-item media fixture is uploaded or generated; large-session policy/checkpoint
checks use lightweight IDs. Full native Camera/screen/JPEG/HEIC regressions remain in CI.
See final PR for exact tested SHA, automated counts and remaining failures, if any.

Device checklist: 1) filter unrecognized, sort largest, measure selected local sizes and
verify selection remains stable; 2) batch >=50, Nén mạnh/60%, pause/resume/end; 3) confirm
saved output tags/presets survive relaunch and source stays untagged; 4) kill around Photos
save and verify no blind duplicate; 5) review outputs, delete only corresponding verified
sources, deny/retry deliberately, and inspect iCloud deletion warning; 6) exercise Camera,
screen recording, JPEG/HEIC, preview and low-savings manual export. DEVICE_PENDING.

Marker removal fallback verifies decoded image pixels/profile/orientation or unchanged
compressed audiovisual payload plus full playback validation. Only actual verified saved
bytes/hashes feed deletion receipts. A durable verified-hash commit record supports
recovery after Photos normalizes metadata; unresolved pre-verification rewrites remain
needsReview rather than being blindly saved again. Native JPEG marker-removal and index
persistence/invalidation tests supplement the large-ID/checkpoint tests.
