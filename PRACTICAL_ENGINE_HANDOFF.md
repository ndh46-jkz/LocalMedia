# Practical Engine & UX — DEVICE_PENDING

Baseline `866759b32ab9cc43848bd6ccb9ee6e1a85af7464` (latest Camera/screen stabilization).
Branch `refactor/practical-engine`; app 0.2.0 (5). The user's current
[decision](MASTER_POLICY_AMENDMENT.md) overrides conflicting historical Master/hotfix rules.

## Root cause and simplification

The new real Camera diagnostic proves an ordinary avc1/AAC MOV reached loaded tracks,
then failed because a metadata track had `unknownAssociation.video` as well as the
recognized metadata referent. The prior code demanded every auxiliary association and
identifier match an allowlist. That policy, rather than unreadable video/audio, caused
V_AUX_ASSOCIATION. The association graph and identifier allowlist are now removed.

The engine selects the main video and optional audio. Metadata/timecode annotations may
be omitted, independent of private Apple identifier/association names; other content
tracks still block rather than silently lose captions/image/audio. Known timed orientation,
capture date and GPS tracks are copied with a public video metadata referent. Native
preferredTransform remains unchanged. Constant orientation is read back; changing,
conflicting or unreadable orientation gets a specific rejection instead of a blanket
association error. Unknown annotations are not required to decode or reproduce playback.

Image metadata snapshots/writes now contain date/offset/subseconds, basic GPS and
orientation/color only. Video metadata handling keeps date/GPS/orientation basics.
Remove the unused metadata-count summary and exhaustive private/camera/lens/XMP diffs.
No nonessential metadata warning interrupts every save. GPS numeric rational round trips
use 1e-7 degrees/1 cm altitude rather than exact floating equality; real location changes
still warn. Photos basic-property readback stays. System Photos permission text now describes
explicit verified replacement rather than promising that deletion never happens.

Validation no longer decodes the source a second time, compares every source/output PTS
or hashes PCM bytes. The native encoder already decodes/streams the source to completion.
Full output pixel/PCM decode remains mandatory. Output frames match successfully submitted
encoder frames (not arbitrary source counts for a hypothetical FPS transformation). Check
track endpoints and relative A/V offsets, nonempty/ordered decoded video, audible PCM
continuity/sample rate/channels, geometry, preferredTransform, constant timed orientation
and supported color/range. Keep native writer sample durations, output no-reordering and
common video/audio movie clock from the previous proven screen-recording fix. Four preset
bitrates/quality/resolution and image format selection are unchanged.

PhotoKit no longer rejects unknown subtype bits or harmless extra resource roles before
inspecting actual content. Deterministic primary/current rendering selection stays;
Live/RAW/slow-motion/Cinematic and ambiguous/independent audiovisual resources remain
explicit unsupported cases. Staging completion/sync/close, async AVAsset loading, source
immutability, job ownership, disk checks and recovery remain. Files input code is untouched.

## Save and replacement

Result offers Save copy and Replace original. Replacement confirmation explains the
sequence; native PhotoKit owns its own deletion confirmation/authorization. No overwrite.

1. Encode/validate the owned original staging file; NO_SAVINGS disables exports/replacement.
2. Create a new Photos asset, set source creationDate/location/favorite.
3. Fetch the new asset, read its resource locally and match the validated output hash;
   verify basic Photos properties. Only success issues a session-only verified-copy receipt.
4. Immediately before deletion, fetch exact source/destination IDs, require unchanged
   modification dates, re-read/hash both resources and recheck basic Photos properties.
   Missing permission, iCloud-only/unreadable resource, external edit or mismatch keeps source.
5. Journal `deleting`, then issue delete for only the verified source IDs. Recheck IDs/dates
   inside the change block. No filename/date/size search. The destination is never a source
   in the same deletion batch. No Recently Deleted operations.
6. Report replaced only after native completion and fresh source-absent/destination-present
   fetch. Native failure/cancel/uncertain completion is reported separately; never auto-retry.

