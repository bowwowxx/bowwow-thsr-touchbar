import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let touch = TouchBarController()
    private lazy var preview: PreviewWindow = {
        let preview = PreviewWindow()
        preview.board.onSync = { [weak self] in self?.store.synchronize() }
        preview.onSelectStation = { [weak self] station in self?.store.selectStation(station) }
        return preview
    }()
    private var previewLoaded = false
    private var lastState: BoardState?
    private lazy var store = TimetableStore { [weak self] state in self?.update(state) }
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let dateLine = NSMenuItem()
    private let statusLine = NSMenuItem()
    private let lastSyncLine = NSMenuItem()
    private let errorLine = NSMenuItem()
    private let autoItem = NSMenuItem()
    private var stationItems: [NSMenuItem] = []
    private let animationItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private var importPanel: NSOpenPanel?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var animate = UserDefaults.standard.object(forKey: "pixelAnimation") as? Bool ?? true

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenu()
        touch.board.onSync = { [weak self] in self?.store.synchronize() }
        touch.onUnavailable = { [weak self] in self?.showPreview() }
        touch.start()

        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        observe(.default, .NSSystemClockDidChange)
        observe(.default, .NSSystemTimeZoneDidChange)
        store.start()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.store.wakeOrClockChange()
        }
        observers.append((center, observer))
    }

    func applicationWillTerminate(_ notification: Notification) {
        for (center, observer) in observers { center.removeObserver(observer) }
        touch.stop()
        store.stop()
    }

    private func setupMenu() {
        statusItem.button?.image = PixelTrain.menuImage()
        statusItem.button?.setAccessibilityLabel("Bowwow THSR TouchBar")
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Bowwow THSR TouchBar", action: nil, keyEquivalent: "")
        for line in [dateLine, statusLine, lastSyncLine, errorLine] { menu.addItem(line) }
        errorLine.isHidden = true
        menu.addItem(.separator())
        add("顯示 Touch Bar", action: #selector(showTouchBar), to: menu)
        add("收起 Touch Bar", action: #selector(hideTouchBar), to: menu)
        add("預覽看板", action: #selector(showPreview), to: menu)
        add("像素鐵道", action: #selector(showRailway), to: menu)
        let stationMenu = NSMenu()
        for station in Station.all {
            let item = NSMenuItem()
            add(station.title, action: #selector(selectStation(_:)), to: stationMenu, item: item)
            item.representedObject = station.id
            stationItems.append(item)
        }
        let stationPicker = NSMenuItem(title: "選擇車站", action: nil, keyEquivalent: "")
        stationPicker.submenu = stationMenu
        menu.addItem(stationPicker)
        add("同步班表", action: #selector(synchronize), to: menu)
        add("匯入車站或全線 JSON…", action: #selector(importTimetable), to: menu)
        add("開啟班表資料夾", action: #selector(openFolder), to: menu)
        add("自動同步 GitHub", action: #selector(toggleAuto), to: menu, item: autoItem)
        add("像素動畫", action: #selector(toggleAnimation), to: menu, item: animationItem)
        add("登入時啟動", action: #selector(toggleLogin), to: menu, item: loginItem)
        menu.addItem(.separator())
        add("關於 Bowwow THSR TouchBar", action: #selector(about), to: menu)
        add("結束", action: #selector(quit), to: menu, key: "q")
        animationItem.state = animate ? .on : .off
        statusItem.menu = menu
    }

    private func add(_ title: String, action: Selector, to menu: NSMenu, item: NSMenuItem = NSMenuItem(), key: String = "") {
        item.title = title
        item.action = action
        item.target = self
        item.keyEquivalent = key
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        switch LoginItem.status {
        case .off: loginItem.state = .off
        case .on: loginItem.state = .on
        case .approvalRequired: loginItem.state = .mixed
        }
        loginItem.title = loginItem.state == .mixed ? "登入時啟動（等待系統核准）" : "登入時啟動"
    }

    private func setLine(_ item: NSMenuItem, _ value: String) {
        if item.title != value { item.title = value }
    }

    private func update(_ state: BoardState) {
        lastState = state
        let date = state.timetable?.day ?? state.day
        setLine(dateLine, "\(state.station.title)｜班表日期：\(date)")
        for item in stationItems {
            item.state = item.representedObject as? String == state.station.id ? .on : .off
        }
        setLine(statusLine, "資料狀態：\(state.status)")
        setLine(lastSyncLine, "最後成功同步：\(state.lastSuccess.map(TaipeiTime.timestamp) ?? "--")")
        let warnings = [state.warning, state.routeWarning].compactMap { $0 }.joined(separator: "｜")
        setLine(errorLine, "最後錯誤：\(warnings)")
        errorLine.isHidden = warnings.isEmpty
        autoItem.state = state.automaticSync ? .on : .off
        statusItem.button?.toolTip = "高鐵\(state.station.title)｜\(state.status)"
        touch.update(state, animate: animate)
        if previewLoaded { preview.update(state, animate: animate) }
    }

    @objc private func selectStation(_ sender: NSMenuItem) {
        if let station = Station.lookup(sender.representedObject as? String) { store.selectStation(station) }
    }

    @objc private func showTouchBar() { touch.show() }
    @objc private func hideTouchBar() { touch.hide() }
    @objc private func synchronize() { store.synchronize() }

    @objc private func showRailway() {
        touch.showRailway { [weak self] in
            guard let self else { return }
            self.showPreview()
            self.preview.board.showRailway()
        }
    }

    @objc private func showPreview() {
        previewLoaded = true
        if let lastState { preview.update(lastState, animate: animate) }
        preview.show()
    }

    @objc private func openFolder() {
        store.revealDirectory { url in if let url { NSWorkspace.shared.open(url) } }
    }

    @objc private func toggleAuto() {
        store.setAutomatic(autoItem.state != .on)
    }

    @objc private func toggleAnimation() {
        animate.toggle()
        UserDefaults.standard.set(animate, forKey: "pixelAnimation")
        animationItem.state = animate ? .on : .off
        if let lastState { update(lastState) }
    }

    @objc private func toggleLogin() {
        let enabled = LoginItem.status == .off
        do {
            try LoginItem.setEnabled(enabled)
            if enabled, LoginItem.status == .approvalRequired {
                alert(title: "等待核准登入項目", message: "請在「系統設定 → 一般 → 登入項目」允許 Bowwow THSR TouchBar。")
            }
        } catch {
            alert(title: "無法更新登入項目", message: "請確認 App 已移到 Applications，且系統允許設定登入項目。")
        }
    }

    @objc private func importTimetable() {
        if let importPanel {
            importPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSOpenPanel()
        let station = lastState?.station ?? .taoyuan
        panel.title = "匯入今日\(station.title)或全線路線"
        panel.prompt = "匯入"
        if #available(macOS 11, *) { panel.allowedContentTypes = [.json] }
        else { panel.allowedFileTypes = ["json"] }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        importPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] result in
            guard let self else { return }
            self.importPanel = nil
            guard result == .OK, let url = panel.url else { return }
            self.store.importFile(url, for: station) { [weak self] warning in
                if let warning { self?.alert(title: "班表未匯入", message: warning) }
            }
        }
    }

    @objc private func about() {
        let description = "高鐵各站表定發車時間、倒數、全線列車位置推算與像素鐵道。"
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: description)])
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func alert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
