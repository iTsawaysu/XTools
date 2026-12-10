import Foundation

struct IndexEphemeralActionFeedbackState: Equatable {
    static let holdDuration: Duration = .milliseconds(1_200)

    private(set) var isPresented = false
    private(set) var generation = 0

    mutating func trigger() {
        generation &+= 1
        isPresented = true
    }

    @discardableResult
    mutating func finish(generation: Int) -> Bool {
        guard isPresented, generation == self.generation else { return false }
        isPresented = false
        return true
    }
}

/// 每个控件单独持有截止任务，重复触发重新计时，卸载即取消。
@MainActor
final class IndexEphemeralActionFeedbackExpiry {
    private var task: Task<Void, Never>?

    func start(generation: Int, finish: @escaping (Int) -> Void) {
        cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: IndexEphemeralActionFeedbackState.holdDuration)
            guard !Task.isCancelled else { return }
            finish(generation)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}
