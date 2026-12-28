import SwiftUI
import ImageIO
@preconcurrency import AVFoundation

@MainActor final class Coordinator: ObservableObject {
    @Published var stage = "Choose confirmed local media"
    @Published var busy = false
    @Published var result: MediaResult?
    @Published var planText = ""
    @Published var source: URL?
    @Published var photos = [PhotoChoice]()
    @Published var warningAcknowledged = false
    @Published var exportAttempted = false
    @Published var preset: Preset = .balanced
    @Published var hint: ContentHint = .auto
    let storage: JobStorage
    var dir: URL?
    var choice: PhotoChoice?
    var stop = StopFlag()
    init() {
        do { storage = try JobStorage() }
        catch { fatalError("LocalMedia cannot create private job storage") }
        stage = storage.recover() ?? stage
    }
    func cancel() { stop.cancel(); stage = "Stopping safely…" }
    func background() { if busy && stage != "Finishing save…" { cancel() } }
    func release() {
        guard !busy else { return }
        if let dir { try? storage.clean(dir) }
        dir = nil; source = nil; choice = nil; result = nil; planText = ""; warningAcknowledged = false; exportAttempted = false
    }
    func begin() throws -> URL {
        guard !busy, source == nil else { throw MediaFailure.invalid("Finish or close the current item first") }
        guard ProcessInfo.processInfo.thermalState != .serious && ProcessInfo.processInfo.thermalState != .critical else { throw MediaFailure.invalid("Device is too warm. Wait before starting another job.") }
        let job = try storage.make(); dir = job; stop = StopFlag(); busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        return job
    }
    func idle() { busy = false; UIApplication.shared.isIdleTimerDisabled = false }
    func importFile(_ url: URL) {
        do {
            let job = try begin(), flag = stop
            stage = "Staging read-only local source…"
            Task {
                do { source = try await Task.detached { try FilesAdapter.stage(url, dir: job, stop: flag) }.value; stage = "Source staged. Review the plan before encoding." }
                catch { stage = error.localizedDescription; try? storage.clean(job); dir = nil }
                idle()
            }
        } catch { stage = error.localizedDescription }
    }
    func importPhoto(_ item: PhotoChoice) {
        do {
            let job = try begin(), flag = stop
            choice = item; stage = "Reading local Photos resource…"
            Task {
                do { source = try await Task.detached { try PhotosAdapter.stage(item, dir: job, stop: flag) }.value; stage = "Source staged. Review the plan before encoding." }
                catch { stage = error.localizedDescription; try? storage.clean(job); dir = nil; choice = nil }
                idle()
            }
        } catch { stage = error.localizedDescription }
    }
    func previewPlan() {
        guard !busy, let source else { return }
        let preset = preset, hint = hint
        busy = true
        Task {
            do {
                planText = try await Task.detached {
                    if let src = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetType(src) != nil {
                        let image = try ImageEngine.inspect(source)
                        return "\(preset.rawValue): \(image.width)×\(image.height), same format, lossy quality setting \(preset.quality). Original orientation/profile retained. Actual savings measured after encoding."
                    }
                    let video = try VideoEngine.inspect(source)
                    let plan = try Planner.video(video.facts, preset: preset, hint: hint)
                    return "\(preset.rawValue): \(video.facts.width)×\(video.facts.height), original FPS/VFR, HEVC \(plan.bitrate) bit/s, estimated \(ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file)). \(plan.explanation)"
                }.value
                stage = "Plan ready. Preserve is also lossy; Extreme can visibly degrade detail."
            } catch { planText = ""; stage = error.localizedDescription }
            idle()
        }
    }
    func encode() {
        guard !busy, let source, let dir, !planText.isEmpty else { return }
        busy = true; UIApplication.shared.isIdleTimerDisabled = true
        let flag = stop, preset = preset, hint = hint, storage = storage
        stage = "Encoding, then full decode and metadata readback…"
        Task {
            do {
                result = try await Task.detached {
                    try storage.state(dir, "encoding")
                    let before = try JobStorage.hash(source, stop: flag)
                    let result: MediaResult
                    if CGImageSourceCreateWithURL(source as CFURL, nil) != nil {
                        result = try ImageEngine.run(source: source, dir: dir, preset: preset, stop: flag)
                    } else {
                        let info = try VideoEngine.inspect(source)
                        let plan = try Planner.video(info.facts, preset: preset, hint: hint)
                        result = try VideoEngine.run(source: source, dir: dir, info: info, plan: plan, stop: flag)
                    }
                    guard try JobStorage.hash(source, stop: flag) == before else { throw MediaFailure.invalid("Source immutability validation failed") }
                    try storage.state(dir, "ready")
                    return result
                }.value
                stage = result?.hasSavings == true ? "Compression complete. Review output and metadata warnings." : "NO_SAVINGS: keep the original. You may explicitly save a validated copy."
            } catch {
                stage = error.localizedDescription
                try? storage.clean(dir); self.dir = nil; self.source = nil; self.choice = nil
            }
            idle()
        }
    }
    func savePhotos() {
        guard !busy, !exportAttempted, warningAcknowledged, let result, let dir else { return }
        busy = true; exportAttempted = true; stage = "Finishing save…"
        Task {
            do { stage = try await PhotosAdapter.save(result, original: choice, dir: dir, storage: storage) }
            catch { stage = "EXPORT_UNKNOWN/FAILED: check Photos before retrying; commit may be uncertain." }
            idle()
        }
    }
    func saveFiles(_ folder: URL) {
        guard !busy, !exportAttempted, warningAcknowledged, let result, let dir else { return }
        busy = true; exportAttempted = true; stage = "Finishing save…"
        let storage = storage
        Task {
            do {
                try storage.state(dir, "exporting")
                stage = try await Task.detached { try FilesAdapter.save(result.output, folder: folder, stop: StopFlag()) }.value
                try storage.state(dir, "verified")
            } catch { stage = "EXPORT_UNKNOWN/FAILED: check destination before retrying. A partial new copy may remain." }
            idle()
        }
    }
}
