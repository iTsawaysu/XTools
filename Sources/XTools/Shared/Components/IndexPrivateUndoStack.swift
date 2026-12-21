import Foundation

@MainActor
final class IndexPrivateUndoStack {
    let manager = UndoManager()

    func configureLevels(_ levels: Int?) {
        manager.levelsOfUndo = levels.map { max(1, $0) } ?? 0
    }
}
