import Foundation

struct CancellationChecker: Sendable {
    private let shouldCancel: (@Sendable () -> Bool)?

    init(shouldCancel: (@Sendable () -> Bool)? = nil) {
        self.shouldCancel = shouldCancel
    }

    static let disabled = CancellationChecker()

    func check() throws {
        if shouldCancel?() == true {
            throw CancellationError()
        }
    }
}
