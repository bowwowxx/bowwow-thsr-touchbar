import AppKit
import Vision

private enum PreviewFailure: Error {
    case assertion(String)
}

@main
enum PreviewTests {
    static func main() {
        do { try verifyPreview() }
        catch {
            print("FAIL desktop preview: \(error)")
            Darwin.exit(1)
        }
    }

    private static func verifyPreview() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        let now = ISO8601DateFormatter().date(from: "2026-12-01T09:59:30Z")!
        let fixture = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/taoyuan-2026-12-01.json"))
        let table = try Timetable(fixture, now: now)
        let state = BoardState(now: now, day: table.day, timetable: table, automaticSync: false)
        let preview = PreviewWindow()
        preview.update(state, animate: false)
        let board = preview.board
        var syncCount = 0
        board.onSync = { syncCount += 1 }

        // Exercise the same native buttons used by the system Touch Bar.
        let north = try button(in: board, matching: "↑ 北上")
        let station = try button(in: board, matching: "桃園站")
        let sync = try button(in: board, matching: "同步班表")
        preview.window.orderFront(nil)
        preview.window.displayIfNeeded()
        let labels = try capture(preview.window.contentView!, at: output.appendingPathComponent("home.png"))
        try assert(labels.contains("18:01") && labels.contains("18:03"), "wide preview shows both directions")
        try assert(labels.contains("0501") && labels.contains("0502") && labels.contains("0803") && labels.contains("0636"),
                   "wide preview shows two services for each direction (OCR: \(labels))")
        sync.performClick(nil)
        try assert(syncCount == 1, "single tap triggers one sync callback")

        north.performClick(nil)
        let detailLabels = try capture(board, at: output.appendingPathComponent("north.png"))
        for number in ["0501", "0502", "0639", "0912", "0529"] {
            try assert(detailLabels.contains(number), "north details include \(number) (OCR: \(detailLabels))")
        }
        try assert(north.isHidden && station.accessibilityLabel() == "返回首頁", "detail and return")
        station.performClick(nil)
        _ = try capture(board, at: output.appendingPathComponent("back.png"))
        try assert(!north.isHidden, "back button returns home")

        preview.window.setContentSize(NSSize(width: 365, height: 178))
        let compact = try capture(board, at: output.appendingPathComponent("compact.png"))
        try assert(compact.contains("18:01") && compact.contains("18:03"), "narrow home retains both directions (OCR: \(compact))")
        north.performClick(nil)
        _ = try capture(board, at: output.appendingPathComponent("compact-north.png"))
        let next = try button(in: board, matching: "下一頁")
        let previous = try button(in: board, matching: "上一頁")
        try assert(!next.isHidden && next.isEnabled && !previous.isEnabled, "narrow details provide pagination")
        var turns = 0
        while next.isEnabled && turns < 5 {
            next.performClick(nil)
            preview.window.contentView?.layoutSubtreeIfNeeded()
            turns += 1
        }
        let last = try capture(board, at: output.appendingPathComponent("compact-last.png"))
        try assert(!next.isEnabled && previous.isEnabled && last.contains("0529"), "last page is reachable (OCR: \(last))")

