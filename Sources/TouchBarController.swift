import AppKit
import os.log

final class TouchBarController: NSObject, NSTouchBarDelegate {
    let board = TouchBarView()
    private let bar = NSTouchBar()
    private let boardID = NSTouchBarItem.Identifier("com.bowwow.thsr.touchbar.board")
    private let tray = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("com.bowwow.thsr.touchbar.tray"))
    private var visibility: NSKeyValueObservation?
    private var installed = false
    private var presenting = false
    private var animationEnabled = true
    private var displayIsAvailable = true
    private var presentationID = UUID()
    private var boardSized = false
    var onUnavailable: (() -> Void)?

    func start() {
        bar.delegate = self
        bar.defaultItemIdentifiers = [boardID]
        let button = PixelTrainButton()
        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.target = self
        button.action = #selector(showFromTray)
        button.setAccessibilityLabel("顯示高鐵班表")
        button.widthAnchor.constraint(equalToConstant: 42).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let hold = NSPressGestureRecognizer(target: self, action: #selector(showStatus(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        button.addGestureRecognizer(hold)
        tray.view = button

        installed = PrivateTouchBar.install(tray)
        guard installed else {
            os_log("System Touch Bar integration unavailable")
            return
        }
        visibility = bar.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshVisibility() }
        }
        show(fallback: false)
    }

    func update(_ state: BoardState, animate: Bool) {
        board.update(state)
        animationEnabled = animate
        refreshVisibility()
    }

    private func refreshVisibility() {
        board.setAnimation(enabled: animationEnabled, visible: installed && presenting && displayIsAvailable && bar.isVisible)
    }

    func show(fallback: Bool = true) {
        board.showHome()
        present(fallback: fallback)
    }

    func showRailway(onFailure: @escaping () -> Void) {
        board.showRailway()
        present(fallback: true, onFailure: onFailure)
    }

    func hide() {
        presenting = false
        presentationID = UUID()
        if installed { PrivateTouchBar.minimize(bar) }
        board.setAnimation(enabled: animationEnabled, visible: false)
    }

    func stop() {
        hide()
        visibility?.invalidate()
        visibility = nil
        if installed { PrivateTouchBar.uninstall(tray) }
        installed = false
    }

    private var trayHold = false

    @objc private func showFromTray() {
        if !trayHold { show() }
    }

    @objc private func showStatus(_ press: NSPressGestureRecognizer) {
        if press.state == .began {
            trayHold = true
            board.showStatus()
            present(fallback: true)
        } else if press.state == .ended || press.state == .cancelled {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
                self?.trayHold = false
            }
        }
    }

    private func present(fallback: Bool, onFailure: (() -> Void)? = nil) {
        let showFallback = onFailure ?? onUnavailable
        guard installed, PrivateTouchBar.present(bar, tray: tray.identifier) else {
            if fallback { showFallback?() }
            return
        }
        presenting = true
        displayIsAvailable = PrivateTouchBar.displayIsAvailable != false
        refreshVisibility()
        let id = UUID()
        presentationID = id
        guard fallback else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(700)) { [weak self] in
            guard let self, self.presentationID == id else { return }
            self.displayIsAvailable = PrivateTouchBar.displayIsAvailable != false
            self.refreshVisibility()
            if !self.displayIsAvailable || !self.bar.isVisible { showFallback?() }
        }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard identifier == boardID else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = board
        if !boardSized {
            board.widthAnchor.constraint(greaterThanOrEqualToConstant: 270).isActive = true
            boardSized = true
        }
        return item
    }
}
