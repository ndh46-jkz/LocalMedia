# LocalMedia — P1 device-test build

On-device SwiftUI compressor for iOS 16+, provisional identity `org.example.localmedia`.
Native AVFoundation / ImageIO / PhotoKit; no dependencies or FFmpeg. Never deletes,
changes or replaces a source. Only new copies are exported.

Choose a confirmed local file or an authorized Photos asset, inspect the plan,
encode, review A/B and embedded metadata, acknowledge essential-metadata or no-savings warnings when needed, then save a new copy.
Read Photos originals locally first; an explicitly confirmed download is available only when PhotoKit reports network access required. Wi-Fi-only route guarding, download progress and cancellation are available. See [MASTER_POLICY_AMENDMENT.md](MASTER_POLICY_AMENDMENT.md) for the exact policy and PhotoKit cellular limitation.
Queue up to 20 lightweight selections; one staged item at a time. Photos may sync via OS iCloud settings. Provider residency
cannot be guaranteed; use On My iPhone and airplane mode for strict local testing.
LiveContainer has shared permissions and no guest sandbox isolation; independent
SideStore installation is recommended for private media.

Supported path: opaque single RGB SDR 8-bit JPEG/HEIC (30 MP limit); MOV/MP4
H.264/HEVC 8-bit explicitly tagged supported SDR Rec.709/P3, one video and optional mono/stereo
AAC passthrough, simple edit timeline. Preserve original dimensions, timestamps and
orientation; no silent HDR conversion or audio removal. Unknown/complex inputs skip.
All presets are lossy, Balanced is default; constants await device calibration.
Nonessential metadata is best-effort and does not block saving; essential losses require acknowledgment. Proprietary fields remain unverified.

Build: Xcode 16.4 / Swift 6.1.2 / SDK 18.5. Open LocalMedia.xcodeproj, shared scheme.
`bash scripts/build-unsigned.sh` creates `build/LocalMedia-unsigned.ipa` plus SHA-256.
GitHub Actions packages unsigned arm64 IPA and runs simulator XCTest. A signed,
provisioned copy is required for independent physical-device installation.
Native app build and 38 simulator tests passed at the compatibility checkpoint recorded in
ENGINE_COMPAT_HANDOFF.md. This does not establish physical-device acceptance. Test the IPA with
nonprivate fixtures first, especially Photos/Files permissions, iCloud consent/cancel/route changes,
background/kill recovery, low disk, text quality and thermal behavior.
See VIDEO_STABILIZATION_HANDOFF.md for current work and device checks; prior handoffs are historical checkpoints.


## P1 compatibility update (Vietnamese P1.1 baseline)

See [ENGINE_COMPAT_HANDOFF.md](ENGINE_COMPAT_HANDOFF.md) for the current fix based on
`ui/p1.1-candidate` / `7644ad6`, redacted diagnostic codes, regression coverage and
Tuất's CI/device checklist. This request supersedes the earlier blanket auxiliary
track/resource and all-metadata warning policy. Recognized nonessential auxiliaries
are reported technically, unknown/content-bearing tracks still block. Save warnings
focus on capture date/offset, GPS, orientation/color and timeline/audio. Photos copies
restore capture-date/location properties where available; date-added remains new.
Image output supports Auto, Original, HEIC and JPEG; Auto prefers native HEIC. The
original staged source is retained for preset/format retry, never the lossy output.
Physical-device acceptance of this update is **DEVICE_PENDING**.
