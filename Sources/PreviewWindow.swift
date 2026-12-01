import AppKit

final class PreviewWindow: NSObject, NSWindowDelegate {
    let board = TouchBarView()
    let window: NSWindow
    private let heading = NSTextField(labelWithString: "高鐵桃園站")
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let synchronize = NSButton(title: "同步班表", target: nil, action: nil)
    var onSelectStation: ((Station) -> Void)?
    private let status = NSTextField(labelWithString: "等待今日班表")
    private let clock = NSTextField(labelWithString: "")
    private let warning = NSTextField(labelWithString: "")
    private var animationEnabled = true

    override init() {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 825, height: 178),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Bowwow THSR TouchBar"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 350, height: 178)
        window.delegate = self
        window.center()

        picker.addItems(withTitles: Station.all.map(\.title))
        picker.target = self
        picker.action = #selector(selectStation)
        picker.setAccessibilityLabel("選擇車站")
        synchronize.target = self
        synchronize.action = #selector(sync)
        synchronize.bezelStyle = .rounded
        heading.font = NSFont.systemFont(ofSize: 23, weight: .semibold)
        status.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        status.textColor = .secondaryLabelColor
        clock.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        clock.textColor = .secondaryLabelColor
        clock.alignment = .right
        warning.font = NSFont.systemFont(ofSize: 11)
        warning.textColor = .secondaryLabelColor
        warning.lineBreakMode = .byTruncatingTail
        guard let content = window.contentView else { return }
        for view in [heading, picker, synchronize, status, clock, board, warning] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let inset: CGFloat = 16
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 13),
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            synchronize.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            synchronize.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            picker.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            picker.trailingAnchor.constraint(equalTo: synchronize.leadingAnchor, constant: -6),
            picker.leadingAnchor.constraint(greaterThanOrEqualTo: heading.trailingAnchor, constant: 6),
            clock.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            clock.trailingAnchor.constraint(equalTo: synchronize.trailingAnchor),
            status.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: clock.leadingAnchor, constant: -8),
            board.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            board.trailingAnchor.constraint(equalTo: clock.trailingAnchor),
            board.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 12),
            board.bottomAnchor.constraint(equalTo: warning.topAnchor, constant: -10),
            warning.leadingAnchor.constraint(equalTo: board.leadingAnchor),
            warning.trailingAnchor.constraint(equalTo: board.trailingAnchor),
            warning.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateVisibility()
    }

    func update(_ state: BoardState, animate: Bool) {
        animationEnabled = animate
        heading.stringValue = "高鐵" + state.station.title
        if let index = Station.indices[state.station.id], picker.indexOfSelectedItem != index {
            picker.selectItem(at: index)
        }
        synchronize.title = state.syncing ? "同步中…" : "同步班表"
        synchronize.isEnabled = !state.syncing
        status.stringValue = state.status + (state.lastSuccess.map { "  ・  最後成功同步 \(TaipeiTime.timestamp($0))" } ?? "")
        clock.stringValue = "\(TaipeiTime.timestamp(state.now)) 台灣時間"
        let warnings = [state.warning, state.routeWarning].compactMap { $0 }.joined(separator: "｜")
        warning.stringValue = warnings.isEmpty ? "點選方向查看班次 ・ 點選列車圖示查看全線" : warnings
        warning.toolTip = warnings.isEmpty ? nil : warnings
        board.update(state)
        updateVisibility()
    }

    @objc private func selectStation() {
        let index = picker.indexOfSelectedItem
        if Station.all.indices.contains(index) { onSelectStation?(Station.all[index]) }
    }

    @objc private func sync() { board.onSync?() }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }

    func windowWillClose(_ notification: Notification) {
        board.setAnimation(enabled: animationEnabled, visible: false)
    }

    private func updateVisibility() {
        let visible = window.isVisible && window.occlusionState.contains(.visible)
        board.setAnimation(enabled: animationEnabled, visible: visible)
    }
}
