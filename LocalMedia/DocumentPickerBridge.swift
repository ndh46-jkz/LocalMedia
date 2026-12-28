import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import UIKit

struct DocumentPickerRequest: Identifiable, Equatable {
    enum Kind: Equatable, Sendable { case input, destination }
    let id = UUID()
    let kind: Kind
}

/// Owns the native local confirmation and both Files routes. No timer or competing SwiftUI importer.
struct DocumentPickerBridge: UIViewControllerRepresentable {
    static let confirmationTitle = "Xác nhận tệp đang có sẵn trên máy"
    @Binding var request: DocumentPickerRequest?
    let onSelection: (DocumentPickerRequest.Kind, [URL]) -> Void
    let onFailure: (CompatibilityIssue) -> Void
    func makeCoordinator() -> Driver { Driver() }
    func makeUIViewController(context: Context) -> Host {
        let host = Host(); host.driver = context.coordinator; context.coordinator.host = host
        return host
    }
    func updateUIViewController(_ controller: Host, context: Context) {
        let driver = context.coordinator
        driver.onSelection = onSelection; driver.onFailure = onFailure
        driver.onFinish = { id in if request?.id == id { request = nil } }
        driver.request = request; driver.drain()
    }
    final class Host: UIViewController {
        weak var driver: Driver?
        override func loadView() {
            let attached = AttachedView(); attached.becameAttached = { [weak self] in self?.driver?.drain() }; view = attached
        }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); driver?.drain() }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); driver?.drain() }
    }
    final class AttachedView: UIView {
        var becameAttached: (() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { becameAttached?() } }
    }
    @MainActor final class Driver: NSObject, UIDocumentPickerDelegate {
        weak var host: UIViewController?
        var request: DocumentPickerRequest?
        var onSelection: ((DocumentPickerRequest.Kind, [URL]) -> Void)?
        var onFailure: ((CompatibilityIssue) -> Void)?
        var onFinish: ((UUID) -> Void)?
        var onPresented: (() -> Void)?
        var onConfirmationPresented: (() -> Void)?
        private(set) var active: UIDocumentPickerViewController?
        private(set) var confirmation: UIAlertController?
        private var activeRequest: DocumentPickerRequest?
        private var confirmationRequest: DocumentPickerRequest?
        private var confirmedID: UUID?
        private var waiting = false
        private var finishingID: UUID?
        private var lastEvent: String?
        private var pickerWasPresented = false
        private var confirmationWasPresented = false

        func drain() {
            // A previously presented controller detached after a real lifecycle event can be recovered
            // even if a host omits a cancel delegate callback. Never infer failure immediately after present().
            if let picker = active, pickerWasPresented, finishingID == nil,
               picker.presentingViewController == nil, !picker.isBeingPresented, !picker.isBeingDismissed,
               picker.viewIfLoaded?.window == nil, let own = activeRequest {
                finishPicker(picker, request: own, code: "F_PICKER_CANCELLED"); return
            }
            if let alert = confirmation, confirmationWasPresented, !waiting,
               alert.presentingViewController == nil, !alert.isBeingPresented, !alert.isBeingDismissed,
               alert.viewIfLoaded?.window == nil, let own = confirmationRequest {
                confirmation = nil; confirmationRequest = nil; confirmationWasPresented = false
                finishRequest(own); return
            }
            guard let request, active == nil, confirmation == nil, !waiting, let host,
                  host.viewIfLoaded?.window != nil else { return }
            var presenter = host
            while let parent = presenter.parent { presenter = parent }
            if let shown = presenter.presentedViewController {
                if let transition = shown.transitionCoordinator ?? presenter.transitionCoordinator {
                    waiting = true
                    if transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.waiting = false; self?.drain() }) { return }
                    waiting = false
                }
                record("F_PICKER_WAITING_MODAL", request)
                return // Never dismiss unrelated UI. Appearance/layout callbacks resume when it is gone.
            }
            if let transition = presenter.transitionCoordinator {
                waiting = true
                if transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.waiting = false; self?.drain() }) { return }
                waiting = false
            }
            guard presenter.viewIfLoaded?.window != nil else {
                fail(request, code: "F_PICKER_CONTEXT", reason: "Controller trình bày Tệp chưa gắn vào cửa sổ đang hiển thị.")
                return
            }
            if request.kind == .input && confirmedID != request.id { presentConfirmation(request, from: presenter); return }
            let types: [UTType] = request.kind == .input ? [.image, .movie] : [.folder]
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
            picker.allowsMultipleSelection = request.kind == .input; picker.delegate = self
            active = picker; activeRequest = request
            record("F_PICKER_PRESENTING", request)
            presenter.present(picker, animated: true) { [weak self] in
                guard let self, self.active === picker else { return }
                self.pickerWasPresented = true
                self.record("F_PICKER_PRESENTED", request); self.onPresented?()
            }
            // A nil presentingViewController immediately after present() is not proof of failure.
            // Actual completion above, delegate dismissal and subsequent lifecycle events are the evidence.
        }
        private func presentConfirmation(_ request: DocumentPickerRequest, from presenter: UIViewController) {
            let alert = UIAlertController(title: DocumentPickerBridge.confirmationTitle,
                message: "Chỉ chọn tệp trong Trên iPhone của tôi hoặc đã tải hoàn toàn về máy. Tránh tệp chỉ nằm trên iCloud.", preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "Tôi xác nhận tệp ở trên máy", style: .default) { [weak self] _ in self?.confirmInput() })
            alert.addAction(UIAlertAction(title: "Hủy", style: .cancel) { [weak self] _ in self?.dismissConfirmation(accepted: false) })
            alert.popoverPresentationController?.sourceView = presenter.view
            alert.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY, width: 1, height: 1)
            confirmation = alert; confirmationRequest = request
            record("F_CONFIRM_PRESENTING", request)
            presenter.present(alert, animated: true) { [weak self] in
                self?.confirmationWasPresented = true
                self?.record("F_CONFIRM_PRESENTED", request); self?.onConfirmationPresented?()
            }
        }
        func confirmInput() { dismissConfirmation(accepted: true) }
        private func dismissConfirmation(accepted: Bool) {
            guard let alert = confirmation, let own = confirmationRequest, !waiting else { return }
            waiting = true
            let complete = { [weak self] in
                guard let self else { return }
                self.confirmation = nil; self.confirmationRequest = nil; self.confirmationWasPresented = false; self.waiting = false
                self.record("F_CONFIRM_DISMISSED", own)
                if accepted { self.confirmedID = own.id; self.drain() }
                else { self.finishRequest(own) }
            }
            if alert.presentingViewController != nil { alert.dismiss(animated: true, completion: complete) }
            else { complete() }
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard active === controller, let own = activeRequest else { return }
            onSelection?(own.kind, urls) // Receiver acquires scopes BEFORE dismissal.
            finishPicker(controller, request: own, code: "F_PICKER_SELECTED")
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard active === controller, let own = activeRequest else { return }
            finishPicker(controller, request: own, code: "F_PICKER_CANCELLED")
        }
        private func finishPicker(_ picker: UIDocumentPickerViewController, request: DocumentPickerRequest, code: String) {
            guard finishingID != request.id else { return }; finishingID = request.id
            record(code, request)
            let complete = { [weak self] in
                guard let self, self.active === picker else { return }
                self.active = nil; self.activeRequest = nil; self.finishingID = nil; self.pickerWasPresented = false
                self.finishRequest(request)
            }
            if picker.presentingViewController != nil { picker.dismiss(animated: true, completion: complete) }
            else { complete() }
        }
        private func finishRequest(_ request: DocumentPickerRequest) {
            confirmedID = nil
            if self.request?.id == request.id { self.request = nil }
            onFinish?(request.id); drain()
        }
        private func fail(_ request: DocumentPickerRequest, code: String, reason: String) {
            onFailure?(ImportDiagnostics.issue(code, stage: "picker.presentation", reason: reason)); finishRequest(request)
        }
        private func record(_ code: String, _ request: DocumentPickerRequest) {
            let event = request.id.uuidString + code
            guard lastEvent != event else { return }; lastEvent = event
            var facts = StructureDiagnostic(); facts.stage = "picker.presentation"
            facts.notes = [request.kind == .input ? "route.input" : "route.destination"]
            StructureLog.shared.record(code, facts)
        }
    }
}
