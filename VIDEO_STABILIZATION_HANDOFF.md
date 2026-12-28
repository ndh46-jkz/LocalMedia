# Camera & Screen Recording Stabilization — DEVICE_PENDING

Baseline: `9cf4dded859ca8d403a651da48f26b1bed6f677b` (latest remote at task start).
Branch: `fix/video-stabilization`. Version 0.1.3 (build 4). Vietnamese Gemini UI, gallery, image presets and
Files picker are retained. Files opening issue remains HOLD. No MiniCC changes.
Current iCloud policy is [MASTER_POLICY_AMENDMENT.md](MASTER_POLICY_AMENDMENT.md),
superseding the conflicting no-download clauses in the uploaded Master documents.

## Findings and changes

### Camera MOV / V_AUX_UNKNOWN

The six-track device inventory establishes that AVFoundation successfully loaded
one avc1 video, one AAC and four mebx tracks. It does NOT identify the four metadata
schemas or establish that all are disposable. The previous classifier rejected every
video-orientation identifier (its forbidden substring included orientation), and only
recognized a narrow set of capture annotations. It did not inspect associations or
report schema names. The exact schema that failed on the user's clip is still unknown.

Inspection now loads association types and associated tracks, including inbound
references, and records recognized schema names (never values), role and preserve/omit
reason. Unknown identifiers are redacted rather than risking arbitrary private strings.
Only metadataReferent associations to the single video/audio essence are accepted;
chapter/content/dependency associations remain blocked. Unknown mebx is still blocked.

Known timed `com.apple.quicktime.video-orientation` and `location.ISO6709` tracks
are kept with their original metadata groups, source timescale, relative timestamps
and metadataReferent associations. They are read back group-by-group with typed value
and timing equivalence before review. This avoids guessing that a dynamic orientation
or location annotation can be dropped. Recognized camera calibration, motion and face
annotations may be omitted from an independent compressed copy; the report lists this.
Cinematic/depth/spatial/stereo/HDR/unknown presentation dependencies remain unsupported.

### Screen recording / full-decode timeline failure

Confirmed code defects: the previous validator required identical CMSampleBuffer
counts and a rolling hash of timestamps rounded to milliseconds for both video and
PCM audio. Audio buffer boundaries are not audio frame counts. Equivalent timescale
rounding could change the hash; valid packet regrouping could change buffer count.
The single generic error concealed which comparison failed. This explains possible
false rejection, but no available original establishes which comparison failed on
the user's screen clip.

The encoder also left the last VFR frame's duration to writer inference. endSession
alone does not extend an inferred last sample. It now uses one-frame lookahead to
write each decoded video sample duration from the next PTS, or from the source video
track endpoint for the final frame. Output frame reordering is disabled so the native encoder/writer keeps the final
presentation interval; source B-frames are still fully decoded in presentation order.
The default 600-tick movie clock caused a second reproducible truncation: source
3.799977324s became 3.798333333s even after fixing the frame-reordering tail. The
writer now chooses an exact common movie clock from source video/audio track and
edit timescales (e.g. 60000 + 44100 → 8820000), with checked integer overflow.
This changes writer precision, not validator tolerance. The writer also uses source
video mediaTimeScale and explicitly ends the common session at the source video/audio essence endpoint. All tracks retain source timestamps and offsets;
no independent rebasing, FPS limiting, resizing or silent audio removal is performed.

Full pixel/PCM decode remains mandatory for BOTH source and output. For the actual
P1 plan (every frame retained), the validator streams video readers in lockstep and
requires identical presentation-frame counts plus each PTS within the sum of the two
half-time-tick quantization bounds (plus floating-point epsilon). Decoded presentation
order is checked; DTS is diagnostic, not treated as presentation order. Track start/end
must match within the same rational-time bound. Variable intervals and held VFR frames
are preserved; no assumed constant FPS is used as validation tolerance.

AAC remains compressed passthrough. Validation counts per-channel decoded PCM frames,
checks sample rate/channels, PCM continuity, endpoints and exact canonical interleaved
PCM bytes via a bounded streaming fingerprint. Fingerprints/content are not logged.
Buffer packet counts are diagnostic only. Priming/padding are resolved by AVFoundation's
full PCM decode, output presentation timestamps, explicit trim attachments and track
edit ranges. Only the declared audible PCM window is counted/compared; priming/padding
bytes are excluded rather than excused by a packet tolerance. Video timings already
map source edits, so their original trim attachments are removed after constructing
the new display intervals to avoid applying trims twice. A real change in audible frames is blocked,
not hidden behind a whole-AAC-packet tolerance. One PCM frame plus time quantization
bounds decoded-boundary/continuity rounding. A future FPS-changing or audio-transcoding
plan must implement a different explicit validation contract; none exists in this P1.

