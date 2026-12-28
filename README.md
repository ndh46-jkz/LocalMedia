# LocalMedia — personal on-device compressor

SwiftUI, iOS 16+, native AVFoundation/ImageIO/PhotoKit; no dependencies or FFmpeg.
Four lossy presets, Vietnamese gallery/queue, A/B review, JPEG/HEIC and ordinary supported
SDR H.264/HEVC Camera/screen recordings. Native processing stays on the device.

Save a new copy, or explicitly replace the original in Photos: save/verify the compressed
copy first, reverify exact source and destination, then request source deletion through iOS.
Never overwrite source data or alter Recently Deleted. Unverified/failed/uncertain saves
and NO_SAVINGS never permit deletion. Session batch replacement handles only reviewed,
saved verified results; no automatic deletion/replay after restart.

[Current user decision](MASTER_POLICY_AMENDMENT.md) supersedes conflicting historical
Master/hotfix rules. [Current implementation, evidence limits and device checklist](PRACTICAL_ENGINE_HANDOFF.md).
Metadata is basic date/offset/GPS/favorite/orientation/color; private analysis metadata is
not a preservation target. New copies may appear first in Recently Added.

Read selected Photos originals locally first; documented network-required errors offer
explicit iCloud download with progress/cancel. Wi-Fi guarding is best effort because
PhotoKit lacks a per-request cellular switch. No media upload, backend, analytics or telemetry.
LiveContainer shares host permissions/sandbox; independent installation is preferable for
private data. Files import issue remains HOLD.

Xcode 16.4 / Swift 6.1.2 / SDK 18.5, shared LocalMedia scheme.
`bash scripts/build-unsigned.sh` packages an unsigned arm64 IPA and SHA-256 file.
The existing GitHub Actions workflow builds and runs simulator tests. Physical-device
acceptance remains **DEVICE_PENDING**. Earlier handoffs document historical checkpoints.

Current 0.3 update: [automatic batch, tracking and gallery handoff](AUTOMATIC_BATCH_HANDOFF.md).
Preset savings defaults are 15/30/45/60%, configurable without changing encoding. Manual
low-positive savings can be saved deliberately; automatic sessions skip below threshold.
Verified outputs are indexed/tagged. Automatic sessions checkpoint, pause/resume and save
as they run; originals are deleted only after explicit final confirmation and revalidation.
