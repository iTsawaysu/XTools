import AppKit

/// 每个窗口只有一个容器。切换页面时先断开上一页的交互，再激活新页。
/// 工作区保留在窗口内，LRU 只管理视图和控制器。
@MainActor
final class ToolPageStageController: NSViewController {
    private let model = ToolPageStageModel()
    private var slots: [ToolPageKey: PageSlot] = [:]
    private var pressureTask: Task<Void, Never>?

    init(repository: ToolWorkspaceRepository?, memoryPressureEvents: AsyncStream<Void>? = nil) {
        super.init(nibName: nil, bundle: nil)
        guard let repository else { return }
        pressureTask = Task { @MainActor [weak self] in
            let events: AsyncStream<Void>
            let source: DispatchSourceMemoryPressure?
            if let memoryPressureEvents {
                events = memoryPressureEvents
                source = nil
            } else {
                let stream = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                events = stream.stream
                let watcher = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
                watcher.setEventHandler { stream.continuation.yield(()) }
                watcher.activate()
                source = watcher
            }
            defer { source?.cancel() }
            for await _ in events {
                guard let self, !Task.isCancelled else { return }
                guard self.model.displayed != nil else { continue }
                repository.evictHeavyPayloads { !self.model.mounted.contains(.tool($0)) }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { pressureTask?.cancel() }

    override func loadView() {
        let canvas = StageCanvas()
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.group)
        canvas.fill = ToolPalette.workspaceBackground
        canvas.strokeWidth = 0
        canvas.wantsLayer = true
        canvas.layer?.masksToBounds = true
        view = canvas
    }

    func controller(for key: ToolPageKey) -> NSViewController? { slots[key]?.controller }

    func show(
        _ key: ToolPageKey, reduceMotion: Bool,
        make: (ToolPageKey) -> NSViewController,
        configure: (NSViewController, Int) -> Void
    ) {
        let previous = model.displayed
        let isInitialMount = previous == nil
        let immediate = isInitialMount || reduceMotion
        let changed = previous != key
        if changed {
            // 减弱动态效果时仅跳过转场动画，仍保留 LRU 停靠缓存，避免每次切页销毁重建整棵视图树。
            if isInitialMount {
                NSCursor.arrow.set()
                model.swapImmediately(to: key)
            } else {
                NSCursor.arrow.set()
                if let previous { model.depart(previous) }
                model.arrive(key)
                model.evictOverflow()
            }
            if let previous, previous != key, let outgoing = slots[previous] {
                outgoing.setLive(false)
                configure(outgoing.controller, 0)
                if immediate {
                    outgoing.departImmediately()
                } else {
                    outgoing.depart()
                }
            }
            for victim in slots.keys.filter({ !model.mounted.contains($0) }) {
                slots.removeValue(forKey: victim)?.unmount()
            }
        }
        let current: PageSlot
        if let retained = slots[key] {
            current = retained
            if changed, view.subviews.last !== retained {
                view.subviews = view.subviews.filter { $0 !== retained } + [retained]
            }
        } else {
            let controller = make(key)
            addChild(controller)
            current = PageSlot(controller: controller, frame: view.bounds)
            slots[key] = current
            view.addSubview(current)
        }
        current.setLive(true)
        configure(current.controller, model.generation)
        if changed {
            current.arrive(animated: !immediate)
            model.finishArrival(key, generation: model.generation)
        }
    }

    /// 临时脱窗时停用当前页。回挂复用其工作区与控件，但需要新一轮进入代际。
    func suspend() {
        guard let key = model.displayed, let slot = slots[key] else { return }
        model.depart(key)
        slot.setLive(false)
        if let page = slot.controller as? ToolPageController {
            page.setEntryGeneration(0)
        } else if let dashboard = slot.controller.view as? DashboardContentView {
            dashboard.setLive(false)
        }
    }

    func dismantle() {
        suspend()
        pressureTask?.cancel()
        pressureTask = nil
        for slot in slots.values { slot.unmount() }
        slots.removeAll()
    }
}

/// AppKit 展平无障碍树时，透明容器的隐藏标记不会自动屏蔽所有后代。
/// 只从当前槽位解析子节点，每次查询仍能看见活动页的动态内容。
private final class StageCanvas: ToolSurface {
    override func accessibilityChildren() -> [Any]? {
        guard let current = subviews.last as? PageSlot, current.live else { return [] }
        return NSAccessibility.unignoredChildren(from: [current])
    }
}

/// 隐藏的页面在退场期间仍然要绘制，但不能抢走鼠标、焦点、快捷键或读屏。
private final class PageSlot: NSView {
    let controller: NSViewController
    private(set) var live = false

    init(controller: NSViewController, frame: NSRect) {
        self.controller = controller
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        let content = controller.view
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ enabled: Bool) {
        guard live != enabled else { return }
        live = enabled
        if enabled { isHidden = false }
        setAccessibilityHidden(!enabled)
        if !enabled, let window, let responder = window.firstResponder as? NSView {
            let field = (responder as? NSTextView)?.delegate as? NSTextField
            if responder.isDescendant(of: self) || field?.isDescendant(of: self) == true {
                window.makeFirstResponder(nil)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { live ? super.hitTest(point) : nil }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        live && super.performKeyEquivalent(with: event)
    }

    func arrive(animated: Bool) {
        layer?.removeAnimation(forKey: "pageRise")
        guard animated else {
            layer?.removeAllAnimations()
            alphaValue = 1
            return
        }
        let motion = ToolMotion.AppKitPreset.pageEnter
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = layer?.isGeometryFlipped == true ? ToolMotion.Distance.pageRise : -ToolMotion.Distance.pageRise
        rise.toValue = 0
        rise.timingFunction = motion.timingFunction
        rise.duration = motion.duration
        layer?.add(rise, forKey: "pageRise")
        alphaValue = 0
        motion.animate { animator().alphaValue = 1 }
    }

    func depart() {
        ToolMotion.AppKitPreset.pageExit.animate {
            animator().alphaValue = 0
        } completion: { [weak self] in
            guard let self, !self.live else { return }
            self.isHidden = true
        }
    }

    func departImmediately() {
        layer?.removeAllAnimations()
        alphaValue = 0
        isHidden = true
    }

    func unmount() {
        setLive(false)
        (controller as? ToolPageController)?.setEntryGeneration(0)
        layer?.removeAllAnimations()
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        removeFromSuperview()
    }
}
