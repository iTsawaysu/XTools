import Foundation

@MainActor
final class HubSegmentEntryHint: ObservableModel {
    let objectWillChange = ChangeSignal()
    struct Request: Equatable {
        let toolID: ToolID
        let segment: String
    }

    @ObservedState var request: Request?
}
