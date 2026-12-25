import Foundation
import os

/// Zero-Combine, zero-generic-metadata synchronous observation layer for XTools UI models.
/// Replaces `Combine.framework` (`ObservableObject`, `@ObservedState`, `ObservationToken`) with
/// a single non-generic `ChangeSignal` class + value-type `ObservedStream` combinators.

final class ObservationToken: Hashable, @unchecked Sendable {
    private let action = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    init(_ onCancel: @escaping @Sendable () -> Void) {
        action.withLock { $0 = onCancel }
    }

    static func combined(_ tokens: [ObservationToken]) -> ObservationToken {
        ObservationToken {
            for token in tokens {
                token.cancel()
            }
        }
    }

    func cancel() {
        let pending = action.withLock { state -> (@Sendable () -> Void)? in
            defer { state = nil }
            return state
        }
        pending?()
    }

    deinit {
        cancel()
    }

    func store(in set: inout Set<ObservationToken>) {
        set.insert(self)
    }

    static func == (lhs: ObservationToken, rhs: ObservationToken) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

@MainActor
protocol ObservableModel: AnyObject {
    var objectWillChange: ChangeSignal { get }
}

@MainActor
final class ChangeSignal {
    private struct Storage: @unchecked Sendable {
        var nextID: UInt64 = 0
        var handlers: [(id: UInt64, handler: @MainActor () -> Void)] = []
    }

    private let storage = OSAllocatedUnfairLock(initialState: Storage())

    nonisolated init() {}

    func send() {
        let snapshot = storage.withLock { $0.handlers }
        for entry in snapshot {
            entry.handler()
        }
    }

    @discardableResult
    func sink(_ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        let id = storage.withLock { state -> UInt64 in
            state.nextID &+= 1
            let assigned = state.nextID
            state.handlers.append((assigned, handler))
            return assigned
        }
        let box = storage
        return ObservationToken {
            box.withLock { state in
                state.handlers.removeAll { $0.id == id }
            }
        }
    }

    func merge(with other: ChangeSignal) -> VoidSignal {
        VoidSignal { handler in
            let t1 = self.sink(handler)
            let t2 = other.sink(handler)
            return .combined([t1, t2])
        }
    }

    func receiveOnMain() -> VoidSignal {
        VoidSignal { handler in
            let alive = OSAllocatedUnfairLock(initialState: true)
            let upstream = self.sink {
                RunLoop.main.perform(inModes: [.common]) {
                    guard alive.withLock({ $0 }) else { return }
                    MainActor.assumeIsolated { handler() }
                }
            }
            return ObservationToken {
                alive.withLock { $0 = false }
                upstream.cancel()
            }
        }
    }

    func coalescedOnMain() -> VoidSignal {
        VoidSignal { handler in
            let state = OSAllocatedUnfairLock(initialState: (alive: true, pending: false))
            let upstream = self.sink {
                let shouldSchedule = state.withLock { s -> Bool in
                    guard s.alive, !s.pending else { return false }
                    s.pending = true
                    return true
                }
                guard shouldSchedule else { return }
                RunLoop.main.perform(inModes: [.common]) {
                    let shouldRun = state.withLock { s -> Bool in
                        s.pending = false
                        return s.alive
                    }
                    guard shouldRun else { return }
                    MainActor.assumeIsolated { handler() }
                }
            }
            return ObservationToken {
                state.withLock { $0.alive = false; $0.pending = false }
                upstream.cancel()
            }
        }
    }
}

@MainActor
struct VoidSignal {
    private let _subscribe: @MainActor (@escaping @MainActor () -> Void) -> ObservationToken

    init(_ subscribe: @escaping @MainActor (@escaping @MainActor () -> Void) -> ObservationToken) {
        self._subscribe = subscribe
    }

    @discardableResult
    func sink(_ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        _subscribe(handler)
    }

    func merge(with other: ChangeSignal) -> VoidSignal {
        let upstream = self
        return VoidSignal { handler in
            let t1 = upstream.sink(handler)
            let t2 = other.sink(handler)
            return .combined([t1, t2])
        }
    }

