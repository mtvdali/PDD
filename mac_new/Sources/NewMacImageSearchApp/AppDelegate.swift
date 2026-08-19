// AppDelegate.swift - NSApplicationDelegate，桥接 SwiftUI
import AppKit
import SwiftUI

// 页面切换通知（菜单快捷键 → ContentView）
extension Notification.Name {
    static let ootdSwitchTab = Notification.Name("ootd.switchTab")
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let contentView = ContentView()
            .frame(minWidth: 1100, minHeight: 700)

        // 三栏布局需要足够宽度：默认尺寸按屏幕可用区域自适应（88%），
        // 上限 1440×900，避免在小屏上越界；首次启动生效，之后由 autosave 记住用户调整。
        let screenFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let winW = min(1440, screenFrame.width * 0.88)
        let winH = min(900, screenFrame.height * 0.88)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.title = "图片索引"
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .automatic
        window.contentView = NSHostingView(rootView: contentView)
        window.minSize = NSSize(width: 1100, height: 700)
        window.makeKeyAndOrderFront(nil)

        // 菜单栏
        setupMenu()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    private func setupMenu() {
        let mainMenu = NSMenu()

        // App 菜单
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // 文件菜单
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "文件")
        fileMenuItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        // 编辑菜单
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        // 视图菜单
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "视图")
        viewMenuItem.submenu = viewMenu
        viewMenu.addItem(withTitle: "进入全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")

        // 窗口菜单
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenuItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        // 导航菜单（页面切换快捷键 ⌘1-6 / ⌘F）
        let navItem = NSMenuItem()
        mainMenu.addItem(navItem)
        let navMenu = NSMenu(title: "导航")
        navItem.submenu = navMenu
        let tabs: [(String, String)] = [
            ("浏览", "1"),
            ("以图搜图", "2"),
            ("相册源", "3"),
            ("索引管理", "4"),
            ("查找重复", "5"),
            ("设置", "6"),
        ]
        for (i, t) in tabs.enumerated() {
            let item = navMenu.addItem(withTitle: t.0, action: #selector(switchTab(_:)), keyEquivalent: t.1)
            item.target = self
            item.tag = i
        }
        navMenu.addItem(NSMenuItem.separator())
        let searchItem = navMenu.addItem(withTitle: "搜索（以图搜图）", action: #selector(switchTab(_:)), keyEquivalent: "f")
        searchItem.target = self
        searchItem.tag = 1

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    /// 菜单快捷键切换主界面 Tab（发送通知给 ContentView）
    @objc private func switchTab(_ sender: NSMenuItem) {
        NotificationCenter.default.post(name: .ootdSwitchTab, object: nil, userInfo: ["tab": sender.tag])
    }
}
