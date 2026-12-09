import AppKit

/// 菜单目标始终指向当前主窗口。编辑命令沿 responder chain 交给正在编辑的控件。
@MainActor
final class ApplicationMenu: NSObject, NSMenuItemValidation {
    weak var mainController: MainWindowController?
    private let bar = NSMenu()

    func install(in application: NSApplication) {
        let app = submenu("XTools")
        app.addItem(withTitle: "关于 XTools", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        add(app, "设置…", #selector(settings), ",")
        app.addItem(.separator())
        application.servicesMenu = submenu("服务", in: app)
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 XTools", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)),
                    keyEquivalent: "h").keyEquivalentModifierMask = [.option, .command]
        app.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 XTools", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("文件")
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu("编辑")
        add(edit, "撤销", #selector(undo), "z")
        add(edit, "重做", #selector(redo), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "粘贴并匹配样式", action: #selector(NSTextView.pasteAsPlainText(_:)),
                     keyEquivalent: "v").keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "删除", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        add(edit, "查找…", #selector(find), "f")
        add(edit, "查找下一个", #selector(findNext), "g")
        add(edit, "查找上一个", #selector(findPrevious), "g", [.command, .shift])

        let view = submenu("显示")
        add(view, SidebarTogglePresentation.hide.title, #selector(sidebar), "b")
        add(view, "命令面板…", #selector(palette), "k")
        view.addItem(.separator())
        view.addItem(withTitle: "进入全屏幕", action: #selector(NSWindow.toggleFullScreen(_:)),
                     keyEquivalent: "f").keyEquivalentModifierMask = [.control, .command]

        let window = submenu("窗口")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "前置全部窗口", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        application.windowsMenu = window
        application.helpMenu = submenu("帮助")
        application.mainMenu = bar
    }

    private func submenu(_ title: String, in parent: NSMenu? = nil) -> NSMenu {
        let menu = NSMenu(title: title)
        (parent ?? bar).addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                     _ modifiers: NSEvent.ModifierFlags = .command) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(sidebar):
            item.title = mainController?.model.sidebarTogglePresentation.title ?? SidebarTogglePresentation.show.title
            return canNavigate
        case #selector(palette), #selector(find), #selector(findNext), #selector(findPrevious):
            return canNavigate
        default: return true
        }
    }

    private var canNavigate: Bool {
        guard let window = mainController?.window else { return false }
        return window.isKeyWindow && window.attachedSheet == nil && NSApp.modalWindow == nil
    }

    @objc private func settings() {
        NotificationCenter.default.post(name: .openXToolsPreferences, object: nil)
    }

    @objc private func undo() { AppKitUndoCommandRouter.perform(.undo) }
    @objc private func redo() { AppKitUndoCommandRouter.perform(.redo) }
    @objc private func sidebar() { mainController?.model.toggleSidebar(reduceMotion: ToolMotion.systemReduceMotionEnabled) }
    @objc private func palette() { mainController?.model.togglePaletteWithMotion() }
    @objc private func find() {
        guard let model = mainController?.model else { return }
        if model.showsCommandPalette || !AppKitFindCommandRouter.perform(.showFindInterface) { model.focusSearch() }
    }
    @objc private func findNext() { AppKitFindCommandRouter.perform(.nextMatch) }
    @objc private func findPrevious() { AppKitFindCommandRouter.perform(.previousMatch) }
}
