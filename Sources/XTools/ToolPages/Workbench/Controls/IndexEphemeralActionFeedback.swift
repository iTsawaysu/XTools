import Foundation
import SwiftUI

struct IndexEphemeralActionFeedbackState: Equatable {
    static let holdDuration: Duration = .milliseconds(1_200)

    private(set) var isPresented = false
    private(set) var generation = 0

    mutating func trigger() {
        generation &+= 1
        isPresented = true
    }

    @discardableResult
    mutating func finish(generation: Int) -> Bool {
        guard isPresented, generation == self.generation else { return false }
        isPresented = false
        return true
    }
}

@MainActor
struct IndexEphemeralActionFeedbackExpiry: ViewModifier {
    @Binding var feedback: IndexEphemeralActionFeedbackState

    func body(content: Content) -> some View {
        content
            .task(id: feedback.generation) {
                let generation = feedback.generation
                guard feedback.isPresented else { return }

                do {
                    try await Task.sleep(for: IndexEphemeralActionFeedbackState.holdDuration)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                feedback.finish(generation: generation)
            }
    }
}
