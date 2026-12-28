import SwiftUI
import ImageIO
@preconcurrency import AVFoundation
@preconcurrency import Photos

enum PendingSource { case file(URL), photo(PhotoChoice) }

@MainActor final class Coordinator: ObservableObject {
    @Published var stage = "Chọn ảnh hoặc video có sẵn trên máy"
    @Published var phase: UIStagePhase = .idle
    @Published var friendlyError: FriendlyError?
    @Published var busy = false
    @Published var result: MediaResult?
    @Published var planText = ""
    @Published var planSummary: PlanSummary?
    @Published var source: URL?
    @Published var sourceDescription: String?
    @Published var photos = [PhotoChoice]()
    @Published var pending = [PendingSource]()
    @Published var warningAcknowledged = false
    @Published var exportAttempted = false
    @Published var preset: Preset = .balanced {
        didSet { if let source { CompressionPreferences.shared.setPreset(preset, video: StagedMediaKind.isVideoURL(source)) } }
    }
    @Published var hint: ContentHint = CompressionPreferences.shared.lastVideoHint() {
        didSet { CompressionPreferences.shared.setVideoHint(hint) }
    }
    @Published var imageOutputFormat: ImageOutputFormat = CompressionPreferences.shared.lastImageFormat() {
        didSet { CompressionPreferences.shared.setImageFormat(imageOutputFormat) }
    }
    @Published var activePresetUsed: Preset?
    @Published var activeHintUsed: ContentHint?
    @Published var lastSavedMessage: String?
    @Published var photosSaveSummary: String?
    @Published var cloudChoice: PhotoChoice?
    @Published var downloadWiFiOnly = UserDefaults.standard.object(forKey: "download.wifiOnly") as? Bool ?? true { didSet { UserDefaults.standard.set(downloadWiFiOnly, forKey: "download.wifiOnly") } }
    @Published var downloadProgress: Double?
    @Published var replacementCopies: [VerifiedPhotoCopy] = []

    let storage: JobStorage
    var dir: URL?
    var sourceBase = "LocalMedia"
    var choice: PhotoChoice?
    var stop = StopFlag()
    private var inputScopes: [URL: [ScopedURLLease]] = [:]

    init() {
        storage = JobStorage()
        if let recovered = storage.recover() {
            stage = recovered
            friendlyError = ErrorPresenter.map(recovered)
            phase = .savedUnverified
        }
    }

    var canRetryOnCurrentSource: Bool {
        !busy && source != nil && dir != nil && !exportAttempted
    }

    func resetError() {
        friendlyError = nil
        if source == nil && result == nil && !busy {
            phase = .idle
            stage = "Chọn ảnh hoặc video có sẵn trên máy"
        }
    }