Batch button on the gallery acts only on up to 20 results already reviewed, saved and
verified in this session. The existing one-item queue stays manual. Candidate receipts
are consumed once before attempting replacement and are not persisted/replayed after
restart. New verification work uses owned jobs and is cancellable before the destructive
PhotoKit call. Progress and cancel are visible during pre-delete verification. The last
UI boundary requires the app still be active, including when a preceding save completed
while backgrounded. During system commit, app cancellation does not pretend to roll it back.
Journal recovery recognizes interrupted deletion and prompts inspection, without replay.

Public PhotoKit has no atomic compare-media-version-and-delete API. We check fresh
modification dates again at the last app-controlled boundary; the system then controls
its confirmation/commit. Do not claim a database transaction across verification and UI.

## Preview and iCloud

Replace unconstrained two-axis SwiftUI layout plus scaleEffect/custom magnification
state with a native UIScrollView/UIImageView. Compute a fit-sized base image, minimum
zoom=1, maximum=8, native pinch/pan, double tap zoom/reset. A/B swaps retain normalized
center and relative zoom in the same scroll view. No result-screen redesign.

Retain existing selected-original iCloud consent/progress/cancel and Wi-Fi route guard;
no new network subsystem. 3164 is documented networkAccessRequired, not a blanket label
for other resource-read failures. Thumbnail/readback stay local-only. PhotoKit's route
handover limitation is unchanged and shown in the UI. No upload/backend/telemetry.

## Evidence and limits

Exact tested SHA, Actions result and unsigned ARM64 artifact are linked in the PR/delivery.
Linux has no Xcode/AVFoundation; use existing macOS Xcode 16.4/Swift 6.1.2/SDK 18.5 CI.

Targeted regression covers generated six-track Camera-style H.264/HEVC MOV with four
mebx tracks, unrecognized Apple-style vdep association and unknown annotation identifiers;
resource staging through real encode/full output decode, plus VFR screen audio/no-audio,
portrait/landscape and nonzero start. A controlled changing orientation fixture must reject.
JPEG/HEIC essential metadata and native zoom fit/reset/A-B viewport are exercised. Save-
replacement tests exercise the production verify→journal→delete boundary with controlled
I/O: unreadable/mismatched/unverified/no-savings/self-ID candidates cannot reach delete;
batch deletes only eligible IDs; cancellation, denied deletion and recovery do not replay.

No original real Camera/ReplayKit fixture or physical iPhone/LiveContainer/iCloud account
was available. Generated media are structural simulations, not device acceptance. Photos
system permission/delete dialogs, actual library save/re-fetch, real iCloud transfer/route
changes and finger gestures on iPhone require device testing. Controlled I/O deletion tests
prove application ordering/gates; they are not proof of a completed native Photos deletion.

## Short iPhone 11 checklist / Tuất

Build the exact delivered SHA using existing unsigned-ARM64 script/workflow; do not build
old main. Verify IPA hash, architecture, min iOS 16 and no signing; do not wait on long queues.

- [ ] Ordinary failing Camera H.264 and HEVC: import → compress → correct portrait/landscape,
      color, audio and ending; unknown mebx association must no longer block.
- [ ] Proven screen recording: preserve successful compression; now save to Photos and play
      the saved copy fully, with audio/sync/date/GPS checked. Also test no-audio screen video.
- [ ] JPEG/HEIC: fit preview, pinch out/in to fit, double tap reset, pan, A/B same region.
- [ ] Save copy keeps original; replace creates/verifies copy then iOS asks to delete exactly
      the selected original. Cancel/deny delete: saved copy remains and status is clear.
- [ ] Review/save several queued results, confirm batch replacement; errors/no-savings/
      changed or missing copies must not be deleted. Kill during save/delete: no replay.
- [ ] Selected iCloud original: consent, progress, cancel/retry; no library-wide download.
- [ ] Insufficient storage/cancel during verification keeps original; owned temp cleanup.

State stays DEVICE_PENDING. Files input remains HOLD; no unrelated features or MiniCC changes.