    func receiveOnMain() -> VoidSignal {
        let upstream = self
        return VoidSignal { handler in
            let alive = OSAllocatedUnfairLock(initialState: true)
            let token = upstream.sink {
                RunLoop.main.perform(inModes: [.common]) {
                    guard alive.withLock({ $0 }) else { return }
                    MainActor.assumeIsolated { handler() }
                }
            }
            return ObservationToken {
                alive.withLock { $0 = false }
                token.cancel()
            }
        }
    }

    func coalescedOnMain() -> VoidSignal {
        let upstream = self
        return VoidSignal { handler in
            let state = OSAllocatedUnfairLock(initialState: (alive: true, pending: false))
            let token = upstream.sink {
                let shouldSchedule = state.withLock { s -> Bool in
                    guard s.alive, !s.pending else { return false }
                    s.pending = true
                    return true
                }
                guard shouldSchedule else { return }
                RunLoop.main.perform(inModes: [.common]) {
                    let shouldRun = state.withLock { s -> Bool in
                        s.pending = false
                        return s.alive
                    }
                    guard shouldRun else { return }
                    MainActor.assumeIsolated { handler() }
                }
            }
            return ObservationToken {
                state.withLock { $0.alive = false; $0.pending = false }
                token.cancel()
            }
        }
    }
}

@MainActor
struct ObservedStream<Output> {
    private let _subscribe: @MainActor (@escaping @MainActor (Output) -> Void) -> ObservationToken

    init(subscribe: @escaping @MainActor (@escaping @MainActor (Output) -> Void) -> ObservationToken) {
        self._subscribe = subscribe
    }

    @discardableResult
    func sink(_ handler: @escaping @MainActor (Output) -> Void) -> ObservationToken {
        _subscribe(handler)
    }

    func map<T>(_ transform: @escaping @MainActor (Output) -> T) -> ObservedStream<T> {
        let upstream = self
        return ObservedStream<T> { handler in
            upstream.sink { value in
                handler(transform(value))
            }
        }
    }

    func map<T>(_ keyPath: KeyPath<Output, T>) -> ObservedStream<T> {
        map { $0[keyPath: keyPath] }
    }

    func compactMap<T>(_ transform: @escaping @MainActor (Output) -> T?) -> ObservedStream<T> {
        let upstream = self
        return ObservedStream<T> { handler in
            upstream.sink { value in
                if let mapped = transform(value) {
                    handler(mapped)
                }
            }
        }
    }

    func dropFirst(_ count: Int = 1) -> ObservedStream<Output> {
        let upstream = self
        return ObservedStream<Output> { handler in
            var remaining = max(0, count)
            return upstream.sink { value in
                if remaining > 0 {
                    remaining -= 1
                    return
                }
                handler(value)
            }
        }
    }

    func combineLatest<B>(_ b: ObservedStream<B>) -> ObservedStream<(Output, B)> {
        let a = self
        return ObservedStream<(Output, B)> { handler in
            var latestA: Output?
            var latestB: B?
            let tA = a.sink { val in
                latestA = val
                if let lb = latestB {
                    handler((val, lb))
                }
            }
            let tB = b.sink { val in
                latestB = val
                if let la = latestA {
                    handler((la, val))
                }
            }
            return .combined([tA, tB])
        }
    }

    func combineLatest<B, C>(
        _ b: ObservedStream<B>,
        _ c: ObservedStream<C>
    ) -> ObservedStream<(Output, B, C)> {
        let a = self
        return ObservedStream<(Output, B, C)> { handler in
            var latestA: Output?
            var latestB: B?
            var latestC: C?
            let tA = a.sink { val in
                latestA = val
                if let lb = latestB, let lc = latestC {
                    handler((val, lb, lc))
                }
            }
            let tB = b.sink { val in
                latestB = val
                if let la = latestA, let lc = latestC {
                    handler((la, val, lc))
                }
            }
            let tC = c.sink { val in
                latestC = val
                if let la = latestA, let lb = latestB {
                    handler((la, lb, val))
                }
            }
            return .combined([tA, tB, tC])
        }
    }

