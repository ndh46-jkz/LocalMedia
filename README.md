# LocalMedia — P1 device-test build

Offline SwiftUI compressor for iOS 16+, provisional identity `org.example.localmedia`.
Native AVFoundation / ImageIO / PhotoKit; no dependencies or FFmpeg. Never deletes,
changes or replaces a source. Only new copies are exported.

Choose a confirmed local file or an authorized local Photos asset, inspect the plan,
encode, review A/B and embedded metadata, acknowledge warnings, then save a new copy.
Queue up to 20 lightweight selections; one staged item at a time. Photos may sync via OS iCloud settings. Provider residency
cannot be guaranteed; use On My iPhone and airplane mode for strict local testing.
LiveContainer has shared permissions and no guest sandbox isolation; independent
SideStore installation is recommended for private media.

Supported path: opaque single RGB SDR 8-bit JPEG/HEIC (30 MP limit); MOV/MP4
H.264/HEVC Main 8-bit explicitly tagged Rec.709, one video and optional mono/stereo
AAC passthrough, simple edit timeline. Preserve original dimensions, timestamps and
orientation; no silent HDR conversion or audio removal. Unknown/complex inputs skip.
All presets are lossy, Balanced is default; constants await device calibration.
Metadata warnings require acknowledgment; proprietary fields remain unverified.

Build: Xcode 16.4 / Swift 6.1.2 / SDK 18.5. Open LocalMedia.xcodeproj, shared scheme.
`bash scripts/build-unsigned.sh` creates `build/LocalMedia-unsigned.ipa` plus SHA-256.
GitHub Actions runs simulator XCTest then packages unsigned arm64 IPA. A signed,
provisioned copy is required for independent physical-device installation.
Native app build and 13 simulator tests passed in the verified run recorded in
P1_HANDOFF.md. This does not establish physical-device acceptance. Test the IPA with
nonprivate fixtures first, especially Photos/Files permissions, iCloud rejection,
background/kill recovery, low disk, text quality and thermal behavior.
See P1_HANDOFF.md for supported limits, evidence and remaining device checks.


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
