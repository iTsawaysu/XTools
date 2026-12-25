import AppKit

struct ToolToastMessage: Identifiable, Equatable {
    typealias Tone = ToolFeedbackTone

    let id = UUID()
    let text: String
    var tone: Tone = .success

    var accessibilityLabel: String {
        "\(tone.accessibilityPrefix)：\(text)"
    }
}

@MainActor
protocol ToolAccessibilityAnnouncing {
    func announceStatus(_ text: String)
}

@MainActor
struct ToolAccessibilityAnnouncer: ToolAccessibilityAnnouncing {
    func announceStatus(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
    }
}

@MainActor
final class ToolToastCenter: ObservableModel {
    let objectWillChange = ChangeSignal()
    static let maxVisibleMessages = 4

    @ObservedState private(set) var messages: [ToolToastMessage] = []

    private let announcer: any ToolAccessibilityAnnouncing
    private var dismissTasks: [UUID: Task<Void, Never>] = [:]
    private var remainingDurations: [UUID: TimeInterval] = [:]
    private var startedAt: [UUID: Date] = [:]
    private var pausedIDs: Set<UUID> = []

    init(announcer: any ToolAccessibilityAnnouncing = ToolAccessibilityAnnouncer()) {
        self.announcer = announcer
    }

    func show(_ text: String, tone: ToolToastMessage.Tone = .success) {
        if let duplicate = messages.first(where: { $0.text == text && $0.tone == tone }) {
            if pausedIDs.contains(duplicate.id) {
                remainingDurations[duplicate.id] = tone.defaultToastDuration
                return
            }
            cleanupMessage(duplicate.id)
            scheduleDismissal(for: duplicate.id, after: tone.defaultToastDuration)
            return
        }

        let message = ToolToastMessage(text: text, tone: tone)
        var current = messages
        current.append(message)
        while current.count > Self.maxVisibleMessages { cleanupMessage(current.removeFirst().id) }
        messages = current
        scheduleDismissal(for: message.id, after: tone.defaultToastDuration)
        announcer.announceStatus(message.accessibilityLabel)
    }

    func dismiss(_ id: UUID) {
        cleanupMessage(id)
        messages.removeAll { $0.id == id }
    }

    func announce(_ text: String, tone: ToolToastMessage.Tone = .error) {
        announcer.announceStatus("\(tone.accessibilityPrefix)：\(text)")
    }

    func pauseDismissal(for id: UUID) {
        guard messages.contains(where: { $0.id == id }),
              !pausedIDs.contains(id) else {
            return
        }

        pausedIDs.insert(id)
        if let started = startedAt[id], let remaining = remainingDurations[id] {
            remainingDurations[id] = max(0, remaining - Date().timeIntervalSince(started))
        }
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
        startedAt[id] = nil
    }

    func resumeDismissal(for id: UUID) {
        guard pausedIDs.remove(id) != nil,
              messages.contains(where: { $0.id == id }) else {
            return
        }

        let remaining = remainingDurations[id] ?? message(for: id)?.tone.defaultToastDuration ?? ToolFeedbackTone.info.defaultToastDuration
        guard remaining > 0 else {
            dismiss(id)
            return
        }

        scheduleDismissal(for: id, after: remaining)
    }

    private func scheduleDismissal(for id: UUID, after duration: TimeInterval) {
        dismissTasks[id]?.cancel()
        remainingDurations[id] = duration
        startedAt[id] = Date()
        dismissTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.dismiss(id)
        }
    }

    private func cleanupMessage(_ id: UUID) {
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
        remainingDurations[id] = nil
        startedAt[id] = nil
        pausedIDs.remove(id)
    }

    private func message(for id: UUID) -> ToolToastMessage? {
        messages.first { $0.id == id }
    }
}
