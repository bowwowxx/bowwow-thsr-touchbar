import AppKit

private let secondaryInk = NSColor(white: 0.74, alpha: 1)
private let panelColor = NSColor(white: 0.10, alpha: 1)

private extension Direction {
    var ink: NSColor { self == .north ? NSColor(srgbRed: 0.43, green: 0.72, blue: 1, alpha: 1) : PixelTrain.orange }
}

private extension Countdown.Level {
    var ink: NSColor {
        switch self {
        case .green: return NSColor(srgbRed: 0.48, green: 0.90, blue: 0.61, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1, green: 0.84, blue: 0.43, alpha: 1)
        case .red: return NSColor(srgbRed: 1, green: 0.49, blue: 0.49, alpha: 1)
        }
    }
}

private func text(_ value: String, in rect: CGRect, size: CGFloat, ink: NSColor = .white,
                  weight: NSFont.Weight = .regular, digits: Bool = false, align: NSTextAlignment = .left) {
    guard rect.width > 0, rect.height > 0 else { return }
    let style = NSMutableParagraphStyle()
    style.alignment = align
    style.lineBreakMode = .byTruncatingTail
    let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    let label = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
    let height = ceil(label.size().height)
    label.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height + 2),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
}

private func drawPanel(_ rect: CGRect, radius: CGFloat = 5, color: NSColor = panelColor) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}

final class PixelTrainButton: NSButton {
    override var isFlipped: Bool { false }
    var frameNumber = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        PixelTrain.draw(in: bounds.insetBy(dx: 2, dy: 1), frame: frameNumber)
    }
}

private final class BoardButton: NSButton {
    override var isFlipped: Bool { false }
    var paint: ((CGRect) -> Void)?
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        drawPanel(bounds, color: cell?.isHighlighted == true ? NSColor(white: 0.22, alpha: 1) : panelColor)
        paint?(bounds)
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        needsDisplay = true
    }

    @objc func press() { onPress?() }
}

final class TouchBarView: NSView {
    private enum Page: Equatable { case home, direction(Direction), status, line, railway }
    private var page = Page.home
    private var detailOffset = 0
    private var frameNumber = 0
    private var animation: Timer?
    private var canAnimate = false
    private var animationEnabled = true
    private var state: BoardState?
    private var stateReceivedAt: TimeInterval = 0
    private let station = BoardButton()
    private let north = BoardButton()
    private let south = BoardButton()
    private let sync = BoardButton()
    private let previous = BoardButton()
    private let next = BoardButton()
    private let railwayEntry = BoardButton()
    private let playback = BoardButton()
    private let railway = RailwayPlayground(frame: .zero)
    private var holdHandled = false
    private var holdReset: DispatchWorkItem?
    var onSync: (() -> Void)?
    var onRailwayModeChanged: (() -> Void)?
    var isShowingRailway: Bool { page == .railway }

