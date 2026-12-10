import Foundation

/// 切页时延后启用外层滚动指示器，避免首帧滚动条闪烁。
enum IndexPageArrivalScrollerSuppressor {
    enum Visibility { case hidden, automatic }
    static let settleDelay: TimeInterval = ToolMotion.Duration.arrival + 0.15

    static func indicatorVisibility(entryGeneration: Int, settledGeneration: Int) -> Visibility {
        entryGeneration > 0 && settledGeneration == entryGeneration ? .automatic : .hidden
    }
}