    func combineLatest<B, C, D>(
        _ b: ObservedStream<B>,
        _ c: ObservedStream<C>,
        _ d: ObservedStream<D>
    ) -> ObservedStream<(Output, B, C, D)> {
        let a = self
        return ObservedStream<(Output, B, C, D)> { handler in
            var latestA: Output?
            var latestB: B?
            var latestC: C?
            var latestD: D?
            let tA = a.sink { val in
                latestA = val
                if let lb = latestB, let lc = latestC, let ld = latestD {
                    handler((val, lb, lc, ld))
                }
            }
            let tB = b.sink { val in
                latestB = val
                if let la = latestA, let lc = latestC, let ld = latestD {
                    handler((la, val, lc, ld))
                }
            }
            let tC = c.sink { val in
                latestC = val
                if let la = latestA, let lb = latestB, let ld = latestD {
                    handler((la, lb, val, ld))
                }
            }
            let tD = d.sink { val in
                latestD = val
                if let la = latestA, let lb = latestB, let lc = latestC {
                    handler((la, lb, lc, val))
                }
            }
            return .combined([tA, tB, tC, tD])
        }
    }
}

extension ObservedStream where Output: Equatable {
    func removeDuplicates() -> ObservedStream<Output> {
        let upstream = self
        return ObservedStream<Output> { handler in
            var hasLast = false
            var last: Output?
            return upstream.sink { value in
                if hasLast, let prev = last, prev == value {
                    return
                }
                hasLast = true
                last = value
                handler(value)
            }
        }
    }
}

@MainActor
@propertyWrapper
struct ObservedState<Value> {
    private var storage: Value
    private let signal = ChangeSignal()

    init(wrappedValue: Value) {
        self.storage = wrappedValue
    }

    @available(*, unavailable, message: "@ObservedState can only be used on classes conforming to ObservableModel")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    var projectedValue: ObservedStream<Value> {
        get { fatalError() }
    }

    static subscript<EnclosingSelf: ObservableModel>(
        _enclosingInstance instance: EnclosingSelf,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Self>
    ) -> Value {
        get {
            instance[keyPath: storageKeyPath].storage
        }
        set {
            instance.objectWillChange.send()
            instance[keyPath: storageKeyPath].storage = newValue
            instance[keyPath: storageKeyPath].signal.send()
        }
    }

    static subscript<EnclosingSelf: ObservableModel>(
        _enclosingInstance instance: EnclosingSelf,
        projected projectedKeyPath: KeyPath<EnclosingSelf, ObservedStream<Value>>,
        storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Self>
    ) -> ObservedStream<Value> {
        get {
            let sig = instance[keyPath: storageKeyPath].signal
            return ObservedStream { [weak instance] handler in
                guard let instance else { return ObservationToken {} }
                handler(instance[keyPath: storageKeyPath].storage)
                return sig.sink { [weak instance] in
                    guard let instance else { return }
                    handler(instance[keyPath: storageKeyPath].storage)
                }
            }
        }
    }
}

extension NotificationCenter {
    @MainActor
    func observe(
        _ name: Notification.Name,
        object: AnyObject? = nil,
        onMain: Bool = false,
        _ handler: @escaping @MainActor (Notification) -> Void
    ) -> XTools.ObservationToken {
        let alive = OSAllocatedUnfairLock(initialState: true)
        nonisolated(unsafe) let observer = addObserver(forName: name, object: object, queue: nil) { notification in
            guard alive.withLock({ $0 }) else { return }
            nonisolated(unsafe) let note = notification
            if onMain {
                RunLoop.main.perform(inModes: [.common]) {
                    guard alive.withLock({ $0 }) else { return }
                    MainActor.assumeIsolated { handler(note) }
                }
            } else if Thread.isMainThread {
                MainActor.assumeIsolated { handler(note) }
            } else {
                DispatchQueue.main.async {
                    guard alive.withLock({ $0 }) else { return }
                    MainActor.assumeIsolated { handler(note) }
                }
            }
        }
        let center = self
        return XTools.ObservationToken {
            alive.withLock { $0 = false }
            center.removeObserver(observer)
        }
    }
}

enum MainTimer {
    @MainActor
    static func every(_ interval: TimeInterval, _ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        let alive = OSAllocatedUnfairLock(initialState: true)
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            guard alive.withLock({ $0 }) else { return }
            MainActor.assumeIsolated { handler() }
        }
        RunLoop.main.add(timer, forMode: .common)
        nonisolated(unsafe) let box = timer
        return ObservationToken {
            alive.withLock { $0 = false }
            if Thread.isMainThread {
                box.invalidate()
            } else {
                DispatchQueue.main.async {
                    box.invalidate()
                }
            }
        }
    }
}
