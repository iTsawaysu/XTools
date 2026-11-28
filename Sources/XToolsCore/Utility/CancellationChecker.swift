import Foundation

/// 通用计算任务取消检查器。
/// 提供线程安全、轻量的阶段性取消断言，解耦特定领域的跨模块引用。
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
