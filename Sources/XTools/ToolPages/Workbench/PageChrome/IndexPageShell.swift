import Foundation

enum IndexPageArrivalScrollerSuppressor {
    enum Visibility { case hidden, automatic }
    static let settleDelay: TimeInterval = ToolMotion.Duration.arrival + 0.15

    static func indicatorVisibility(entryGeneration: Int, settledGeneration: Int) -> Visibility {
        entryGeneration > 0 && settledGeneration == entryGeneration ? .automatic : .hidden
    }
}
