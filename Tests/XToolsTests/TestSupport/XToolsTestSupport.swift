import AppKit
import Foundation
import Testing

public struct TestTimeoutError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String = "Timed out waiting for condition") {
        self.message = message
    }
    public var description: String { message }
}

/// 轮询等待条件成立（默认 10ms 间隔）。
///
/// 超时上限为 60 秒而非更短：并行全量测试与真实窗口套件并发运行时，
/// 协作线程池会被饿死（实测机器 load 30+ 时条件满足可能远晚于 20 秒），
/// 过短上限会把环境拥塞误报为测试失败。上限仍是有限值——真死锁或
/// 行为回归依然会在超时后失败，只是不再对慢机器产生假红。
@MainActor
func waitUntil(
    timeout: Duration = .seconds(60),
    interval: Duration = .milliseconds(10),
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        if clock.now >= deadline {
            throw TestTimeoutError()
        }
        try await Task.sleep(for: interval)
    }
}

/// 同 waitUntil，但超时以 `#expect(condition())` 记录失败而非抛错。
/// 上限 60 秒的原因见 waitUntil 的文档注释。
@MainActor
func waitUntilAssert(
    timeout: Duration = .seconds(60),
    condition: @escaping @MainActor () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition(), clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}

actor TestKeyedAsyncGate<Key: Hashable & Sendable, Value: Sendable> {
    private var continuations: [Key: [CheckedContinuation<Value, Never>]] = [:]
    private var requestCounts: [Key: Int] = [:]

    func awaitGate(_ key: Key) async -> Value {
        requestCounts[key, default: 0] += 1
        return await withCheckedContinuation { continuation in
            continuations[key, default: []].append(continuation)
        }
    }

    func execute(_ key: Key) async -> Value {
        await awaitGate(key)
    }

    func wait(for key: Key) async -> Value {
        await awaitGate(key)
    }

    func waitForRequest(_ key: Key, timeout: Duration = .seconds(20)) async {
        await waitForRequestCount(1, key: key, timeout: timeout)
    }

    func waitForRequest(digitCount: Key, timeout: Duration = .seconds(20)) async {
        await waitForRequestCount(1, key: digitCount, timeout: timeout)
    }

    func waitForRequestCount(_ expected: Int, key: Key, timeout: Duration = .seconds(20)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while requestCounts[key, default: 0] < expected, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if requestCounts[key, default: 0] < expected {
            Issue.record("Timed out waiting for request count \(expected) with key: \(key)")
        }
    }

    func waitForRequestCount(_ expected: Int, digitCount: Key, timeout: Duration = .seconds(20)) async {
        await waitForRequestCount(expected, key: digitCount, timeout: timeout)
    }

    func resume(_ key: Key, with value: Value) {
        let pending = continuations.removeValue(forKey: key) ?? []
        for continuation in pending {
            continuation.resume(returning: value)
        }
    }

    func resume(for key: Key, with value: Value) {
        resume(key, with: value)
    }

    func resume(digitCount: Key, with value: Value) {
        resume(digitCount, with: value)
    }

    func resumeFirst(_ key: Key, with value: Value) {
        guard var pending = continuations[key], !pending.isEmpty else { return }
        let continuation = pending.removeFirst()
        continuations[key] = pending
        continuation.resume(returning: value)
    }

    func resumeFirst(digitCount: Key, with value: Value) {
        resumeFirst(digitCount, with: value)
    }
}

actor TestAsyncSignal {
    private var isSignalled = false

    func signal() {
        guard !isSignalled else { return }
        isSignalled = true
    }

    func wait() async {
        if !(await wait(timeout: .seconds(20))) {
            Issue.record("Timed out waiting for signal")
        }
    }

    func wait(timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !isSignalled {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func isSignalledSnapshot() -> Bool {
        isSignalled
    }
}

final class TestLockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    init(initialValue: Int = 0) {
        self._count = initialValue
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            _count += 1
            return _count
        }
    }

    func incrementAndRead() -> Int {
        increment()
    }

    var count: Int {
        get {
            lock.withLock { _count }
        }
        set {
            lock.withLock { _count = newValue }
        }
    }

    var value: Int {
        count
    }
}

private struct MissingPackageRootError: Error {}

func sourcePackageRoot() throws -> URL {
    let fileManager = FileManager.default
    var current = URL(fileURLWithPath: fileManager.currentDirectoryPath)

    while true {
        let packageFile = current.appendingPathComponent("Package.swift").path
        let sourceDirectory = current.appendingPathComponent("Sources/XTools").path
        if fileManager.fileExists(atPath: packageFile),
           fileManager.fileExists(atPath: sourceDirectory) {
            return current
        }

        let parent = current.deletingLastPathComponent()
        if parent.path == current.path {
            throw MissingPackageRootError()
        }
        current = parent
    }
}

@MainActor
extension NSWindow {
    /// 遍历窗口实际报告的辅助功能节点，避免把隐藏标记当作读屏结果。
    func exposesToAccessibility(_ target: NSView) -> Bool {
        func contains(_ node: NSObject) -> Bool {
            // AppKit 的文本输入框可能由对应的 NSCell 作为 AXTextField 出现在窗口树中。
            if node === target || node === (target as? NSControl)?.cell { return true }
            let children = (node as AnyObject).accessibilityChildren?() ?? []
            return children.compactMap { $0 as? NSObject }.contains { contains($0) }
        }
        return contains(self)
    }
}
