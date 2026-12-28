# User decision amendment — Camera/screen stabilization and iCloud retrieval

This is the user's explicit additional decision for LocalMedia. It supersedes the
conflicting rules in the uploaded LocalMedia_MASTER_DECISION.md and
LocalMedia_CODEX_MASTER_TASK.md, and historical P1 handoffs. The uploaded source
documents remain unchanged; this tracked amendment is the current implementation contract.

- Local-only describes analysis, compression and validation on the device. No upload,
  backend, external encoder, analytics or telemetry. Originals remain immutable.
- Read the selected Photos resource locally first. Only PHPhotosErrorDomain with
  PHPhotosError.Code.networkAccessRequired (3164 in SDK 18.5) offers an iCloud-original
  download. Other errors retain their actual native codes; they are not called iCloud errors.
- Download only that selected item after explicit consent. PhotoKit request has
  isNetworkAccessAllowed=true only for that authorized retry. Show progress; cancellation
  drains the native completion before cleanup. A failed transfer can be explicitly retried.
- Default Wi-Fi-only option: NWPathMonitor must report satisfied Wi-Fi, not expensive,
  before starting; cancel if a subsequent route fails that condition. PhotoKit exposes no
  per-resource allowsCellularAccess switch. There is an unavoidable route-notification
  race: this option cannot promise zero cellular bytes during an OS handover. The UI states
  the API limitation. There is no automatic retry on cellular. Strict zero-cellular use
  requires disabling cellular data for the host/app in iOS or disabling cellular globally.
- Thumbnails remain network=false. No library-wide prefetch. Export readback remains
  local-only; inability to verify a saved copy is EXPORTED_UNVERIFIED, never a second save.
- Privacy text: “Nén hoàn toàn trên thiết bị. Có thể tải bản gốc từ iCloud khi cần.”
- Ordinary Camera and screen recording videos have priority. Files selection issue is HOLD;
  no Files picker or security-scope behavior changes in this task.
- Essential date/offset, GPS, orientation, color and audiovisual integrity remain protected.
  Capture annotations (camera calibration, face/motion analysis) are best-effort. Identified
  timed orientation and ISO6709 location tracks are copied and read back, not discarded.
- DEVICE_PENDING until BOTH actual iPhone 11 / iOS 18.7 Camera and screen-recording clips
  compress and save successfully. Simulator tests and unsigned builds are not device acceptance.
