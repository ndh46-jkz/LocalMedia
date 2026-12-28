> Historical P1 report. For the current Vietnamese UI compatibility update and revised metadata/resource policy, see [ENGINE_COMPAT_HANDOFF.md](ENGINE_COMPAT_HANDOFF.md).

# LocalMedia P1 handoff — device acceptance pending

Repository: https://github.com/ndh46-jkz/LocalMedia • branch `main`.
Verified implementation SHA: `2222314bbfb252e624eff047fcdf5ac1b59abc8c`.
Evidence: https://github.com/ndh46-jkz/LocalMedia/actions/runs/52257754139 — SUCCESS,
13 XCTest cases, zero failures/skips; unsigned arm64 IPA and test result uploaded.
A follow-up adds two disk/cleanup tests and this evidence record; its exact final SHA
and run are reported in the chat. It changes no application behavior.
The user authorized implementation with the two supplied master documents, then
removed the requirement to change repository visibility. GitHub actually reports
Private; no visibility change has been performed. MiniCC was not read or changed.

## Build and evidence

- Cloud authoring machine: Linux, no Swift compiler or Xcode. No local iOS compile claim.
- GitHub workflow: `.github/workflows/ios-unsigned.yml`, `macos-15`, exact Xcode 16.4,
  Swift compiler 6.1.2, iPhoneOS SDK 18.5. These version checks passed in CI.
- Deployment iOS 16.0, Swift 6 language mode; provisional bundle `org.example.localmedia`.
- `bash scripts/build-unsigned.sh`: generic iOS Release, signing disabled, arm64 and
  MinimumOSVersion checks, Payload ZIP test and SHA-256. Artifact
  `LocalMedia-unsigned-<SHA>` contains IPA/checksum, retained 14 days.
- Simulator XCTest: `xcodebuild test -project LocalMedia.xcodeproj -scheme LocalMedia
  -destination 'platform=iOS Simulator,id=<available-iOS-18-device>' CODE_SIGNING_ALLOWED=NO`.
  Result bundle uploaded as `LocalMedia-tests-<SHA>`.
- Verified IPA artifact for the SHA above: `LocalMedia-unsigned-2222314bbfb252e624eff047fcdf5ac1b59abc8c`
  (artifact ID 18035415465, 256901 bytes compressed artifact archive). Device binary
  architecture, plist, ZIP and signing absence checks passed on the macOS runner.
  Cloud artifact download returned HTTP 403 at the redirected storage endpoint;
  no claim of a second local inspection. Download through the GitHub run's Artifacts UI.
- Local checks passed: shell syntax, scheme XML, workflow YAML, PBX reference graph,
  Swift file inventory and a scan for source-destructive/network APIs.
- Initial CI exposed test product naming, SwiftUI property wrappers and CoreMedia
  bridging issues, corrected in subsequent commits. Final run status is recorded
  in the chat; no assumption that a queued run is green.
- No personal media, source attachment contents, credentials or provisioning material
  were committed. Test JPEG and video are synthesized inside XCTest.

## Implemented

Native JPEG/HEIC re-encoding, HEVC video encode with AAC passthrough, strict structural
eligibility and visible skip reasons, deterministic planning, original dimensions,
VFR timestamps and transforms, full output pixel/PCM decode, track/geometry/color
readback and metadata comparisons. Image metadata uses per-group recognized-key
allowlists; unknown fields are warnings, never blanket preservation. Source staging
hash checked before/after encode. Output only becomes ready after validation.

PhotoKit latest-100 authorized asset selection supports limited permission; resource
streaming uses network=false, bounded writes and cancellation. Complex resources skip.
Files import requires user confirmation of residency, rejects ubiquitous items and
symlinks, balances security scopes and coordinates reads. Source URLs are read only.

New Files copies use O_EXCL and streamed hashes. Photos uses a creation request only,
restores source library date/location/favorite when available, then requests the new
resource locally and compares its hash and supported properties. Saved but unreadable
is unverified. Save attempts are never automatically replayed; one attempt per job.

UUID-owned journal directories, conservative dynamic phase disk budget, live disk
checks, 8 GiB input ceiling, foreground cancellation, thermal admission gate and idle
timer restoration. Recovery removes only verified owned jobs and reports uncertain
exports. No media, filenames, GPS or asset IDs in diagnostics/CI logs.

## Deliberate limits and remaining work

- The pending selection is bounded to 20 lightweight Photos/Files references, one
  staged/ready item total. Review/save/close then manually load next. No auto-save.
- No resizing/FPS caps, H.264 output option, PNG conversion, target-size/bitrate UI,
  diagnostics export, background work, extensions, direct VideoToolbox or P2 search.
- Video allowlist is intentionally narrower: explicit Rec.709 video-range, simple
  single-segment edits, Main 8-bit HEVC / standard H.264 profiles, mono/stereo AAC.
  Unverified color, profiles, aperture, unusual transforms, extra tracks, fragments
  or external references skip. Unknown proprietary atoms cannot all be detected.
- Video timestamp comparison is deliberately strict (millisecond rolling digest,
  decoded counts, boundaries, total durations and maximum gap); valid but retimed
  inputs may fail closed. No perceptual equivalence or sync guarantee from full decode.
