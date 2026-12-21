protocol HubSegmentIdentifier: Hashable, RawRepresentable, CaseIterable, Sendable
where RawValue == String {
    var id: String { get }
    var label: String { get }
    var subtitle: String { get }
}

extension HubSegmentIdentifier {
    var id: String { rawValue }
}
