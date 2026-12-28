# P1 Video Import Hotfix A/B/C — DEVICE_PENDING

Base: `8b779bf24cb52ab2e56fd9d19ebaab22f7cb9618`, the compatibility update derived
from Gemini's Vietnamese UI candidate. Branch: `fix/p1-video-import-hotfix`.
All three fixes are delivered together. No preset, metadata policy, gallery design,
source mutation, backend, cloud download or MiniCC changes.

## Case A — confirmed

The old benign-subtype mask excluded `524288` / `0x80000`, so an ordinary
screen recording with just `resources=[video]` was rejected before staging.
Add this exact observed bit for video ONLY; unknown other bits still reject.
Existing explicit Live/slow-motion/Cinematic checks run first. All actual container,
track, profile, color, timeline and full-decode checks remain after eligibility.

Apple's current symbol documentation says runtime availability iOS 13.0:
https://developer.apple.com/documentation/photos/phassetmediasubtype/videoscreenrecording
The older observed value is documented at:
https://stackoverflow.com/questions/59046196/phasset-mediasubtype-value-is-524288-what-is-the-possible-media-types-for-this
Runtime availability is not proof the selected SDK declares the Swift symbol.
The Xcode 16.4/iOS SDK 18.5 compiler previously rejected `videoScreenRecording`.
The workflow now probes the ACTUAL Photos headers and records the declaration or
its absence. The implementation compiles with the narrow raw-bit shim on iOS 16;
it does not guess availability or enable all unknown subtypes.

## Case B — confirmed defects and limits

Old inspection used `asset.tracks` synchronously, without checking a load result.
Thus the old empty diagnostic did NOT prove a successfully loaded, video-less asset.
The staging file was named `source` without an extension. No device fixture proves
whether async loading, format identification, host interception or another error was
responsible for the specific LiveContainer report; do not claim that certainty.

New ordering:
1. Choose the primary/current PhotoKit resource using the unchanged resource policy.
2. Stream locally (network=false), wait for completion, synchronize and CLOSE handle.
3. Validate nonempty regular staged file; sniff its bytes; rename only the OWNED
   `source.pending` copy to `source.mov/mp4/jpg/heic`. Reject role/container mismatch.
4. Check file size/existence before loading. Explicitly await `asset.load(.tracks)`
   and the properties required for inspection/encoding. No `try?` or `[]` fallback.
5. Check the staged file still exists with the same size after loading. Classify
   actual tracks, retain all existing structural/content checks, encode from staged
   source, asynchronously inspect output and full-decode/compare as before.

Errors are separate: `P_RESOURCE_READ`, `P_STAGE_CLOSE`, `I_STAGE_*`,
`F_FILE_ACCESS/F_COORDINATE_READ/F_STAGE_WRITE`, `V_STAGE_FILE/V_STAGE_CHANGED`,
`V_TRACKS_LOAD` (THREW), `V_TRACKS_EMPTY` (successful load returned zero tracks),
`V_ASSET_PROPERTIES_LOAD`, and `V_NO_VIDEO` (nonempty loaded list, no video).
Snapshots include stage, byte count, safe extension, container brand, loaded track
count/state and native error domain/code chain. They NEVER include localized NSError
messages, userInfo, source names/paths, IDs, media payloads or GPS. Protection is
unknown/nil until actually loaded, not a default false masquerading as evidence.

Cancellation still waits for native streaming/encode work before job-owned cleanup.
Busy guards prevent release/cleanup while import/inspect/encode runs. Security scopes
are acquired at selection, retained while queued/staging, and balanced after staging;
encoding uses the owned copy. Folder-save scope is held through write/readback.

## Case C — confirmed presentation conflict, host cause unproven