- Image limit is 30 MP; profile must decode as sRGB or Display P3. No gain-map/depth
  support. Auxiliary detection covers known identifiers, not every proprietary field.
- Unknown image metadata, XMP and private MakerNotes may not survive. Always show
  metadata warning, locally expose AVFoundation/ImageIO-visible comparisons, require
  acknowledgment. Dates/offset strings are not inferred. GPS numbers are compared as typed numeric values; date offsets remain exact strings.
  Unsupported value types are unverified, not preserved.
- Preview is a single video player with source/output toggle; switching restarts
  playback. Images support tap zoom. Synchronized A/B seeking remains outstanding.
- Ready files are released after verified save, Close or next-launch recovery. OS may clear Caches.
  Cancel waits for native work to release files. No bitstream resume.
- Destination names retain a sanitized source basename with LocalMedia + UUID suffix.
- Provider behavior cannot be guaranteed offline. OS picker/Photos sync is disclosed;
  strict local testing requires On My iPhone plus airplane mode.
- Diagnostics retain at most 50 aggregate technical job records locally, with a clear
  control and no upload. More fixture coverage and device calibration remain necessary.

## Initial preset constants (unmeasured)

Image quality: Preserve .92, Balanced .82, Compact .65, Extreme .45.
HEVC bits/pixel/frame: .14, .10, .065, .04; Screen/text multiplier 1.35,
Camera/motion 1.2. Keep dimensions and timing for all presets. Cap requested video
rate at 95% of source estimate, lower bound 100 kb/s, heuristic pixel floor 250 kb/s.
Estimated bytes: (video+audio rate) × seconds / 8 × 1.04 + 64 KiB.
No hardcoded 70% compensation, trial encode or fixed reduction promise.
No-savings recommendation: at least 5% and 4096 bytes; never auto-export.
Disk estimate accounts for stage, bounded estimated output, destination/readback and
64 MiB safety margin, with live checks. It is not a reservation or RAM guarantee.
P2 must tune visual quality, bitrate floors, thermal behavior, wall time and peak RAM
on iPhone 11; the anecdotal 168 MB → 4 MB is not a target.

## Acceptance matrix / device checklist

All physical-device cases remain **DEVICE_PENDING** until owner evidence exists.
CI test names are evidence only when their run actually passes.

| ID | Status / next evidence |
|---|---|
| A01 | PASS CI: JPEG 1/6/8, EXIF date/+07:00 offset, south GPS and source hash; HEIC re-encode. P3/device corpus pending |
| A02 | PASS CI: landscape silent video and rotated portrait VFR full decode/transform. 1080p/4K/device corpus pending |
| A03 | PASS CI: VFR portrait, 20 ms audio offset, full timeline digest/counts, head/mid/tail luma markers (12-level fixture tolerance), exact decoded PCM. Real screen/text corpus pending |
| A04 | PASS CI: silent video and mono AAC offset passthrough, decoded PCM hash identical. Stereo device pending; AAC transcode unsupported |
| A05 | Pure savings/budget/preset tests; visual Extreme calibration device pending |
| A06 | Container reference/fragment tests; HDR/multi-track/encrypted fixtures pending |
| A07 | Truncated image test; RAW/Live/alpha/gain-map/multi-image device fixtures pending |
| A08 | Metadata mismatch test + decode guards; corrupt video/output fixtures pending |
| A09 | DEVICE_PENDING: denied/limited/cloud-only/airplane-mode PhotoKit |
| A10 | Exclusive copy collision test; Files provider/revoked permissions DEVICE_PENDING |
| A11 | PASS CI: native video cancellation with original hash unchanged, scoped cleanup and budget overflow. Actual ENOSPC/Photos/image interruption device pending |
| A12 | Owned cleanup/symlink/uncertain export recovery tests; lock/kill DEVICE_PENDING |
| A13 | Hash/readback implemented; actual Photos/Files save and permission variation DEVICE_PENDING |
| A14 | Bounded 20-item selection and one active/staged/ready item; device batch tests pending |
| A15 | DEVICE_PENDING: bytes, requested/actual bitrate, duration, RAM, thermal, text/motion A/B |
| A16 | DEVICE_PENDING: LiveContainer version/iOS/signing; independent installation permissions |
| A17 | Source fixture hashes and code review; airplane-mode/no-network device evidence pending |

Use a small nonprivate corpus: ordinary JPEG orientation/date/GPS, plain HEIC, short
landscape/portrait Rec.709 camera clips, VFR screen/text clip, silent clip, AAC offset
marker clip, already compact source, HDR/depth/Live Photo as rejection fixtures.
Do not upload device media or logs containing private metadata.

## Risk / blocker ordering

P0 before declaring device acceptance: final follow-up CI, additional malformed-media
and true ENOSPC/image/PhotoKit interruption tests; intended-installation import/export tests; manual
review that no source-destructive or cloud path exists. Do not label this MVP/complete
until the mandatory acceptance gaps above are resolved. Any file failing content,
geometry, timing or color validation cannot be exported. Metadata-only uncertainty
requires the explicit per-item warning acknowledgment.

P1: expand typed metadata/container format coverage,
expanded fault-injection coverage, improve cancellation
fault injection and destination verification coverage. No request to change source.
P2: device-calibrated preset/thermal/performance tuning only after P1 acceptance.
