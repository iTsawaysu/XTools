struct ToolPageKey: Hashable {
    enum Payload: Hashable {
        case tool(ToolID)
        case dashboard
        case emptySelection
    }

    let payload: Payload

    static func tool(_ id: ToolID) -> ToolPageKey {
        ToolPageKey(payload: .tool(id))
    }

    static let dashboard = ToolPageKey(payload: .dashboard)
    static let emptySelection = ToolPageKey(payload: .emptySelection)
}

@MainActor
final class ToolPageStageModel {
    static let parkedCapacity = 3

    private(set) var mounted: [ToolPageKey] = []
    private(set) var parked: Set<ToolPageKey> = []
    private(set) var displayed: ToolPageKey?

    private(set) var generation = 1

    private var displayOrder: [ToolPageKey] = []
    private(set) var pendingArrivals: Set<ToolPageKey> = []

    func isParked(_ key: ToolPageKey) -> Bool {
        parked.contains(key)
    }

    func swapImmediately(to key: ToolPageKey) {
        mounted = [key]
        parked = []
        pendingArrivals = []
        displayOrder = [key]
        displayed = key
        generation &+= 1
    }

    func depart(_ key: ToolPageKey) {
        guard key == displayed else { return }
        displayed = nil
        parked.insert(key)
        pendingArrivals.remove(key)
    }

    func arrive(_ key: ToolPageKey) {
        if !mounted.contains(key) {
            mounted.append(key)
        }
        parked.remove(key)
        pendingArrivals.insert(key)
        displayOrder.removeAll { $0 == key }
        displayOrder.append(key)
        displayed = key
        generation &+= 1
    }

    func finishArrival(_ key: ToolPageKey, generation: Int) {
        guard displayed == key, self.generation == generation,
              pendingArrivals.contains(key) else { return }
        pendingArrivals.remove(key)
    }

    func evictOverflow() {
        guard parked.count > Self.parkedCapacity else { return }
        while parked.count > Self.parkedCapacity,
              let victim = displayOrder.first(where: parked.contains) ?? parked.first {
            parked.remove(victim)
            pendingArrivals.remove(victim)
            mounted.removeAll { $0 == victim }
            displayOrder.removeAll { $0 == victim }
        }
    }
}