The old confirmation action directly toggled `fileImporter` while the dialog was
dismissing, with two independent importers on the conditional content group.
Replace those routes with ONE stable, view-tree-attached native document presenter.
Keep the original Vietnamese wording and native action-sheet/system picker UX.
The same UIKit owner now presents and explicitly dismisses its OWN confirmation,
then opens the picker in that dismissal completion. Wait for actual
UIKit transition/dismiss completion (or view/window attachment/appearance), never a
timer. Do not dismiss unrelated sheets or inspect another app's root controller.
Input picks images/movies; output picks a folder. Selection/cancel resets only its own
request ID after actual dismissal so cancel/reopen and the next route work normally.
The receiver acquires security scopes before dismissing the picker. Actual UIKit
presentation rejection is reported, not silently treated as cancellation.

`F_CONFIRM_*` and `F_PICKER_PRESENTING/PRESENTED/SELECTED/CANCELLED/WAITING_MODAL/CONTEXT` record
only route and lifecycle stage. These distinguish an app presentation conflict from
a runtime restriction. No evidence currently attributes it specifically to LiveContainer.
The picker/OS provider itself can materialize cloud files: existing local confirmation
and ubiquitous-file rejection remain; the app never initiates downloads.

## Regression coverage and actual evidence

Added tests: exact subtype A plus unknown-bit negative; native NSError chain vs
successful-empty load; generated H.264/HEVC resource bytes through the SAME stream
completion/close/finalization helper, async inspect, encode and full output decode;
MP4 Files staging through output validation; JPEG/HEIC Files staging through compression;
missing/empty/role-mismatched staging and failed PhotoKit resource read; native UIKit
confirmation dismissal -> picker presentation, cancel/reopen twice and destination.
Existing VFR/AAC, metadata, safety and UI tests remain in the scheme.

No original Camera/screen-recording fixtures or LiveContainer runtime are available
here. Native generated fixtures and simulator picker presentation are not physical-device
acceptance or proof of a specific LiveContainer bug. A fresh filesystem stat is used after writing, because the first simulator regression
exposed NSURL resource-value size caching across a write. Immediate post-present UIKit
properties also proved too early for deciding presentation failure; completion/delegate
lifecycle events are used instead.
A live PhotoKit permission/resource
selection and real Files-provider tap remain DEVICE_PENDING. The native error test
injects a loader failure only to test error classification, never to fake media success.
Authoring host is Linux without Xcode. Actual CI test/build results and the EXACT tested
SHA are reported in the chat/PR, not guessed here. No code changes after a tested SHA
should be delivered as that tested artifact.

## Tuất build/delivery

Build this branch's final tested SHA, not main or the old compatibility artifact.
Xcode 16.4 / Swift 6.1.2 / iOS SDK 18.5, iOS minimum 16, existing shared LocalMedia scheme.
`bash scripts/build-unsigned.sh` produces unsigned arm64 IPA + SHA-256; workflow
`.github/workflows/ios-unsigned.yml` supports manual dispatch with the hotfix branch ref.
Verify actual IPA Payload, arm64, Info.plist minimum OS, source SHA and test evidence,
then deliver for iPhone testing. Coordinate CI/Bitrise as needed; no prolonged runner
queue waiting, merge, Latest release or signing secrets are requested here.

## iPhone 11 / iOS 18.7 / LiveContainer checklist

- A: screen recording 0x80000 with/without sound clears eligibility; unknown other
  subtype still rejects. Inspect -> encode -> full validation -> review/save a COPY.
- B: original failing Camera H.264/HEVC and screen recording: inspect both Photos and
  local Files. Record ONLY stage/code + safe structural diagnostic. Check byte count,
  selected resource role, inferred extension/brand, tracks_load state, native domains/
  codes and loaded roles. Do not send media, private filenames/paths or GPS.
- C: confirm local -> system browser appears; choose MOV/MP4 and JPEG/HEIC; cancel and
  reopen repeatedly, switch to folder save, dismiss/reopen and verify a new copy.
  Repeat with limited/denied access and in independent installation if possible.
- Verify source unchanged, no cloud-only download, orientations/A/V/timeline correct;
  cancel/background/recovery and insufficient-space cleanup still work.

Final status remains DEVICE_PENDING until the owner confirms on the actual device.
