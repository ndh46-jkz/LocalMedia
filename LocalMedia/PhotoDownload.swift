import Foundation
@preconcurrency import Photos
@preconcurrency import Network

struct PhotoDownloadConsent: Sendable {
    let wifiOnly: Bool
}
enum PhotoCloudPolicy {
    static func requiresDownload(_ error: Error) -> Bool {
        guard let issue = error as? CompatibilityIssue, issue.code == "P_RESOURCE_READ" else { return false }
        return issue.facts.nativeErrors?.contains { $0.domain == PHPhotosErrorDomain && $0.code == PHPhotosError.Code.networkAccessRequired.rawValue } == true
    }
    static func wifiAllowed(satisfied: Bool, wifi: Bool, expensive: Bool) -> Bool { satisfied && wifi && !expensive }
}
/// PhotoKit has no per-request cellular prohibition. Gate the request on Wi-Fi and cancel
/// immediately when the observed route ceases to qualify; never silently resume on cellular.
final class PhotoWiFiGuard: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock(), first = DispatchSemaphore(value: 0)
    private var initialized = false, allowed = false, invalidated = false
    private var cancelRequest: PhotoResourceCopy.Cancel?
    init(stop: StopFlag) throws {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            lock.lock()
            allowed = PhotoCloudPolicy.wifiAllowed(satisfied: path.status == .satisfied, wifi: path.usesInterfaceType(.wifi), expensive: path.isExpensive)
            if initialized && !allowed { invalidated = true }
            let callback = (!allowed || invalidated) ? cancelRequest : nil
            if !initialized { initialized = true; first.signal() }
            lock.unlock()
            callback?()
        }
        monitor.start(queue: DispatchQueue(label: "LocalMedia.selected-download-route"))
        let deadline = Date().addingTimeInterval(10)
        while first.wait(timeout: .now() + 0.1) == .timedOut {
            do { try stop.check() } catch { monitor.cancel(); throw error }
            if Date() > deadline { monitor.cancel(); throw Self.failure() }
        }
        do { try check() } catch { monitor.cancel(); throw error }
    }
    deinit { monitor.cancel() }
    func attach(_ cancel: @escaping PhotoResourceCopy.Cancel) {
        lock.lock(); cancelRequest = cancel; let reject = !allowed || invalidated; lock.unlock()
        if reject { cancel() }
    }
    func check() throws {
        lock.lock(); let valid = allowed && !invalidated; lock.unlock()
        if !valid { throw Self.failure() }
    }
    private static func failure() -> CompatibilityIssue {
        ImportDiagnostics.issue("P_WIFI_REQUIRED", stage: "photos.download_route", reason: "Đã dừng tải: cần Wi-Fi không tính phí. Kết nối Wi-Fi rồi xác nhận lại; không tự tiếp tục qua dữ liệu di động.")
    }
}