        board.showStatus()
        _ = try capture(board, at: output.appendingPathComponent("status.png"))
        try assert(north.isHidden && station.accessibilityLabel() == "返回首頁", "status view")
        let content = preview.window.contentView!
        guard let picker = content.subviews.compactMap({ $0 as? NSPopUpButton }).first,
              let pickerAction = picker.action,
              let syncButton = content.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "同步班表" })
        else { throw PreviewFailure.assertion("preview controls missing") }
        var picked: Station?
        preview.onSelectStation = { picked = $0 }
        picker.selectItem(at: 1)
        _ = app.sendAction(pickerAction, to: picker.target, from: picker)
        try assert(picked?.id == "1000", "settings picker sends the selected station")
        syncButton.performClick(nil)
        try assert(syncCount == 2, "explicit preview sync button works")

        let routesBytes = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/routes-2026-12-01.json"))
        let routes = try RouteTimetable(routesBytes, now: now)
        var withRoutes = state
        withRoutes.routes = routes
        withRoutes.station = Station.lookup("1000")!
        preview.window.setContentSize(NSSize(width: 825, height: 178))
        preview.update(withRoutes, animate: false)
        board.showHome()
        let changedStation = try button(in: board, matching: "台北站")
        changedStation.performClick(nil)
        let line = try capture(board, at: output.appendingPathComponent("line.png"))
        try assert(north.isHidden && changedStation.accessibilityLabel()?.contains("班表推算") == true,
                   "train button opens the schematic line map")
        try assert(line.contains("南港") && line.contains("左營"), "map displays both endpoints (OCR: \(line))")
        changedStation.performClick(nil)
        _ = try capture(board, at: output.appendingPathComponent("line-back.png"))
        try assert(!north.isHidden, "line map returns to departures")

        let physicalSize = NSRect(x: 0, y: 0, width: 660, height: 30)
        let narrowWindow = NSWindow(contentRect: physicalSize, styleMask: .borderless, backing: .buffered, defer: false)
        let narrowBoard = TouchBarView()
        narrowWindow.contentView = narrowBoard
        narrowWindow.setContentSize(physicalSize.size)
        narrowWindow.orderFront(nil)
        var taoyuanWithRoutes = state
        taoyuanWithRoutes.routes = routes
        narrowBoard.update(taoyuanWithRoutes)
        let narrowStation = try button(in: narrowBoard, matching: "桃園站")
        _ = try capture(narrowBoard, at: output.appendingPathComponent("countdown-touchbar-size.png"))
        try button(in: narrowBoard, matching: "↑ 北上").performClick(nil)
        _ = try capture(narrowBoard, at: output.appendingPathComponent("details-touchbar-size.png"))
        narrowStation.performClick(nil)
        narrowStation.performClick(nil)
        _ = try capture(narrowBoard, at: output.appendingPathComponent("line-touchbar-size.png"))
        narrowWindow.orderOut(nil)

        var stale = state
        stale.now = now.addingTimeInterval(24 * 60 * 60)
        stale.day = TaipeiTime.day(stale.now)
        stale.routes = routes
        preview.update(stale, animate: false)
        let staleLabels = try capture(board, at: output.appendingPathComponent("stale-station.png"))
        try assert(station.accessibilityLabel()?.contains("舊班表") == true &&
                   north.accessibilityLabel()?.contains("分") == false, "old station data shows times without countdown")
        try assert(staleLabels.contains("18:01"), "old reference departures remain readable")
        station.performClick(nil)
        _ = try capture(board, at: output.appendingPathComponent("stale-line.png"))
        try assert(station.accessibilityLabel()?.contains("舊路線") == true, "old routes are clearly labeled")
        print("PASS station picker, explicit sync button, wide and Touch Bar-sized route drawing, and stale mode")
        preview.window.close()
        print("PASS T19 desktop preview, wide layout, narrow layout, details, return, pagination and sync action")
        if ProcessInfo.processInfo.environment["TEST_NO_TOUCH_BAR"] == "1" {
            let controller = TouchBarController()
            var fellBack = false
            controller.onUnavailable = { fellBack = true }
            controller.start()
            controller.show()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            controller.stop()
            try assert(fellBack, "unavailable system Touch Bar invokes preview fallback")
            print("PASS T19 global Touch Bar request falls back on hardware without Touch Bar")
        }
    }

    private static func button(in board: TouchBarView, matching prefix: String) throws -> NSButton {
        guard let result = board.subviews.compactMap({ $0 as? NSButton })
            .first(where: { $0.accessibilityLabel()?.hasPrefix(prefix) == true })
        else { throw PreviewFailure.assertion("button \(prefix) missing") }
        return result
    }

    private static func assert(_ condition: Bool, _ failure: String) throws {
        if !condition { throw PreviewFailure.assertion(failure) }
    }

    private static func capture(_ view: NSView, at output: URL) throws -> String {
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw PreviewFailure.assertion("could not create backing image")
        }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let imageData = image.representation(using: .png, properties: [:]), let cgImage = image.cgImage else {
            throw PreviewFailure.assertion("could not encode backing image")
        }
        try imageData.write(to: output)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hant", "en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }
}
