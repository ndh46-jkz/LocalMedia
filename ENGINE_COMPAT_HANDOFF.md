# P1 Engine Compatibility / Practical Metadata — DEVICE_PENDING

Baseline: `ui/p1.1-candidate` at **7644ad65849e8d16aee96e75c321941ba95f5cd3** (PR #1),
not main. Fix branch: `fix/p1-engine-compat`. UI remains Gemini's Vietnamese P1.1,
gallery, queue, setup, result, A/B and safe source retry. No MiniCC changes.
The current user request supersedes the Masters' blanket rejection of auxiliary
resources/tracks and all-metadata warning acknowledgment; other safety invariants stay.

## Root causes confirmed in code, versus device facts

- `PhotosAdapter.stage`: the conjunctive guard `mediaSubtypes.isEmpty && resources.count == 1`
  rejects every nonempty subtype (including benign screenshot/panorama/streamed flags)
  and any multiple-resource asset even when
  a safe primary/current representation is identifiable. Its single error also
  conflated Live, RAW, edits, burst and slow-motion. Confirmed policy defect; no
  original device resource manifests were supplied to identify each observed clip.
- `VideoEngine.inspect`: `tracks.count == video.count + audio.count` rejects every
  extra track, and its combined error conflates protection, no video, multiple video,
  multiple audio and auxiliary tracks. Timeline checks ran on auxiliary tracks too.
  Confirmed policy defects; screenshots alone do not prove the failing track's type.
- Secondary gates remain explicit: codec/profile, missing/unsupported color, aperture,
  geometry, edit timeline, AAC/channel compatibility, container references. Each new
  failure has a code and redacted structural context. No claim all user failures were
  timed metadata, or that all iPhone media now pass without device confirmation.
- Metadata UI counted arbitrary ImageIO/AVFoundation keys and required every save to
  acknowledge generic warnings. Array indices in video metadata keys also made
  reordered metadata look lost. These are not a practical preservation measure.
- Thumbnail requests were keyed only by asset ID: preview and grid could cancel each
  other. A nil opportunistic callback overwrote an existing image. Completed requests
  remained in dictionaries; view disappearance stopped all PHCachingImageManager
  caching. These lifecycle defects can explain placeholders, but the exact transient
  screenshot incident is not proven without device reproduction.

## Compatibility policy

PhotoKit: inspect subtype roles, reject Live/burst/slow-motion/Cinematic/unknown
semantics explicitly. Screen recordings are evaluated by actual resources/tracks, not by a guessed screen-recording subtype (none exists in the target SDK); screenshot flags alone are not a rejection. Select
one current full-size rendering when available; a resource with adjustments but no
current full rendering is rejected, never silently replaced by an unedited original.
Known supplementary resources can coexist. RAW/paired media/extra audio/ambiguous or
unknown resources remain blocked. All resource bytes still use network=false,
streamed bounded writes and cancellation. No KVC, automatic download or source edit.

AVFoundation: exactly one video and at most one audio essence track. Classify auxiliary
tracks using media type, codec and metadata identifiers. Identified QuickTime camera,
motion/face annotations and timecode can be omitted from a new independent copy and
are reported technically. Timed location loss is essential and requires acknowledgment.
Unknown metadata, captions/subtitles, spatial/depth/HDR semantics and unknown content
remain rejected. Identifier values and payloads never enter diagnostics. Timeline
checks apply to essence; auxiliaries extending playback beyond essence are rejected.

H.264/HEVC 8-bit SDR MOV/MP4 (Main-compatible profiles 1/2 only when hvcC reports 8-bit 4:2:0; P1 output explicitly Main 8-bit): preserve VFR/sample timestamps, audio offsets,
transform and supported color. Accept tagged Rec.709 / P3-D65 with Rec.709 or sRGB
transfer; do not invent missing tags. Full-range buffers negotiate the matching range,
with output range/color readback still enforced. AAC mono/stereo including HE profiles
use passthrough only if native writer accepts. No HDR tone-map or silent audio removal.
Full output decode, reader/writer completed, geometry/color and complete timing/count
checks remain mandatory. Unknown auxiliary formats or unverified color may still skip.

## Practical metadata and output

- Essential summary: capture date, offset, GPS, display orientation, color and video
  timeline/audio; verified badges only after corresponding readback evidence.
- Embedded metadata comparison remains expandable. MakerNotes/custom XMP/lens detail
  are best-effort, not a save blocker or a preservation-percentage KPI.
- Confirm only essential unsupported/unverified fields or NO_SAVINGS. Content failures
  never become exportable results. No-savings copies remain explicit opt-in.
- Photos creation request sets original creationDate/location/favorite. Re-fetch new
  asset and separately check library properties before resource hash verification.
  Missing permission/resource yields unverified, not fake PASS. Favorite best-effort.
  Date added is NEW, cannot be set to preserve date-added sort position. Source never
  changed. Exact metadata values remain local UI only, not diagnostic logs.
- Image format picker: Auto / Original / HEIC / JPEG. Auto prefers advertised native
  HEIC encoder; no hidden retry if encode fails, choose Original/JPEG manually.
  Chosen output is shown before saving. No upscale/profile flatten; image eligibility
  and full decode guards remain. Safe retry reads original staged source, never ready
  output. Existing four presets and NO_SAVINGS threshold stay unchanged.

## Thumbnail lifecycle

Per-consumer UUID tickets, stale-generation suppression, completion/cancellation
cleanup, retain last valid image on nil callback, bounded 48 MiB/180-entry local cache.
Grid and full preview have separate requests. Foreground re-issues visible requests;
library changes invalidate stale cache and preserve previously paged item count.
Denied/revoked permission clears cache. Fetch result remains lazy, pages of 120,
no 100-item limit, no media downloads. Test scrolling >3,000 on device; synthetic ticket
tests are not a gallery performance benchmark. Cached thumbnail is not proof the
original is local.

## Test evidence / limits

No original iPhone Camera or screen-recording files were supplied. Native generated
H.264 MOV, HEVC MOV, H.264 MP4, recognized/unknown timed metadata tracks, portrait/VFR,
AAC offset/PCM/luma markers are synthetic regressions, NOT real-device acceptance.
JPEG→JPEG/HEIC/Auto, HEIC→HEIC, GPS/date/offset/orientation, immutable hashes, native
cancel, disk budget and owned cleanup regressions are in XCTest. Pure policies cover
multiple resources, auxiliary roles, essential vs optional metadata, Photos property
readback and grid/preview ticket races. PhotoKit actual save/creationDate and real
library behavior require device permission/installation tests.

Authoring environment is Linux without Swift/Xcode. Local static checks: project
source inventory/reference graph, XML/YAML, shell syntax, diff whitespace, invariant
review. XCTest requires Xcode 16.4/Swift 6.1.2/SDK18.5. Record actual run results in chat;
never label added tests as passed before a run. Source remains unsigned ARM64-ready.

## Tuất: CI/Bitrise handoff

Use this fix branch/SHA, not main and not the unpatched candidate. CI workflow is
`.github/workflows/ios-unsigned.yml` (manual dispatch with ref supported), scheme
`LocalMedia`, iOS 16.0, provisional bundle `org.example.localmedia`. Build command:
`bash scripts/build-unsigned.sh`. Tests: `xcodebuild test -project LocalMedia.xcodeproj
-scheme LocalMedia -destination 'platform=iOS Simulator,id=<available-device>'
-resultBundlePath build/TestResults.xcresult CODE_SIGNING_ALLOWED=NO`.
Workflow builds unsigned arm64 IPA, checks plist/architecture/ZIP/signing absence,
uploads IPA + checksum, then runs XCTest and uploads xcresult. Inspect actual IPA,
verify commit, Payload/LocalMedia.app, arm64 and minOS16; do not publish Latest or merge
without owner instruction. Coordinate Bitrise/runner fallback only if needed; no
long runner waits here. No Bitrise credentials or user media added to repo.

## iPhone 11 / iOS 18.7 checklist (all DEVICE_PENDING for this change)

1. Camera Most Compatible H.264 MOV, then ordinary SDR HEVC MOV, portrait/landscape,
   camera audio. Record ONLY rejection code/structure if blocked; no personal files.
2. Screen recording silent and microphone/app audio, VFR text; check head/mid/tail A/V,
   duration, color, orientation and readable text. HDR/multiple-audio stays explicit.
3. Original previously failing assets with supplementary resources: confirm selected
   role and rendering match gallery preview. Edited-without-current must reject.
4. JPEG→JPEG, JPEG→HEIC/Auto and HEIC→HEIC: quality, size, orientation, date/offset/GPS;
   efficient sources show NO_SAVINGS. Retry preset/format from same original.
5. Save new Photos copy: verify capture date/location/favorite versus original; compare
   capture-date ordering separately from date-added ordering. Limited/denied access:
   no false verification, Files fallback. Original asset/resources unchanged.
6. Nonessential metadata loss: no mandatory acknowledgment. Essential loss: specific
   warning and explicit acknowledgment. Corrupt content: no save action.
7. Scroll >3,000, switch albums/filters, long-press previews, background/foreground,
   revoke/change limited selection. No stuck placeholder or cache from revoked items.
8. Airplane mode: cached thumbnails can appear; cloud-only original must fail locally
   with no download. Cancellation, low disk, background/kill during encode/export:
   scoped cleanup, recovery, no source change or automatic uncertain-save replay.

## Verified checkpoint and final source delta

2026-12-28: Xcode 16.4 / Swift 6.1.2 / SDK 18.5 workflow
https://github.com/ndh46-jkz/LocalMedia/actions/runs/52296569263 completed SUCCESS for
**b0680ce2c8df9ce17d75cdfb3b2f5b55efaceeab**: **38 XCTest cases, zero failures**.
This includes actual native synthetic H.264 MOV + known timed metadata omission,
HEVC MOV, H.264 MP4, unknown timed metadata rejection, VFR portrait/AAC/PCM/luma checks,
JPEG→JPEG/HEIC/Auto, HEIC→HEIC, date/offset/GPS, safe cancellation/cleanup and all
Vietnamese UI policy regressions. No real Camera-origin fixture was available.
Unsigned IPA and xcresult artifacts are uploaded under that exact SHA (IPA artifact
ID 18050456674). Compile fixes used the target SDK's public PhotoKit resource cases
and native `kVTProfileLevel_HEVC_Main_AutoLevel` setting for AVAssetWriter; no direct
VideoToolbox encoder session or third-party dependency was added.

The final source commit after this checkpoint only improves rejection-message counts,
shows the already computed Photos-property readback message outside technical details,
and bumps the displayed version to **0.1.2 (3)**. Its exact SHA is in the chat/PR head.
Tuất must build/verify this FINAL SHA for delivery, not hand the earlier 0.1.1 artifact
to the user as the final build. CI/Bitrise coordination and IPA delivery remain the
handoff step; no prolonged runner wait or merge is required here.
