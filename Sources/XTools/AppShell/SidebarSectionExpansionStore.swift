import Foundation

@MainActor
final class SidebarSectionExpansionStore: PersistentDisclosureExpansionStore {
    static let storageKey = "tools.sidebar.collapsedSections.v1"

    init(defaults: UserDefaults = .standard) {
        super.init(storageKey: Self.storageKey, defaults: defaults)
    }
}
