import Foundation

@MainActor
final class HubSegmentEntryHint: ObservableObject {
    struct Request: Equatable {
        let toolID: ToolID
        let segment: String
    }

    @Published var request: Request?
}
