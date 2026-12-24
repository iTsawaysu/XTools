import AppKit
import Foundation

enum FileInputPanelFailure: Error, Equatable, LocalizedError {
    case windowUnavailable
    case requestInProgress
    case invalidSelection

    var errorDescription: String? {
        switch self {
        case .windowUnavailable:
            return "暂时无法打开文件选择器。"
        case .requestInProgress:
            return "已有文件选择器正在打开。"
        case .invalidSelection:
            return "没有取得可用的文件。"
        }
    }

    static func diagnosticMessage(for error: any Error) -> String {
        if let failure = error as? FileInputPanelFailure,
           let message = failure.errorDescription {
            return message
        }
        return FileInputPanelFailure.windowUnavailable.errorDescription ?? "暂时无法打开文件选择器。"
    }
}

enum FilePanelSheetResult<Payload> {
    case selected(Payload)
    case cancelled
}

@MainActor
final class FilePanelSheetSession<Payload: Sendable> {
    let present: @MainActor (NSWindow, @escaping @MainActor (FilePanelSheetResult<Payload>) -> Void) -> Void
    let cancel: @MainActor () -> Void

    init(
        present: @escaping @MainActor (NSWindow, @escaping @MainActor (FilePanelSheetResult<Payload>) -> Void) -> Void,
        cancel: @escaping @MainActor () -> Void
    ) {
        self.present = present
        self.cancel = cancel
    }
}

@MainActor
final class FilePanelSheetRequestCore<Payload: Sendable> {
    private struct ActiveRequest {
        let id: UUID
        let continuation: CheckedContinuation<Result<Payload?, any Error>, Never>
    }

    private let acceptsPayload: @MainActor (Payload) -> Bool
    private weak var owningWindow: NSWindow?
    private var activeRequest: ActiveRequest?
    private var activeSession: FilePanelSheetSession<Payload>?

    init(acceptsPayload: @escaping @MainActor (Payload) -> Bool) {
        self.acceptsPayload = acceptsPayload
    }

    func attach(to window: NSWindow) {
        guard owningWindow !== window else { return }
        cancelActiveRequest()
        owningWindow = window
    }

    func detach(from window: NSWindow) {
        guard owningWindow === window else { return }
        cancelActiveRequest()
        owningWindow = nil
    }

    func present(_ prepare: @MainActor () -> FilePanelSheetSession<Payload>) async throws -> Payload? {
        try Task.checkCancellation()
        guard activeRequest == nil else {
            throw FileInputPanelFailure.requestInProgress
        }
        guard let owningWindow else {
            throw FileInputPanelFailure.windowUnavailable
        }

        let session = prepare()
        let requestID = UUID()

        return try await withTaskCancellationHandler {
            let outcome = await withCheckedContinuation { continuation in
                activeRequest = ActiveRequest(id: requestID, continuation: continuation)
                activeSession = session
                session.present(owningWindow) { [weak self] result in
                    self?.finishRequest(id: requestID, result: result)
                }

                if Task.isCancelled {
                    cancelActiveRequest(id: requestID)
                }
            }
            try Task.checkCancellation()
            return try outcome.get()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelActiveRequest(id: requestID)
            }
        }
    }

    private func finishRequest(id: UUID, result: FilePanelSheetResult<Payload>) {
        guard let request = takeActiveRequest(id: id) else { return }
        activeSession = nil

        switch result {
        case .selected(let payload):
            guard acceptsPayload(payload) else {
                request.continuation.resume(returning: .failure(FileInputPanelFailure.invalidSelection))
                return
            }
            request.continuation.resume(returning: .success(payload))
        case .cancelled:
            request.continuation.resume(returning: .success(nil))
        }
    }

    private func cancelActiveRequest(id: UUID? = nil) {
        guard let request = activeRequest,
              id == nil || request.id == id else {
            return
        }

        activeRequest = nil
        activeSession?.cancel()
        activeSession = nil
        request.continuation.resume(returning: .failure(CancellationError()))
    }

    private func takeActiveRequest(id: UUID) -> ActiveRequest? {
        guard let request = activeRequest, request.id == id else { return nil }
        activeRequest = nil
        return request
    }
}

@MainActor
protocol FilePanelWindowAttaching: AnyObject {
    func attach(to window: NSWindow)
    func detach(from window: NSWindow)
}

@MainActor
final class FilePanelWindowView<PanelCoordinator: FilePanelWindowAttaching>: NSView {
    private var panelCoordinator: PanelCoordinator
    private weak var observedWindow: NSWindow?

    init(coordinator: PanelCoordinator) {
        panelCoordinator = coordinator
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportWindowChange()
    }

    func updateCoordinator(_ coordinator: PanelCoordinator) {
        guard panelCoordinator !== coordinator else { return }
        detach()
        panelCoordinator = coordinator
        reportWindowChange()
    }

    func detach() {
        if let observedWindow {
            panelCoordinator.detach(from: observedWindow)
        }
        observedWindow = nil
    }

    private func reportWindowChange() {
        let nextWindow = window
        guard observedWindow !== nextWindow else { return }

        if let observedWindow {
            panelCoordinator.detach(from: observedWindow)
        }
        observedWindow = nextWindow
        if let nextWindow {
            panelCoordinator.attach(to: nextWindow)
        }
    }
}