Diagnostics identify source/output/comparison/encode, exact failed check, expected and
actual, decoded video-frame vs PCM-buffer/frame units, first/last PTS/DTS, track bounds,
duration, timescale, reader status, writer status/native error chain and transformation
plan. Native descriptions/userInfo, paths/names, media values and GPS are excluded.

## End-to-end audit

- PhotoKit: narrow screen-recording subtype shim remains; primary/current resource role
  selection remains, not resource count. Protection/Live/slow-motion/complex cases still block.
- Local-first resource stream waits for completion and sync/close before owned staging
  rename. Authorized iCloud retry uses the same helper and resumes the same pipeline.
- AVAsset async loading/property errors remain distinct from successful empty/no-video lists.
- Structural profile, SDR color/range, geometry, simple linear segments and AAC checks remain.
  Segment duration equality now uses time quantization instead of a fixed decimal threshold.
- Writer backpressure and cancellation drain remain. Metadata inputs use the same pumps;
  no full media buffering. Writer/reader failures now retain native domain/code diagnostics.
- Output is independently inspected; geometry/transform/color/audio presence, full decode,
  timeline, PCM and essential timed metadata must pass before ready-file rename or review.
- Review retains practical metadata warnings/NO_SAVINGS. Photos creates a new asset,
  sets source creationDate/location/favorite and re-fetches properties plus local resource
  hash. Verification failure remains unverified; uncertain saves are never automatically repeated.
- Cleanup and recovery remain restricted to UUID-owned jobs; originals are never changed.

## Test evidence and limitations

See the exact final SHA and Actions run in the PR/delivery message. Linux has no Xcode;
Swift/AVFoundation execution is performed by the existing Xcode 16.4 / Swift 6.1.2 /
iOS SDK 18.5 macOS workflow. No FFmpeg or additional dependencies were installed.

New generated fixtures exercise resource-stream staging → async inspect → plan → HEVC
encode → independent inspect → full pixel/PCM decode → timeline/essential metadata
validation → ready result. They model H.264 and HEVC MOV, six tracks including four mebx,
metadataReferent associations, timed orientation/location, variable intervals including
long held frames, nonzero start, delayed AAC, audio absent/present, portrait/landscape.
Negative fixtures shift PTS or omit a frame and must fail. Existing tests cover AAC
marker content, VFR visual markers, source immutability, JPEG/HEIC, cleanup, disk-budget
policy, cancellation/recovery, Photos-property comparison and previous import regressions.
Network tests cover the exact native 3164 mapping, non-iCloud error distinction,
Wi-Fi route policy and cancellation/completion/staging ordering.

These are structural simulations, not real Apple Camera/ReplayKit captures. There is
no signed physical iPhone or LiveContainer session, real iCloud account/network handover,
3,000-item device library or real Photos save available here. Actual Photos creationDate,
GPS/favorite readback and cloud progress/error/route behavior require device testing.
No device acceptance is claimed. Minimum reproduction material if either still fails:
one original short nonprivate Camera MOV and one original screen recording preserving
all tracks/timestamps (do not re-encode via messaging), plus the new redacted diagnostic.
Sharing media is optional; diagnostic schema/timing evidence can guide the next test.

## Tuất handoff and iPhone 11 checklist

Build the final delivered SHA with `bash scripts/build-unsigned.sh` or dispatch existing
`ios-unsigned.yml`; verify unsigned arm64, deployment 16.0, artifact SHA-256 and no signing.
Do not rebuild main or the old UI-only branch. Do not wait on a long runner queue.

- [ ] Actual failing Camera H.264 clip: import, inspect all six tracks, compress, A/B
      orientation/audio/head-mid-tail, save independent Photos copy, verify date/GPS.
- [ ] Ordinary HEVC Camera clip: same, with supported SDR 8-bit; HDR remains explicit skip.
- [ ] Actual failing VFR screen recording: full decode/PTS/PCM passes, no clipped/extended
      tail, drift or frozen new frames. Save successfully with creationDate verification.
- [ ] Screen recording without audio; portrait/landscape; short and longer held-screen clips.
- [ ] Original byte/content/properties remain unchanged; only new copies appear.
- [ ] Cloud-only selected original: local read first → 3164 → consent; no download before
      consent. Show progress, cancel/clean then retry, failure/retry, Wi-Fi loss/cellular
      route guard. No thumbnail/library prefetch. Check host cellular settings for strict Wi-Fi.
- [ ] Low storage, cancellation during encode/decode/download, background and recovery;
      no ready/export of invalid or incomplete output, no uncertain-save replay.
- [ ] Files import stays HOLD; do not treat its unresolved issue as fixed by this delivery.

Final state remains **DEVICE_PENDING** until BOTH user clips compress AND save on the device.
