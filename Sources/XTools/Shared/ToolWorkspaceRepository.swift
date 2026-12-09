import Combine
import Foundation

/// Only derived data that can be rebuilt from the retained workspace.
@MainActor
protocol ToolWorkspacePayloadEvicting: AnyObject {
    func evictHeavyPayloads()
}

@MainActor
struct ToolWorkspaceKey<Model: ObservableObject> {
    let toolID: ToolID
    let slot: String
    fileprivate let create: @MainActor (ToolPreferenceStore) -> Model

    init(
        toolID: ToolID,
        slot: String = "main",
        create: @escaping @MainActor (ToolPreferenceStore) -> Model
    ) {
        self.toolID = toolID
        self.slot = slot
        self.create = create
    }
}

@MainActor
final class ToolWorkspaceRepository: ObservableObject {
    private struct StorageKey: Hashable {
        let toolID: ToolID
        let slot: String
    }

    private let preferences: ToolPreferenceStore
    private var instances: [StorageKey: AnyObject] = [:]

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
    }

    convenience init(defaults: UserDefaults = .standard) {
        self.init(preferences: ToolPreferenceStore(defaults: defaults))
    }

    func model<Model: ObservableObject>(for key: ToolWorkspaceKey<Model>) -> Model {
        let storageKey = StorageKey(toolID: key.toolID, slot: key.slot)
        if let existing = instances[storageKey] {
            guard let model = existing as? Model else {
                preconditionFailure("Tool workspace key was reused with a different model type.")
            }
            return model
        }

        let model = key.create(preferences)
        instances[storageKey] = model
        return model
    }

    func evictHeavyPayloads(where canEvict: (ToolID) -> Bool) {
        for (key, object) in instances where canEvict(key.toolID) {
            (object as? ToolWorkspacePayloadEvicting)?.evictHeavyPayloads()
        }
    }
}
