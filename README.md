# LocalMedia — P1 in progress

Offline SwiftUI compressor for iOS 16+, provisional identity `org.example.localmedia`.
Native AVFoundation / ImageIO / PhotoKit; no dependencies or FFmpeg. Never deletes,
changes or replaces a source. Only new copies are exported.

Choose a confirmed local file or an authorized local Photos asset, inspect the plan,
encode, review A/B and embedded metadata, acknowledge warnings, then save a new copy.
One staged item at a time. Photos may sync via OS iCloud settings. Provider residency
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
No hardware acceptance or completed P1 claim until real checks pass. See P1_HANDOFF.md.
