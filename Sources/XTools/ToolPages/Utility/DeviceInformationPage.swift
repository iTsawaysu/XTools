import AppKit
import Combine

final class DeviceInfoPageController: ToolPageController {
    private let capture: @MainActor () async -> DeviceInformationSnapshot
    private let notifications: NotificationCenter
    private var session: DeviceInformationSession?
    private lazy var results = ToolKeyValueScroll(layout: .table, controller: self)
    private lazy var copyAll: ToolActionButton = ToolActionButton(
        "复制全部", symbol: IndexActionSymbol.copy, style: .quiet
    ) { [weak self] in
        guard let self, let snapshot = self.session?.snapshot else { return }
        self.copyText(DeviceInformationProjection.copySummary(from: snapshot), from: self.copyAll)
    }

    init(notifications: NotificationCenter = .default,
         capture: @escaping @MainActor () async -> DeviceInformationSnapshot = MacDeviceInformationCollector.capture) {
        self.notifications = notifications
        self.capture = capture
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("设备信息", subtitle: "读取 macOS 系统、硬件与显示器信息。", semantic: .queryListWorkspace)
        let refresh = ToolActionButton("刷新", symbol: IndexActionSymbol.refresh, style: .secondary) { [weak self] in
            self?.session?.refresh()
        }
        refresh.setActionLabel("刷新设备信息")
        copyAll.isEnabled = false
        let actions = DeviceActions(refresh: refresh, copy: copyAll)
        page.addSection(ToolPanelView("macOS 设备信息", content: results, accessory: actions))
        results.values.display([], empty: "加载设备信息中…")
        view = page
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard generation > 0 else { return }
        // 挂载尚未激活的页面时不采集系统信息。
        if session == nil {
            let session = DeviceInformationSession(capture: capture)
            self.session = session
            session.$snapshot.compactMap { $0 }.sink { [weak self] snapshot in
                self?.results.values.display(DeviceInformationProjection.fields(from: snapshot).map { ($0.label, $0.value) })
                self?.copyAll.isEnabled = true
            }.store(in: &observations)
            notifications.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .sink { [weak self] _ in
                    guard let self, self.entryGeneration > 0 else { return }
                    self.session?.refresh()
                }.store(in: &observations)
        }
        session?.enterPage(generation: generation)
    }
}

private final class DeviceActions: ToolSurface {
    init(refresh: ToolActionButton, copy: ToolActionButton) {
        super.init(frame: .zero)
        refresh.frame = NSRect(origin: .zero, size: refresh.intrinsicContentSize)
        copy.frame = NSRect(origin: NSPoint(x: refresh.frame.maxX + 8, y: 0), size: copy.intrinsicContentSize)
        addSubview(refresh)
        addSubview(copy)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { subviews.reduce(NSRect.zero) { $0.union($1.frame) }.size }
}
