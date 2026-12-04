import AppKit
import Combine
import SwiftUI
import UserNotifications

enum MainWindowFactory {
    static let contentSize = NSSize(width: 620, height: 780)
    static let minContentSize = NSSize(width: 560, height: 640)

    @MainActor
    static func make(state: AppState) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: RootView(state: state))
        host.sizingOptions = []
        win.contentView = host
        win.title = "Colab Studio"
        win.titleVisibility = .visible
        win.titlebarAppearsTransparent = true
        win.contentMinSize = minContentSize
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.setContentSize(contentSize)

        win.setFrameAutosaveName("ColabStudioMainWindowV31")
        let minFrame = win.frameRect(forContentRect: NSRect(origin: .zero, size: minContentSize))
        let visible = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if win.frame.width < minFrame.width || win.frame.height < minFrame.height || !visible.intersects(win.frame) {
            win.setContentSize(contentSize)
            win.center()
        }
        return win
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    let appState = AppState()
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        setupMainMenu()
        setupStatusItem()
        showMainWindow()
        observeMenuBarUpdates()
        appState.startLifecycle()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.stopLifecycle()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    func showMainWindow() {
        let wasAccessory = (NSApp.activationPolicy() != .regular)
        NSApp.setActivationPolicy(.regular)
        if mainWindow == nil {
            let win = MainWindowFactory.make(state: appState)
            win.delegate = self
            mainWindow = win
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if wasAccessory {
            DispatchQueue.main.async { [weak self] in
                self?.mainWindow?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if appState.snapshot != nil {
            Task { await appState.refresh(fast: true) }
        }
    }

    // MARK: Main menu

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 Colab Studio", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Colab Studio", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 Colab Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "显示")
        for (idx, tab) in AppTab.allCases.enumerated() {
            let item = NSMenuItem(title: tab.rawValue, action: #selector(menuSelectTab(_:)), keyEquivalent: "\(idx + 1)")
            item.tag = idx
            item.target = self
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        let refreshItem = NSMenuItem(title: "刷新状态", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        viewMenu.addItem(refreshItem)
        viewMenuItem.submenu = viewMenu

        let winMenuItem = NSMenuItem()
        mainMenu.addItem(winMenuItem)
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenuItem.submenu = winMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        statusItem = item
        updateStatusButton()
    }

    private func observeMenuBarUpdates() {
        appState.$snapshot
            .combineLatest(appState.$menuBarStyle, appState.$isActionInFlight)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$isModelActionInFlight
            .combineLatest(appState.$pullProgress)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.updateStatusButton() }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let btn = statusItem?.button else { return }
        let state = appState.currentState
        let hb = appState.snapshot?.heartbeat
        let busy = state == .running && (hb?.isBusy ?? false)

        let symbol: String
        if appState.isModelActionInFlight {
            symbol = "arrow.down.circle.fill"
        } else {
            switch state {
            case .running: symbol = busy ? "bolt.fill" : "cpu.fill"
            case .starting: symbol = "arrow.triangle.2.circlepath"
            case .stopped: symbol = "cpu"
            case .error: symbol = "exclamationmark.triangle"
            case .loading: symbol = "ellipsis.circle"
            }
        }
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Colab Studio") {
            img.isTemplate = true
            btn.image = img
        }

        var title = ""
        if appState.menuBarStyle == .compact {
            if appState.isModelActionInFlight {
                if let p = appState.pullProgress {
                    title = "拉取 \(Int(round(p * 100)))%"
                } else {
                    title = "切模中"
                }
            } else {
                switch state {
                case .running:
                    let gpuTag = appState.activeGpuLabel
                    if let hb { title = busy ? "\(gpuTag) 推理中" : "\(gpuTag) \(max(0, hb.idleLimitMin - hb.idleMin))m" } else { title = "\(gpuTag) ON" }
                case .starting:
                    title = "启动中"
                case .error:
                    title = "!"
                default:
                    title = ""
                }
            }
        }
        btn.title = title.isEmpty ? "" : " " + title
        btn.toolTip = "Colab Studio · \(statusLine())"
    }

    private func statusLine() -> String {
        let snap = appState.snapshot
        let gpu = appState.activeGpuLabel
        let model = QwenFormatters.shortModelName(appState.activeModelName)
        switch appState.currentState {
        case .running:
            if let hb = snap?.heartbeat {
                return hb.isBusy ? "\(gpu) · \(model) · 推理中（GPU \(hb.gpuPct)%）" : "\(gpu) · \(model) · 剩 \(max(0, hb.idleLimitMin - hb.idleMin))m"
            }
            return "\(gpu) · \(model) · 运行中"
        case .starting: return "正在启动 \(appState.configuredGpu) · \(snap?.boot?.stageLabel ?? "初始化")"
        case .stopped: return "已停止 · 预设 \(appState.configuredGpu) / \(appState.configuredModelShortName)"
        case .error: return "无法连接 \(appState.vpsLabel)"
        case .loading: return "读取中…"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let snap = appState.snapshot
        let state = appState.currentState

        let header = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if appState.isModelActionInFlight, let detail = appState.pullDetailText ?? appState.modelActionLabel {
            let pullItem = NSMenuItem(title: "模型任务：\(detail)", action: nil, keyEquivalent: "")
            pullItem.isEnabled = false
            menu.addItem(pullItem)
        }

        if let bal = snap?.colab.cuBalance {
            var text = "CU 余额 " + QwenFormatters.cuText(bal)
            if let rate = snap?.colab.usageRate, rate > 0.01 { text += String(format: " · %.2f/h", rate) }
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if let acc = appState.activeAccountSummary {
            let item = NSMenuItem(title: "当前账号：\(acc.email) [\(acc.tierHint)]", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(.separator())
        addItem(menu, "打开控制台", #selector(menuOpenWindow), symbol: "macwindow")

        if state == .stopped || state == .error {
            let gpuItem = NSMenuItem(title: "选择启动显卡（\(appState.configuredGpu)）", action: nil, keyEquivalent: "")
            gpuItem.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
            let gsub = NSMenu()
            for g in appState.gpuProfiles {
                let entry = NSMenuItem(title: "\(g.name) · \(g.cuHint)", action: #selector(menuSelectGpu(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = g.id
                entry.state = (g.id == appState.configuredGpu) ? .on : .off
                entry.isEnabled = !appState.isConfigSaving && !appState.isActionInFlight
                gsub.addItem(entry)
            }
            gpuItem.submenu = gsub
            menu.addItem(gpuItem)
        } else if state == .running && !appState.installedModels.isEmpty {
            let modItem = NSMenuItem(title: "热切换已安装模型", action: nil, keyEquivalent: "")
            modItem.image = NSImage(systemSymbolName: "cube.box", accessibilityDescription: nil)
            let msub = NSMenu()
            for m in appState.installedModels {
                let isCur = appState.loadedModels.contains { QwenFormatters.modelsEqual($0.name, m.name) }
                let entry = NSMenuItem(title: m.name, action: #selector(menuHotLoadModel(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = m.name
                entry.state = isCur ? .on : .off
                entry.isEnabled = !isCur && !appState.isModelActionInFlight
                msub.addItem(entry)
            }
            modItem.submenu = msub
            menu.addItem(modItem)
        }

        if let accounts = appState.accountPool?.accounts, !accounts.isEmpty {
            let swItem = NSMenuItem(title: "切换账号", action: nil, keyEquivalent: "")
            swItem.image = NSImage(systemSymbolName: "person.2", accessibilityDescription: nil)
            let sub = NSMenu()
            for acc in accounts {
                let cuStr = acc.cuBalance.map { String(format: "%.0f CU", $0) } ?? "--"
                let title = "\(acc.label) · \(cuStr) [\(acc.tierHint)]"
                let entry = NSMenuItem(title: title, action: #selector(menuSwitchAccount(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = acc.id
                entry.state = acc.isActive ? .on : .off
                entry.isEnabled = !acc.isActive && !appState.isAccountActionInFlight && acc.authOk
                sub.addItem(entry)
            }
            swItem.submenu = sub
            menu.addItem(swItem)
        }

        switch state {
        case .stopped, .error:
            addItem(menu, "启动 \(appState.configuredGpu) · \(appState.configuredModelShortName)", #selector(menuStart), symbol: "play.fill", enabled: !appState.isActionInFlight)
        case .running, .starting:
            addItem(menu, state == .starting ? "取消启动" : "立即停止省 CU", #selector(menuStop), symbol: "stop.circle", enabled: !appState.isActionInFlight)
        case .loading:
            break
        }
        addItem(menu, "刷新状态", #selector(menuRefresh), symbol: "arrow.clockwise")

        menu.addItem(.separator())
        addItem(menu, "同步模型到 Magpie", #selector(menuSyncMagpie), symbol: "arrow.triangle.2.circlepath", enabled: !appState.isSyncingMagpie)
        addItem(menu, "复制 OpenAI API 地址", #selector(menuCopyAPI), symbol: "doc.on.doc")
        addItem(menu, "在终端跟踪实时日志", #selector(menuOpenTerminalLogs), symbol: "terminal")
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Colab Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, symbol: String, enabled: Bool = true) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        menu.addItem(item)
    }

    // MARK: Actions

    @objc private func menuSelectTab(_ sender: NSMenuItem) {
        let tabs = AppTab.allCases
        guard sender.tag >= 0, sender.tag < tabs.count else { return }
        appState.selectedTab = tabs[sender.tag]
        showMainWindow()
    }

    @objc private func menuOpenWindow() { showMainWindow() }

    @objc private func menuSelectGpu(_ sender: NSMenuItem) {
        guard let gpuId = sender.representedObject as? String else { return }
        Task { _ = await appState.saveConfig(gpu: gpuId) }
    }

    @objc private func menuHotLoadModel(_ sender: NSMenuItem) {
        guard let modelId = sender.representedObject as? String else { return }
        Task { _ = await appState.loadModel(modelId) }
    }

    @objc private func menuSyncMagpie() {
        Task { await appState.syncMagpie() }
    }

    @objc private func menuRefresh() {
        Task {
            if appState.selectedTab == .logs && mainWindow?.isVisible == true {
                await appState.refreshLogs()
            } else if appState.selectedTab == .accounts && mainWindow?.isVisible == true {
                await appState.refreshAccounts()
            } else {
                await appState.refresh(fast: false, force: true)
            }
        }
    }

    @objc private func menuSwitchAccount(_ sender: NSMenuItem) {
        guard let targetId = sender.representedObject as? String else { return }
        let busy = appState.currentState == .running
            || appState.currentState == .starting
            || (appState.accountPool?.serviceActive == "active")
        if busy {
            let alert = NSAlert()
            alert.messageText = "切换账号将停止当前 GPU 实例"
            alert.informativeText = "当前仍有运行中的 Colab 会话，将先停止旧实例并释放 GPU，再切换到 \(targetId)。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "停止并切换")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                Task { await appState.switchAccount(id: targetId, stopFirst: true) }
            }
        } else {
            Task { await appState.switchAccount(id: targetId, stopFirst: false) }
        }
    }

    @objc private func menuStart() {
        Task { await appState.startInstance() }
    }

    @objc private func menuStop() {
        let alert = NSAlert()
        alert.messageText = "确认立即停止 Colab \(appState.activeGpuLabel)？"
        var info = "将释放当前 GPU 实例并停止消耗 CU。"
        if let snap = appState.snapshot,
           let cost = QwenFormatters.sessionCostText(uptimeSeconds: appState.liveUptime(at: Date()), rate: snap.colab.usageRate) {
            info += "\n\(cost)。"
        }
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: "立即停止")
        alert.addButton(withTitle: "取消")
        if let win = mainWindow, win.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            alert.beginSheetModal(for: win) { [weak self] resp in
                if resp == .alertFirstButtonReturn {
                    Task { await self?.appState.stopInstance() }
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                Task { await appState.stopInstance() }
            }
        }
    }

    @objc private func menuCopyAPI() {
        appState.copyToClipboard(appState.openaiEndpoint, label: " API 地址")
    }

    @objc private func menuOpenTerminalLogs() {
        appState.openTerminalLiveLogs()
    }
}
