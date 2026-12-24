import AppKit
import Combine

struct InputDebounce {
    private let interval: Duration
    private var previous: ContinuousClock.Instant?

    init(_ interval: Duration) {
        self.interval = interval
    }

    mutating func delay(at now: ContinuousClock.Instant = .now) -> Duration {
        defer { previous = now }
        guard let previous, now - previous < interval else { return .zero }
        return interval
    }
}

@MainActor
final class IndexDebouncer: ObservableObject {
    static let keystrokeDebounce: Duration = .milliseconds(200)

    private var task: Task<Void, Never>?

    func schedule(_ delay: Duration = IndexDebouncer.keystrokeDebounce, _ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}