    func enqueueFiles(_ urls: [URL]) {
        guard pending.count + urls.count <= SelectionPolicy.maxQueueCount else { enqueue(urls.map { .file($0) }); return }
        for url in urls { inputScopes[url, default: []].append(ScopedURLLease(url)) }
        enqueue(urls.map { .file($0) })
    }
    var queuedPhotoCount: Int {
        pending.reduce(0) { count, item in
            if case .photo = item { return count + 1 }
            return count
        }
    }
    /// Moves only Photos items from the manual queue to automatic batch, deduplicating and
    /// revalidating current PhotoKit access. Files items remain untouched on HOLD with their leases.
    func extractQueuedPhotoIDsForBatch() -> (photoIDs: [String], keptFilesCount: Int) {
        var rawPhotoIDs: [String] = []
        var keptFiles: [PendingSource] = []
        var seen = Set<String>()
        for item in pending {
            switch item {
            case .photo(let choice):
                if seen.insert(choice.id).inserted { rawPhotoIDs.append(choice.id) }
            case .file:
                keptFiles.append(item)
            }
        }
        pending = keptFiles
        guard !rawPhotoIDs.isEmpty else { return ([], keptFiles.count) }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: rawPhotoIDs, options: nil)
        var granted = Set<String>()
        fetch.enumerateObjects { asset, _, _ in
            if asset.mediaType == .image || asset.mediaType == .video {
                granted.insert(asset.localIdentifier)
            }
        }
        friendlyError = nil
        return (rawPhotoIDs.filter { granted.contains($0) }, keptFiles.count)
    }
    func clearPendingSelection() {
        pending = []
        inputScopes.removeAll() // Lease deinit balances each successful startAccessing call.
    }
    private func takeScope(_ url: URL) -> ScopedURLLease {
        if var held = inputScopes[url], !held.isEmpty {
            let lease = held.removeFirst()
            inputScopes[url] = held.isEmpty ? nil : held
            return lease
        }
        return ScopedURLLease(url)
    }
    func enqueue(_ items: [PendingSource]) {
        guard !items.isEmpty else { return }
        guard pending.count + items.count <= SelectionPolicy.maxQueueCount else {
            let msg = "Queue is limited to 20 pending items; choose fewer."
            stage = msg
            friendlyError = ErrorPresenter.map(msg)
            return
        }
        pending += items
        friendlyError = nil
        lastSavedMessage = nil
        if !busy && cloudChoice == nil && source == nil { next() }
    }

    func next() {
        guard !busy, cloudChoice == nil, source == nil, !pending.isEmpty else { return }
        switch pending.removeFirst() {
        case .file(let url): importFile(url)
        case .photo(let item): importPhoto(item)
        }
    }

    func cancel() {
        guard phase != .saving else { stage = "Đang chờ Ảnh hoàn tất; có thể hủy trong hộp thoại iOS."; return }
        stop.cancel()
        stage = "Đang dừng an toàn…"
    }

    func background() {
        if busy && stage != "Finishing save…" && phase != .saving {
            cancel()
        }
    }

    func release() {
        guard !busy else { return }
        if let dir { try? storage.clean(dir) }
        cloudChoice = nil
        downloadProgress = nil
        dir = nil
        source = nil
        sourceDescription = nil
        choice = nil
        result = nil
        planText = ""
        planSummary = nil
        activePresetUsed = nil
        activeHintUsed = nil
        warningAcknowledged = false
        exportAttempted = false
        photosSaveSummary = nil
        friendlyError = nil
        if lastSavedMessage == nil {
            phase = .idle
            stage = "Chọn ảnh hoặc video có sẵn trên máy"
        }
    }

    func begin() throws -> URL {
        guard !busy, source == nil else { throw MediaFailure.invalid("Finish or close the current item first") }
        guard ProcessInfo.processInfo.thermalState != .serious && ProcessInfo.processInfo.thermalState != .critical else {
            throw MediaFailure.invalid("Device is too warm. Wait before starting another job.")
        }
        let job = try storage.make()
        dir = job
        stop = StopFlag()
        busy = true
        friendlyError = nil
        lastSavedMessage = nil
        UIApplication.shared.isIdleTimerDisabled = true
        return job
    }

    func idle() {
        busy = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func importFile(_ url: URL) {
        let lease = takeScope(url)
        do {
            let job = try begin(), flag = stop
            sourceBase = ExportName.base(url.lastPathComponent)
            phase = .staging
            stage = "Đang tạo bản tạm chỉ đọc từ Tệp…"
            Task {
                defer { lease.finish() }
                do {
                    let staged = try await Task.detached { try FilesAdapter.stage(url, dir: job, stop: flag, scopeAlreadyHeld: lease.acquired) }.value
                    source = staged
                    preset = CompressionPreferences.shared.lastPreset(video: StagedMediaKind.isVideoURL(staged))
                    sourceDescription = sourceBase
                    if let item = choice, CompressionIndex.shared.record(for: item.asset)?.preset != nil { sourceDescription = (sourceDescription ?? "") + " · Đã nén LocalMedia; cân nhắc khi nén lại" }
                    phase = .readyToCompress
                    stage = "Đã sẵn sàng. Chọn mức nén rồi bấm Bắt đầu nén."
                } catch {
                    handleFailure(error, job: job, clearSource: true)
                }
                idle()
            }
        } catch {
            lease.finish()
            handleFailure(error, job: nil, clearSource: false)
        }
    }

    func dismissCloudChoice() { cloudChoice = nil; resetError() }
    func confirmCloudDownload() {
        guard !busy, let item = cloudChoice else { return }
        cloudChoice = nil
        importPhoto(item, consent: PhotoDownloadConsent(wifiOnly: downloadWiFiOnly))
    }
    func importPhoto(_ item: PhotoChoice, consent: PhotoDownloadConsent? = nil, allowAutoCloudRetry: Bool = true) {
        guard PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject != nil else {
            let msg = "Không còn đọc được mục đã chọn trong Ảnh; kiểm tra quyền truy cập."
            stage = msg
            friendlyError = ErrorPresenter.map(msg)
            phase = .failed
            return
        }
        do {
            let job = try begin(), flag = stop
            sourceBase = ExportName.base(PHAssetResource.assetResources(for: item.asset).first?.originalFilename ?? "LocalMedia")
            choice = item
            phase = .staging
            downloadProgress = consent == nil ? nil : 0
            stage = consent == nil ? "Đang đọc tài nguyên cục bộ từ Ảnh…" : "Đang tải bản gốc đã chọn từ iCloud…"
            Task {
                var shouldAutoDownload = false
                do {
                    let staged = try await Task.detached { [weak self] in
                        try PhotosAdapter.stage(item, dir: job, stop: flag, consent: consent, progress: { [weak self] value in
                            Task { @MainActor [weak self] in
                                guard let self, self.dir == job, self.busy, self.phase == .staging, self.downloadProgress != nil, consent != nil else { return }
                                self.downloadProgress = value
                                self.stage = "Đang tải bản gốc đã chọn: \(Int(value * 100))%"
                            }
                        })
                    }.value
                    source = staged
                    preset = CompressionPreferences.shared.lastPreset(video: StagedMediaKind.isVideoURL(staged))
                    let marker = await CompressionMarker.read(staged)
                    CompressionIndex.shared.update(id: item.id, bytes: try StagingFile.currentSize(staged), modified: item.asset.modificationDate, preset: marker)
                    let mediaLabel = item.asset.mediaType == .video ? "Video" : "Ảnh"
                    let dim = UIFormat.dimensions(width: item.asset.pixelWidth, height: item.asset.pixelHeight)
                    if item.asset.mediaType == .video {
                        sourceDescription = "\(mediaLabel) · \(dim) · \(UIFormat.duration(item.asset.duration))"
                    } else {
                        sourceDescription = "\(mediaLabel) · \(dim)"
                    }
                    if let item = choice, CompressionIndex.shared.record(for: item.asset)?.preset != nil { sourceDescription = (sourceDescription ?? "") + " · Đã nén LocalMedia; cân nhắc khi nén lại" }
                    phase = .readyToCompress
                    stage = "Đã sẵn sàng. Chọn mức nén rồi bấm Bắt đầu nén."
                } catch {
                    handleFailure(error, job: job, clearSource: true)
                    if consent == nil && PhotoCloudPolicy.requiresDownload(error) {
                        if allowAutoCloudRetry && CompressionPreferences.shared.cloudAutoDownload() {
                            friendlyError = nil
                            shouldAutoDownload = true
                        } else {
                            cloudChoice = item
                            friendlyError = nil
                            stage = "Bản gốc đã chọn cần được tải từ iCloud. Chờ bạn xác nhận."
                        }
                    }
                    if consent != nil && (error as? MediaFailure) == nil { cloudChoice = item }
                }
                downloadProgress = nil
                idle()
                if shouldAutoDownload {
                    importPhoto(item, consent: PhotoDownloadConsent(wifiOnly: downloadWiFiOnly), allowAutoCloudRetry: false)
                }
            }
        } catch {
            handleFailure(error, job: nil, clearSource: false)
        }
    }

    func previewPlan() {
        guard !busy, let source else { return }
        let preset = preset, hint = hint, imageFormat = imageOutputFormat, flag = stop
        busy = true
        phase = .inspecting
        friendlyError = nil
        stage = "Đang kiểm tra tệp và tính kế hoạch nén…"
        Task {
            do {
                let (text, summary) = try await Task.detached { () -> (String, PlanSummary) in
                    if !StagedMediaKind.isVideoURL(source) {
                        let image = try ImageEngine.inspect(source)
                        let targetName = ImageEngine.formatName(try ImageEngine.outputType(image, format: imageFormat))
                        let text = "\(preset.rawValue): \(image.width)×\(image.height), \(targetName), lossy quality setting \(preset.quality). Original orientation/profile retained. Actual savings measured after encoding."
                        let summary = PlanSummary(
                            title: "\(preset.displayNameVI) · \(UIFormat.dimensions(width: image.width, height: image.height))",
                            subtitle: "Đầu ra \(targetName), giữ kích thước, hướng xoay và profile màu. Nén có mất dữ liệu.",
                            estimatedBytes: nil,
                            requestedBitrate: nil,
                            isVideo: false
                        )
                        return (text, summary)
                    }
                    let video = try await VideoEngine.inspect(source, stop: flag)
                    let plan = try Planner.video(video.facts, preset: preset, hint: hint)
                    let text = "\(preset.rawValue): \(video.facts.width)×\(video.facts.height), original FPS/VFR, HEVC \(plan.bitrate) bit/s, estimated \(ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file)). \(plan.explanation)"
                    let summary = PlanSummary(
                        title: "\(preset.displayNameVI) · \(UIFormat.dimensions(width: video.facts.width, height: video.facts.height))",
                        subtitle: "HEVC, giữ độ phân giải & FPS/VFR gốc, giữ âm thanh AAC. Ước tính: \(UIFormat.bytes(plan.estimatedBytes)).",
                        estimatedBytes: plan.estimatedBytes,
                        requestedBitrate: plan.bitrate,
                        isVideo: true
                    )
                    return (text, summary)
                }.value
                planText = text
                planSummary = summary
                phase = .readyToCompress
                stage = "Kế hoạch đã sẵn sàng."
            } catch {
                planText = ""
                planSummary = nil
                if let issue = error as? CompatibilityIssue { StructureLog.shared.record(issue.code, issue.facts) }
                friendlyError = ErrorPresenter.map(error.localizedDescription)
                phase = .failed
                stage = error.localizedDescription
            }
            idle()
        }
    }

    /// Single-button flow: runs inspect -> plan -> encode inside the existing P1 state machine.
    func startCompression() {
        guard !busy, let source, let dir, result == nil else { return }
        guard ProcessInfo.processInfo.thermalState != .serious && ProcessInfo.processInfo.thermalState != .critical else {
            let msg = "Device is too warm. Wait before starting another job."
            stage = msg
            friendlyError = ErrorPresenter.map(msg)
            phase = .failed
            return
        }
        busy = true
        stop = StopFlag()
        friendlyError = nil
        UIApplication.shared.isIdleTimerDisabled = true
        let flag = stop, chosenPreset = preset, chosenHint = hint, storage = storage, imageFormat = imageOutputFormat
        let threshold = CompressionPreferences.shared.threshold(preset)
        let started = Date()
        phase = .inspecting
        stage = "Đang kiểm tra, lập kế hoạch và nén…"
        Task {
            do {
                let (encoded, summary, text) = try await Task.detached { () -> (MediaResult, PlanSummary, String) in
                    try flag.check()
                    let planSummary: PlanSummary
                    let planText: String
                    let isImage: Bool
                    let videoInfo: VideoInfo?
                    let videoPlan: Plan?
                    if !StagedMediaKind.isVideoURL(source) {
                        let image = try ImageEngine.inspect(source)
                        let targetName = ImageEngine.formatName(try ImageEngine.outputType(image, format: imageFormat))
                        isImage = true
                        videoInfo = nil
                        videoPlan = nil
                        planText = "\(chosenPreset.rawValue): \(image.width)×\(image.height), \(targetName), lossy quality setting \(chosenPreset.quality). Original orientation/profile retained. Actual savings measured after encoding."
                        planSummary = PlanSummary(
                            title: "\(chosenPreset.displayNameVI) · \(UIFormat.dimensions(width: image.width, height: image.height))",
                            subtitle: "Đầu ra \(targetName), giữ kích thước, hướng xoay và profile màu. Nén có mất dữ liệu.",
                            estimatedBytes: nil,
                            requestedBitrate: nil,
                            isVideo: false
                        )
                    } else {
                        let info = try await VideoEngine.inspect(source, stop: flag)
                        let plan = try Planner.video(info.facts, preset: chosenPreset, hint: chosenHint)
                        isImage = false
                        videoInfo = info
                        videoPlan = plan
                        planText = "\(chosenPreset.rawValue): \(info.facts.width)×\(info.facts.height), original FPS/VFR, HEVC \(plan.bitrate) bit/s, estimated \(ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file)). \(plan.explanation)"
                        planSummary = PlanSummary(
                            title: "\(chosenPreset.displayNameVI) · \(UIFormat.dimensions(width: info.facts.width, height: info.facts.height))",
                            subtitle: "HEVC, giữ độ phân giải & FPS/VFR gốc, giữ âm thanh AAC. Ước tính: \(UIFormat.bytes(plan.estimatedBytes)).",
                            estimatedBytes: plan.estimatedBytes,
                            requestedBitrate: plan.bitrate,
                            isVideo: true
                        )
                    }

                    try storage.state(dir, "encoding")
                    let output = try await CompressionJob.run(source: source, dir: dir, preset: chosenPreset, threshold: threshold, hint: chosenHint, format: imageFormat, stop: flag, videoInfo: videoInfo, videoPlan: videoPlan)
                    try storage.state(dir, "ready")
                    return (output, planSummary, planText)
                }.value

                planSummary = summary
                planText = text
                activePresetUsed = chosenPreset
                activeHintUsed = chosenHint
                result = encoded
                warningAcknowledged = false
                phase = .resultReady
                Diagnostics.append(
                    DiagnosticRecord(
                        sourceBytes: encoded.sourceBytes,
                        outputBytes: encoded.outputBytes,
                        stats: encoded.stats,
                        elapsedSeconds: Date().timeIntervalSince(started),
                        thermal: ProcessInfo.processInfo.thermalState.rawValue,
                        metadataWarnings: encoded.fields.filter { $0.state == .unsupported || $0.state == .unverified }.count
                    )
                )
                stage = encoded.hasSavings
                    ? "Nén hoàn tất. Kiểm tra bản nén và cảnh báo metadata trước khi lưu."
                    : "NO_SAVINGS: Nên giữ bản gốc vì mức giảm chưa đạt ngưỡng tối thiểu (5% và 4 KB)."
            } catch {
                handleFailure(error, job: dir, clearSource: true)
            }
            idle()
        }
    }

    /// Validates that a staged result output is an owned `ready.*` regular file inside a job
    /// directory whose `journal.json` passes ownership checks and is strictly in state `"ready"`.
    static func verifiedReadyOutputForRetry(result: MediaResult, dir: URL, storage: JobStorage) -> URL? {
        guard storage.isOwnedPath(dir),
              let expectedID = UUID(uuidString: dir.lastPathComponent) else { return nil }
        let journalURL = dir.appendingPathComponent("journal.json")
        guard let jVals = try? journalURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
              jVals.isSymbolicLink != true,
              jVals.isRegularFile == true,
              let jSize = jVals.fileSize, jSize <= 65536,
              let jData = try? Data(contentsOf: journalURL),
              let journal = try? JSONDecoder().decode(Journal.self, from: jData),
              journal.version == 1,
              journal.id == expectedID,
              journal.state == "ready" else { return nil }

        let output = result.output
        let dirStd = dir.standardizedFileURL
        guard output.deletingLastPathComponent().standardizedFileURL == dirStd,
              output.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == dirStd,
              output.standardizedFileURL != result.source.standardizedFileURL,
              output.lastPathComponent.hasPrefix("ready."),
              let outVals = try? output.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
              outVals.isSymbolicLink != true,
              outVals.isRegularFile == true else { return nil }
        return output
    }

    /// Safely re-encodes the already staged source with a different preset/hint.
    /// Fails closed if ownership/journal checks or old output removal fail.
    /// Blocked after any export attempt to preserve the one-attempt-per-job invariant.
    func retryCompression(preset newPreset: Preset, hint newHint: ContentHint) {
        guard canRetryOnCurrentSource, let dir else { return }
        if let existing = result {
            guard let validatedOutput = Self.verifiedReadyOutputForRetry(result: existing, dir: dir, storage: storage) else {
                let msg = "Retry refused: staged output ownership or journal validation failed. Close this item and select again."
                stage = msg
                friendlyError = ErrorPresenter.map(msg)
                return
            }
            do {
                try FileManager.default.removeItem(at: validatedOutput)
            } catch {
                let msg = "Retry refused: could not remove previous unexported output safely. Close this item and select again."
                stage = msg
                friendlyError = ErrorPresenter.map(msg)
                return
            }
        }
        result = nil
        planText = ""
        planSummary = nil
        warningAcknowledged = false
        preset = newPreset
        hint = newHint
        startCompression()
    }

    func encode() {
        guard !busy, let source, let dir, !planText.isEmpty else { return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let flag = stop, preset = preset, hint = hint, storage = storage, imageFormat = imageOutputFormat
        let threshold = CompressionPreferences.shared.threshold(preset)
        let started = Date()
        phase = .encoding
        friendlyError = nil
        stage = "Đang nén, giải mã kiểm chứng và đọc lại metadata…"
        Task {
            do {
                let encoded = try await Task.detached {
                    try storage.state(dir, "encoding")
                    let result = try await CompressionJob.run(source: source, dir: dir, preset: preset, threshold: threshold, hint: hint, format: imageFormat, stop: flag)
                    try storage.state(dir, "ready")
                    return result
                }.value
                result = encoded
                activePresetUsed = preset
                activeHintUsed = hint
                phase = .resultReady
                Diagnostics.append(
                    DiagnosticRecord(
                        sourceBytes: encoded.sourceBytes,
                        outputBytes: encoded.outputBytes,
                        stats: encoded.stats,
                        elapsedSeconds: Date().timeIntervalSince(started),
                        thermal: ProcessInfo.processInfo.thermalState.rawValue,
                        metadataWarnings: encoded.fields.filter { $0.state == .unsupported || $0.state == .unverified }.count
                    )
                )
                stage = encoded.hasSavings
                    ? "Nén hoàn tất. Kiểm tra bản nén và cảnh báo metadata trước khi lưu."
                    : "NO_SAVINGS: Nên giữ bản gốc vì mức giảm chưa đạt ngưỡng tối thiểu (5% và 4 KB)."
            } catch {
                handleFailure(error, job: dir, clearSource: true)
            }
            idle()
        }
    }

    private func showDeletionProgress() {
        guard UIApplication.shared.applicationState == .active else { stop.cancel(); return }
        phase = .saving; stage = "Đang chờ iOS xác nhận xóa bản gốc…"
    }
    func replaceSavedCopies() {
        guard !busy, !replacementCopies.isEmpty else { return }
        let copies = replacementCopies
        replacementCopies = [] // Consume consent once, even if native completion becomes uncertain.
        busy = true; phase = .inspecting; stage = "Đang xác minh lại các bản đã lưu…"
        stop = StopFlag(); let flag = stop
        Task {
            lastSavedMessage = await PhotosAdapter.replace(copies, storage: storage, stop: flag, willDelete: { [weak self] in
                await self?.showDeletionProgress()
            })
            idle(); phase = .savedVerified
        }
    }
    func savePhotos(replacing: Bool = false) {
        guard !busy, !exportAttempted, let result, result.hasSavings, let dir,
              !replacing || (choice != nil && result.meetsThreshold),
              warningAcknowledged || !result.requiresWarningAcknowledgment else { return }
        busy = true; exportAttempted = true; phase = .saving; friendlyError = nil
        stage = "Đang lưu bản nén vào Ảnh…"
        Task {
            do {
                let outcome = try await PhotosAdapter.save(result, original: choice, dir: dir, storage: storage, basename: sourceBase)
                stage = outcome.message; photosSaveSummary = outcome.message
                if outcome.verified {
                    if let id = outcome.destinationID, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
                        CompressionIndex.shared.update(id: id, bytes: result.outputBytes, modified: asset.modificationDate, preset: result.usedPreset)
                    }
                    if replacing, let copy = outcome.copy {
                        replacementCopies.removeAll { $0.sourceID == copy.sourceID }
                        phase = .inspecting; stage = "Đang xác minh lại trước khi thay thế…"
                        stop = StopFlag(); let flag = stop
                        lastSavedMessage = await PhotosAdapter.replace([copy], storage: storage, stop: flag, willDelete: { [weak self] in
                            await self?.showDeletionProgress()
                        })
                    } else {
                        lastSavedMessage = "Đã lưu và xác minh bản sao trong Ảnh."
                        if let copy = outcome.copy {
                            replacementCopies.removeAll { $0.sourceID == copy.sourceID }
                            if replacementCopies.count < SelectionPolicy.maxQueueCount { replacementCopies.append(copy) }
                        }
                    }
                    idle(); phase = .savedVerified; release()
                } else {
                    idle(); phase = .savedUnverified
                    friendlyError = ErrorPresenter.map(stage)
                }
            } catch {
                stage = "EXPORT_UNKNOWN/FAILED: Chưa xác nhận lưu thành công. Không xóa bản gốc; kiểm tra Ảnh trước khi thử lại."
                friendlyError = ErrorPresenter.map(stage); phase = .savedUnverified; idle()
            }
        }
    }

    func saveFiles(_ folder: URL) {
        guard !busy, !exportAttempted, let result, result.hasSavings, let dir,
              warningAcknowledged || !result.requiresWarningAcknowledgment else { return }
        let lease = ScopedURLLease(folder)
        busy = true
        exportAttempted = true
        phase = .saving
        friendlyError = nil
        stage = "Finishing save…"
        let storage = storage, basename = sourceBase
        Task {
            defer { lease.finish() }
            do {
                try storage.state(dir, "exporting")
                stage = try await Task.detached { try FilesAdapter.save(result.output, folder: folder, stop: StopFlag(), basename: basename, scopeAlreadyHeld: lease.acquired) }.value
                try storage.state(dir, "verified")
            } catch {
                stage = "EXPORT_UNKNOWN/FAILED: check destination before retrying. A partial new copy may remain."
            }
            idle()
            if stage.hasPrefix("EXPORTED_VERIFIED") {
                lastSavedMessage = "Đã lưu bản sao mới vào Tệp và kiểm chứng SHA-256 thành công."
                phase = .savedVerified
                release()
            } else {
                friendlyError = ErrorPresenter.map(stage)
                phase = .savedUnverified
            }
        }
    }

    private func handleFailure(_ error: Error, job: URL?, clearSource: Bool) {
        if let issue = error as? CompatibilityIssue { StructureLog.shared.record(issue.code, issue.facts) }
        let raw = error.localizedDescription
        stage = raw
        if let failure = error as? MediaFailure, case .cancelled = failure {
            phase = .cancelled
        } else {
            phase = .failed
        }
        friendlyError = ErrorPresenter.map(raw)
        if let job { try? storage.clean(job) }
        if clearSource {
            self.dir = nil
            self.source = nil
            self.sourceDescription = nil
            self.choice = nil
            self.result = nil
            self.planText = ""
            self.planSummary = nil
            self.activePresetUsed = nil
            self.activeHintUsed = nil
        }
    }
}