    override var intrinsicContentSize: NSSize { NSSize(width: 660, height: 30) }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 660, height: 30))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        for button in [station, north, south, sync, previous, next, railwayEntry, playback] {
            button.title = ""
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.target = button
            button.action = #selector(BoardButton.press)
            addSubview(button)
        }
        railway.isHidden = true
        addSubview(railway)
        railway.onControlsChange = { [weak self] in self?.updateRailwayControls() }
        railwayEntry.isHidden = true
        playback.isHidden = true
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        station.addGestureRecognizer(hold)

        station.onPress = { [weak self] in
            guard let self, !self.holdHandled else { return }
            self.show(self.page == .home ? .line : .home)
        }
        north.onPress = { [weak self] in self?.show(.direction(.north)) }
        south.onPress = { [weak self] in self?.show(.direction(.south)) }
        sync.onPress = { [weak self] in self?.onSync?() }
        previous.onPress = { [weak self] in self?.step(by: -1) }
        next.onPress = { [weak self] in self?.step(by: 1) }
        railwayEntry.onPress = { [weak self] in self?.showRailway() }
        playback.onPress = { [weak self] in self?.railway.togglePause() }
        sync.setAccessibilityLabel("同步班表")
        previous.setAccessibilityLabel("上一頁")
        next.setAccessibilityLabel("下一頁")
        railwayEntry.setAccessibilityLabel("開啟像素鐵道")
        railwayEntry.toolTip = "開啟像素鐵道"
        station.paint = { [weak self] in self?.drawStation($0) }
        north.paint = { [weak self] in self?.drawDirection(.north, in: $0) }
        south.paint = { [weak self] in self?.drawDirection(.south, in: $0) }
        sync.paint = { [weak self] in
            guard let self else { return }
            text(self.state?.syncing == true ? "…" : "↻", in: $0, size: 18 * self.scale,
                 ink: self.state?.syncing == true ? PixelTrain.orange : .white, weight: .medium, align: .center)
        }
        previous.paint = { [weak self] in self?.drawStep(-1, in: $0) }
        next.paint = { [weak self] in self?.drawStep(1, in: $0) }
        railwayEntry.paint = { [weak self] rect in
            text("鐵道", in: rect, size: 10 * (self?.scale ?? 1), ink: PixelTrain.orange, weight: .semibold, align: .center)
        }
        playback.paint = { [weak self] rect in
            guard let self else { return }
            self.drawStationLabel(self.railway.isPaused ? "▶" : "Ⅱ", subtitle: self.railway.simulation.speed.label,
                                  in: rect, warning: false)
        }
        railway.updateTime(Date())
    }

    required init?(coder: NSCoder) { nil }

    func update(_ state: BoardState) {
        self.state = state
        stateReceivedAt = ProcessInfo.processInfo.systemUptime
        railway.updateTime(state.now)
        refreshLayout()
        updateAnimation()
    }

    func setAnimation(enabled: Bool, visible: Bool) {
        animationEnabled = enabled
        canAnimate = visible
        updateAnimation()
    }

    func showHome() { show(.home) }
    func showStatus() { show(.status) }
    func showRailway() { show(.railway) }
    func toggleRailway() { show(isShowingRailway ? .home : .railway) }

    @objc private func held(_ sender: NSPressGestureRecognizer) {
        switch sender.state {
        case .began:
            guard !isShowingRailway else { return }
            holdReset?.cancel()
            holdHandled = true
            showStatus()
        case .ended, .cancelled, .failed:
            let release = DispatchWorkItem { [weak self] in self?.holdHandled = false }
            holdReset = release
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: release)
        default: break
        }
    }

    private func show(_ page: Page) {
        let wasShowingRailway = isShowingRailway
        self.page = page
        railway.isHidden = !isShowingRailway
        detailOffset = 0
        refreshLayout()
        updateAnimation()
        if wasShowingRailway != isShowingRailway { onRailwayModeChanged?() }
    }

    private func updateAnimation() {
        railway.setVisible(canAnimate && isShowingRailway)
        let lineHasTraffic = page == .line && (state?.routes?.positions(at: lineTime).isEmpty == false)
        if animationEnabled && canAnimate && (page == .home || lineHasTraffic) {
            guard animation == nil else { return }
            let timer = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.page == .line {
                    self.needsDisplay = true
                } else {
                    self.frameNumber = (self.frameNumber + 1) % 4
                    self.station.needsDisplay = true
                }
            }
            animation = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            animation?.invalidate()
            animation = nil
            frameNumber = 0
            station.needsDisplay = true
        }
    }

    deinit { animation?.invalidate() }

    private var scale: CGFloat { max(1, min(1.55, bounds.height / 34, bounds.width / 510)) }
    private var gap: CGFloat { 4 * scale }
    private var buttonWidth: CGFloat { 30 * scale }
    private var stationWidth: CGFloat { (bounds.width < 410 ? 87 : 111) * scale }

    override func layout() {
        super.layout()
        let y = max(1, (bounds.height - 49 * scale) / 2)
        let h = bounds.height - 2 * y
        let total = bounds.width
        let stationWidth = min((page == .line || isShowingRailway) ? 72 * scale : self.stationWidth, total * 0.27)
        station.frame = CGRect(x: gap, y: y, width: stationWidth, height: h)
        north.isHidden = page != .home
        south.isHidden = page != .home
        sync.frame = CGRect(x: total - gap - buttonWidth, y: y, width: buttonWidth, height: h)
        sync.isHidden = isShowingRailway
        playback.frame = sync.frame
        playback.isHidden = !isShowingRailway
        railwayEntry.frame = CGRect(x: sync.frame.minX - gap - 38 * scale, y: y, width: 38 * scale, height: h)
        railwayEntry.isHidden = page != .line
        let available = max(0, total - stationWidth - buttonWidth - 5 * gap)
        north.frame = CGRect(x: station.frame.maxX + gap, y: y, width: available / 2, height: h)
        south.frame = CGRect(x: north.frame.maxX + gap, y: y, width: available / 2, height: h)
        let pagerWidth = 22 * scale
        next.frame = CGRect(x: sync.frame.minX - gap - pagerWidth, y: y, width: pagerWidth, height: h)
        previous.frame = CGRect(x: next.frame.minX - gap - pagerWidth, y: y, width: pagerWidth, height: h)

        if isShowingRailway {
            previous.isHidden = false
            next.isHidden = false
            updateRailwayControls()
            let left = station.frame.maxX + gap
            railway.frame = CGRect(x: left, y: y, width: max(0, previous.frame.minX - gap - left), height: h)
        } else if case .direction(let direction) = page {
            let count = upcoming(direction, limit: 5).count
            let capacity = detailCapacity(for: count)
            detailOffset = min(detailOffset, max(0, ((count - 1) / capacity) * capacity))
            previous.isHidden = count <= capacity
            next.isHidden = count <= capacity
            previous.isEnabled = detailOffset > 0
            next.isEnabled = detailOffset + capacity < count
        } else {
            previous.isHidden = true
            next.isHidden = true
        }
    }

    private func refreshLayout() {
        needsLayout = true
        needsDisplay = true
        for button in [station, north, south, sync, next, previous, railwayEntry, playback] { button.needsDisplay = true }
        if !isShowingRailway {
            previous.setAccessibilityLabel("上一頁")
            next.setAccessibilityLabel("下一頁")
        }
        let label: String
        switch page {
        case .home:
            label = "\(state?.station.title ?? Station.taoyuan.title)，\(state?.status ?? "")，顯示全線"
        case .line:
            label = "全線列車，\(lineStatus)，返回首頁"
        default:
            label = "返回首頁"
        }
        station.setAccessibilityLabel(label)
        for (direction, button) in [(Direction.north, north), (.south, south)] {
            let departures = upcoming(direction, limit: 2).map { departure in
                let displayTime = countdown(departure).map { "，" + $0.minutes } ?? ""
                return "\(departure.train.number) 車次，\(departure.train.departure)" + displayTime
            }
            let label = departures.isEmpty ? emptyText : departures.joined(separator: "；")
            button.setAccessibilityLabel("\(direction.title)，\(label)，顯示詳情")
        }
    }

    private var emptyText: String {
        guard state?.timetable != nil else { return "--:--" }
        return state?.usesOldTimetable == true ? "無後續參考班次" : "今日無後續班次"
    }

    private func upcoming(_ direction: Direction, limit: Int) -> [Departure] {
        guard let state else { return [] }
        return state.timetable?.upcoming(direction, now: state.now, limit: limit) ?? []
    }

    private func countdown(_ departure: Departure) -> Countdown? {
        guard let state, !state.usesOldTimetable else { return nil }
        return Countdown(seconds: departure.date.timeIntervalSince(state.now))
    }

    private func updateRailwayControls() {
        guard isShowingRailway else { return }
        let speed = railway.simulation.speed
        previous.isEnabled = speed != .slow
        next.isEnabled = speed != .fast
        previous.setAccessibilityLabel("減速")
        next.setAccessibilityLabel("加速")
        playback.setAccessibilityLabel((railway.isPaused ? "播放" : "暫停") + "，速度 " + speed.label)
        for button in [previous, next, playback] { button.needsDisplay = true }
    }

    private func drawStep(_ step: Int, in rect: CGRect) {
        let symbol: String
        if isShowingRailway { symbol = step < 0 ? "−" : "+" }
        else { symbol = step < 0 ? "‹" : "›" }
        let button = step < 0 ? previous : next
        text(symbol, in: rect, size: 18 * scale, ink: button.isEnabled ? .white : secondaryInk, align: .center)
    }

    private func drawStation(_ rect: CGRect) {
        if isShowingRailway {
            drawStationLabel("‹ 班表", subtitle: "像素鐵道", in: rect, warning: false)
            return
        }
        if page == .line {
            drawStationLabel("‹ 倒數", subtitle: lineStatus, in: rect, warning: state?.usesOldRoutes == true)
            return
        }
        if page != .home {
            if let state, state.usesOldTimetable {
                drawStationLabel("‹ 首頁", subtitle: state.status, in: rect, warning: true)
            } else {
                text("‹ 首頁", in: rect, size: 12 * scale, weight: .semibold, align: .center)
            }
            return
        }
        let iconWidth = rect.width >= 78 * scale ? (rect.width >= 100 * scale ? 29 : 23) * scale : 0
        if iconWidth > 0 {
            PixelTrain.draw(in: CGRect(x: 3 * scale, y: 0, width: iconWidth, height: rect.height), frame: frameNumber)
        }
        let x = iconWidth + 5 * scale
        let w = rect.width - x - 3 * scale
        let status = state?.status ?? "等待今日班表"
        let selected = state?.station ?? .taoyuan
        let day = state.map { shortDay($0.day) } ?? ""
        let first = shouldShowDay(width: w) && state?.usesOldTimetable != true ? "\(selected.name) \(day)" : selected.title
        text(first, in: CGRect(x: x, y: rect.midY, width: w, height: rect.height / 2),
             size: 10 * scale, weight: .semibold)
        text(status, in: CGRect(x: x, y: 0, width: w, height: rect.height / 2),
             size: 8.5 * scale, ink: state?.warning == nil && state?.usesOldTimetable != true ? secondaryInk : PixelTrain.orange)
    }

    private func shouldShowDay(width: CGFloat) -> Bool { width >= 64 * scale }

    private func drawDirection(_ direction: Direction, in rect: CGRect) {
        let s = scale
        let tagWidth = (rect.width >= 150 * s ? 43 : 36) * s
        let right = max(0, rect.width - tagWidth - 4 * s)
        text(direction.title, in: CGRect(x: 4 * s, y: 0, width: tagWidth - 2 * s, height: rect.height),
             size: 9.5 * s, ink: direction.ink, weight: .semibold)
        let departures = upcoming(direction, limit: right >= 128 * s ? 2 : 1)
        guard !departures.isEmpty else {
            text(emptyText, in: CGRect(x: tagWidth, y: 0, width: right, height: rect.height), size: 9.5 * s, ink: secondaryInk)
            return
        }
        let slot = right / CGFloat(departures.count)
        for (index, departure) in departures.enumerated() {
            let start = tagWidth + CGFloat(index) * slot
            if index > 0 {
                NSColor(white: 0.24, alpha: 1).setFill()
                NSBezierPath(rect: CGRect(x: start - 3 * s, y: 4, width: 1, height: rect.height - 8)).fill()
            }
            let top = CGRect(x: start, y: rect.midY - 1, width: slot - 3 * s, height: rect.height / 2)
            let bottom = CGRect(x: start, y: 0, width: slot - 3 * s, height: rect.height / 2)
            text(departure.train.departure, in: top, size: 13 * s, weight: .semibold, digits: true)
            let number = departure.train.number
            if let remaining = countdown(departure) {
                text(remaining.minutes, in: bottom, size: 10 * s, ink: remaining.level.ink, weight: .semibold, digits: true)
                let digits = NSFont.monospacedDigitSystemFont(ofSize: 9 * s, weight: .regular)
                let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 10 * s, weight: .semibold)
                let requiredWidth = (number as NSString).size(withAttributes: [.font: digits]).width
                    + (remaining.minutes as NSString).size(withAttributes: [.font: timerFont]).width + 5 * s
                if bottom.width >= requiredWidth {
                    text(number, in: bottom, size: 9 * s, ink: secondaryInk, digits: true, align: .right)
                }
            } else {
                text(number, in: bottom, size: 9 * s, ink: secondaryInk, digits: true)
            }
        }
    }

    private func detailCapacity(for count: Int) -> Int {
        let available = sync.frame.minX - station.frame.maxX - 3 * gap - 43 * scale
        let ideal = max(1, Int(available / (60 * scale)))
        if count <= ideal { return ideal }
        return max(1, Int((available - 44 * scale - 2 * gap) / (60 * scale)))
    }

    private func step(by direction: Int) {
        if isShowingRailway {
            railway.changeSpeed(by: direction)
            return
        }
        guard case .direction(let route) = page else { return }
        detailOffset = max(0, detailOffset + direction * detailCapacity(for: upcoming(route, limit: 5).count))
        refreshLayout()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let left = station.frame.maxX + gap
        let endButton = page == .line ? railwayEntry : (previous.isHidden ? sync : previous)
        let tail = endButton.frame.minX - gap
        let area = CGRect(x: left, y: station.frame.minY, width: max(0, tail - left), height: station.frame.height)
        switch page {
        case .home, .railway: break
        case .direction(let direction): drawDetails(direction, in: area)
        case .status: drawStatus(in: area)
        case .line: drawLine(in: area)
        }
    }

    private func drawDetails(_ direction: Direction, in area: CGRect) {
        drawPanel(area)
        let s = scale
        let heading = (area.width >= 235 * s ? 43 : 36) * s
        text(direction.title, in: CGRect(x: area.minX + 4 * s, y: area.minY, width: heading, height: area.height),
             size: 9.5 * s, ink: direction.ink, weight: .semibold)
        let all = upcoming(direction, limit: 5)
        if all.isEmpty {
            text(emptyText, in: CGRect(x: area.minX + heading + gap, y: area.minY,
                 width: area.width - heading - gap, height: area.height), size: 10 * s, ink: secondaryInk)
            return
        }
        let width = area.width - heading - gap
        let shown = Array(all.dropFirst(detailOffset).prefix(detailCapacity(for: all.count)))
        guard !shown.isEmpty else { return }
        let cell = width / CGFloat(shown.count)
        for (index, departure) in shown.enumerated() {
            let x = area.minX + heading + gap + CGFloat(index) * cell
            let top = CGRect(x: x, y: area.midY, width: cell - gap, height: area.height / 2)
            let bottom = CGRect(x: x, y: area.minY, width: cell - gap, height: area.height / 2)
            let remaining = countdown(departure)
            let compact = cell < 67 * s
            text(departure.train.departure, in: top, size: (compact ? 9 : 11.5) * s, weight: .semibold, digits: true)
            if let remaining {
                text(remaining.clock, in: top, size: (compact ? 7.5 : 9) * s, ink: remaining.level.ink,
                     weight: .medium, digits: true, align: .right)
            }
            let destination = departure.train.destination?.zhTw ?? ""
            text("\(departure.train.number) \(destination)", in: bottom, size: (compact ? 7.5 : 8.7) * s,
                 ink: secondaryInk, digits: true)
        }
    }

    private var lineTime: Date {
        guard let state else { return Date() }
        guard animationEnabled && canAnimate else { return state.now }
        let elapsed = min(2, ProcessInfo.processInfo.systemUptime - stateReceivedAt)
        return state.now.addingTimeInterval(elapsed)
    }

    private func shortDay(_ day: String) -> String {
        day.suffix(5).replacingOccurrences(of: "-", with: "/")
    }

    private var lineStatus: String {
        if let state, let routes = state.routes, state.usesOldRoutes { return "舊路線 " + shortDay(routes.day) }
        return "班表推算"
    }

    private func drawStationLabel(_ title: String, subtitle: String, in rect: CGRect, warning: Bool) {
        text(title, in: CGRect(x: 1, y: rect.midY, width: rect.width - 2, height: rect.height / 2),
             size: 11 * scale, weight: .semibold, align: .center)
        text(subtitle, in: CGRect(x: 1, y: 0, width: rect.width - 2, height: rect.height / 2),
             size: 8 * scale, ink: warning ? PixelTrain.orange : secondaryInk, align: .center)
    }

    private func drawLine(in area: CGRect) {
        drawPanel(area)
        guard area.width >= 80, area.height >= 24 else { return }
        let stations = Station.all
        let selected = Station.indices[state?.station.id ?? Station.taoyuan.id]
        let pad = 14 * scale
        let span = area.width - 2 * pad
        let spacing = span / CGFloat(stations.count - 1)
        let rail = area.minY + area.height * 0.40
        let labelHeight = area.height * 0.25
        func x(_ position: Double) -> CGFloat { area.minX + pad + CGFloat(position) * spacing }

        NSColor(white: 0.39, alpha: 1).setFill()
        NSBezierPath(rect: CGRect(x: x(0), y: rail - scale / 2, width: span, height: scale)).fill()
        let labelGap = 21 * scale
        var labeled: [Int] = []
        for index in [selected ?? 0, 0, stations.count - 1] + Array(stations.indices) {
            if labeled.allSatisfy({ CGFloat(abs($0 - index)) * spacing >= labelGap }) {
                labeled.append(index)
            }
        }
        for (index, station) in stations.enumerated() {
            let focused = selected == index
            let dot = (focused ? 5 : 3) * scale
            let color = focused ? PixelTrain.orange : secondaryInk
            color.setFill()
            let center = x(Double(index))
            NSBezierPath(ovalIn: CGRect(x: center - dot / 2, y: rail - dot / 2, width: dot, height: dot)).fill()
            if labeled.contains(index) {
                text(station.name, in: CGRect(x: center - pad, y: area.minY, width: 2 * pad, height: labelHeight),
                     size: 7.6 * scale, ink: color, weight: focused ? .semibold : .regular, align: .center)
            }
        }

        let trains = state?.routes?.positions(at: lineTime) ?? []
        if trains.isEmpty {
            let label = state?.routes == nil ? "按 ↻ 同步全線路線" : "依班表暫無行駛中列車"
            text(label, in: CGRect(x: area.minX + 5, y: rail + 2, width: area.width - 10, height: area.maxY - rail - 4),
                 size: 9 * scale, ink: secondaryInk, align: .center)
            return
        }

        let roomy = area.width >= 360 * scale
        for direction in Direction.allCases {
            let laneY = area.minY + area.height * (direction == .north ? 0.81 : 0.58)
            let lane = trains.filter { $0.direction == direction }.sorted { $0.position < $1.position }
            var clusters: [[TrainPosition]] = []
            let markerGap = (roomy ? 46 : 22) * scale
            for train in lane {
                if let first = clusters.last?.first, x(train.position) - x(first.position) < markerGap {
                    clusters[clusters.count - 1].append(train)
                } else {
                    clusters.append([train])
                }
            }
            for cluster in clusters {
                guard let first = cluster.first else { continue }
                let count = cluster.count
                let glyphWidth = 15 * scale
                let glyphHeight = min(8 * scale, area.height * 0.23)
                let center = x(first.position)
                PixelTrain.draw(in: CGRect(x: center - glyphWidth / 2, y: laneY - glyphHeight / 2,
                    width: glyphWidth, height: glyphHeight), facingLeft: direction == .north, showTrail: false)
                let label = roomy ? first.number + (count > 1 ? "+\(count - 1)" : "") : (count > 1 ? "+\(count - 1)" : "")
                let labelWidth = (roomy ? 32 : 15) * scale
                let right = center + glyphWidth / 2 + scale
                let labelX = right + labelWidth <= area.maxX ? right : center - glyphWidth / 2 - labelWidth
                text(label, in: CGRect(x: labelX, y: laneY - glyphHeight / 2, width: labelWidth, height: glyphHeight),
                     size: (roomy ? 6.5 : 6) * scale, ink: direction.ink, digits: true)
            }
        }
    }

    private func drawStatus(in area: CGRect) {
        drawPanel(area)
        let inset = area.insetBy(dx: 6 * scale, dy: 0)
        let last = state?.lastSuccess.map(TaipeiTime.timestamp) ?? "--"
        let status = "\(state?.status ?? "")  ・  \(state?.day ?? "")"
        let warning = state?.warning.map { "  ・  \($0)" } ?? ""
        text(status, in: CGRect(x: inset.minX, y: inset.midY, width: inset.width, height: inset.height / 2),
             size: 11 * scale, weight: .semibold)
        text("最後成功同步 \(last)\(warning)", in: CGRect(x: inset.minX, y: inset.minY, width: inset.width, height: inset.height / 2),
             size: 9 * scale, ink: state?.warning == nil ? secondaryInk : PixelTrain.orange)
    }
}
