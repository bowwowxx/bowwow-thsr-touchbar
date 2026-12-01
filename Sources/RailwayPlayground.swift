import AppKit

final class RailwayPlayground: NSView {
    private(set) var simulation = RailwaySimulation()
    private(set) var isPaused = false
    private(set) var isNight = false
    private var visible = false
    private var animation: Timer?
    private var lastTick: TimeInterval = 0
    private var hornUntil: TimeInterval = 0
    private var dragOrigin: CGFloat = 0
    private var dragX: CGFloat = 0
    private var lastDrag: TimeInterval = -.infinity
    private var horn: NSSound?
    var onControlsChange: (() -> Void)?

    var isAnimating: Bool { animation != nil }
    var headlightIsOn: Bool { ProcessInfo.processInfo.systemUptime < hornUntil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = .direct
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("像素鐵道場景")
        let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = .direct
        addGestureRecognizer(tap)
        let drag = NSPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.allowedTouchTypes = .direct
        addGestureRecognizer(drag)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "請下一班車停靠") { [weak self] in
                self?.requestStop() ?? false
            },
            NSAccessibilityCustomAction(name: "火車鳴笛") { [weak self] in
                guard let self else { return false }
                self.soundHorn()
                return true
            }
        ])
    }

    required init?(coder: NSCoder) { nil }

    func updateTime(_ date: Date) {
        let hour = TaipeiTime.calendar.component(.hour, from: date)
        let night = hour < 6 || hour >= 18
        if isNight != night {
            isNight = night
            needsDisplay = true
        }
    }

    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        updateAnimation()
        if !visible { horn?.stop() }
    }

    func togglePause() {
        isPaused.toggle()
        updateAnimation()
        onControlsChange?()
    }

    func changeSpeed(by step: Int) {
        if simulation.changeSpeed(by: step) { onControlsChange?() }
    }

    private func updateAnimation() {
        if visible && !isPaused {
            guard animation == nil else { return }
            lastTick = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() }
            animation = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            animation?.invalidate()
            animation = nil
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        simulation.advance(by: min(0.12, now - lastTick))
        lastTick = now
        needsDisplay = true
    }

    deinit { animation?.invalidate() }

    @objc private func tapped(_ recognizer: NSClickGestureRecognizer) {
        guard ProcessInfo.processInfo.systemUptime - lastDrag > 0.18 else { return }
        activate(at: recognizer.location(in: self))
    }

    @objc private func dragged(_ recognizer: NSPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            dragOrigin = recognizer.translation(in: self).x
            dragX = 0
        case .changed:
            let x = recognizer.translation(in: self).x - dragOrigin
            if abs(x - dragX) >= 25 {
                changeSpeed(by: x > dragX ? 1 : -1)
                dragX = x
                lastDrag = ProcessInfo.processInfo.systemUptime
            }
        case .ended, .cancelled:
            lastDrag = ProcessInfo.processInfo.systemUptime
        default: break
        }
    }

    func activate(at point: CGPoint) {
        let geometry = Geometry(bounds)
        // Touch Bar gestures supply a meaningful horizontal position.
        let train = geometry.train(at: simulation.position).insetBy(dx: -8 * geometry.unit, dy: 0)
        let station = geometry.station.insetBy(dx: -5 * geometry.unit, dy: 0)
        if case .inTunnel = simulation.phase {
            if (station.minX...station.maxX).contains(point.x) { _ = requestStop() }
        } else if (train.minX...train.maxX).contains(point.x) {
            soundHorn()
        } else if (station.minX...station.maxX).contains(point.x) {
            _ = requestStop()
        }
    }

    @discardableResult
    func requestStop() -> Bool {
        let accepted = simulation.requestStop()
        if accepted { needsDisplay = true }
        return accepted
    }

    private func soundHorn() {
        hornUntil = ProcessInfo.processInfo.systemUptime + 0.36
        needsDisplay = true
        if horn == nil { horn = NSSound(data: Self.hornWave()) }
        horn?.stop()
        horn?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(380)) { [weak self] in
            self?.needsDisplay = true
        }
    }

    private struct Geometry {
        let area: CGRect
        let unit: CGFloat
        let rail: CGFloat

        init(_ area: CGRect) {
            self.area = area
            unit = min(area.height / 29, area.width / 122)
            rail = area.minY + area.height * 0.20
        }

        func x(_ position: Double) -> CGFloat { area.minX + CGFloat(position) * area.width }

        var station: CGRect {
            CGRect(x: x(RailwaySimulation.station) - 19 * unit, y: rail + 4 * unit,
                   width: 38 * unit, height: 14 * unit)
        }

        func train(at position: Double) -> CGRect {
            CGRect(x: x(position) - 18 * unit, y: rail + unit, width: 36 * unit, height: 14 * unit)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let g = Geometry(bounds)
        guard let context = NSGraphicsContext.current?.cgContext, g.unit > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.clip()
        context.setShouldAntialias(false)

        drawLandscape(g, context)
        drawStation(g, context)
        drawTrain(g, context)
        drawTunnel(g, context, left: true)
        drawTunnel(g, context, left: false)
    }

    private func drawLandscape(_ g: Geometry, _ context: CGContext) {
        let u = g.unit
        fill(context, g.area, color: isNight ? 0x141d37 : 0x88c9ed)
        let skyY = g.area.maxY - 5 * u
        if isNight {
            for fraction in [0.17, 0.29, 0.37, 0.65, 0.72, 0.90] {
                fill(context, CGRect(x: g.x(fraction), y: skyY - (fraction > 0.5 ? 2 : 0) * u,
                                     width: u, height: u), color: 0xc8d7fa)
            }
            fill(context, CGRect(x: g.x(0.80), y: skyY - 2 * u, width: 6 * u, height: 6 * u), color: 0xffdd93)
            fill(context, CGRect(x: g.x(0.80) + 3 * u, y: skyY + u, width: 4 * u, height: 4 * u), color: 0x141d37)
        } else {
            fill(context, CGRect(x: g.x(0.80), y: skyY - 3 * u, width: 6 * u, height: 6 * u), color: 0xffdf78)
            for fraction in [0.18, 0.39, 0.67] {
                fill(context, CGRect(x: g.x(fraction), y: skyY - u, width: 13 * u, height: u), color: 0xe5f3fc)
                fill(context, CGRect(x: g.x(fraction) + 3 * u, y: skyY, width: 7 * u, height: u), color: 0xe5f3fc)
            }
        }
        let hills = [7, 10, 13, 16, 13, 10, 7, 11, 14, 13, 10, 6, 9, 12, 9, 7]
        for (index, height) in hills.enumerated() {
            let start = Double(index) / Double(hills.count)
            let end = Double(index + 1) / Double(hills.count)
            fill(context, CGRect(x: g.x(start), y: g.rail, width: g.x(end) - g.x(start) + 0.25,
                                 height: CGFloat(height) * u), color: isNight ? 0x283b55 : 0x5e9c82)
        }
        fill(context, CGRect(x: g.area.minX, y: g.area.minY, width: g.area.width,
                             height: g.rail - g.area.minY + 4 * u), color: isNight ? 0x233d35 : 0x5d9749)
        let strideWidth = 9 * u
        for x in stride(from: g.area.minX, to: g.area.maxX, by: strideWidth) {
            fill(context, CGRect(x: x, y: g.area.minY + u, width: 5 * u, height: 1.2 * u),
                 color: isNight ? 0x345246 : 0x91bd67)
            fill(context, CGRect(x: x + u, y: g.rail - 1.5 * u, width: 2 * u, height: 3 * u), color: 0x442f36)
        }
        fill(context, CGRect(x: g.area.minX, y: g.rail, width: g.area.width, height: u), color: 0x9fa7ab)
    }

    private func drawStation(_ g: Geometry, _ context: CGContext) {
        let u = g.unit
        let station = g.station
        let base = station.minY
        fill(context, CGRect(x: station.minX - 4 * u, y: g.rail + u, width: station.width + 8 * u,
                             height: 2 * u), color: isNight ? 0x677389 : 0xc6b395)
        fill(context, CGRect(x: station.minX, y: base, width: station.width, height: 9 * u),
             color: isNight ? 0x514459 : 0xf4c999)
        fill(context, CGRect(x: station.minX - 2 * u, y: base + 9 * u, width: station.width + 4 * u,
                             height: 2 * u), color: isNight ? 0xb4676a : 0xc15e49)
        fill(context, CGRect(x: station.minX + u, y: base + 11 * u, width: station.width - 2 * u,
                             height: 2 * u), color: isNight ? 0x8d4d61 : 0xda7656)
        for offset in [5, 27] {
            fill(context, CGRect(x: station.minX + CGFloat(offset) * u, y: base + 3 * u,
                                 width: 6 * u, height: 4 * u), color: isNight ? 0xffce72 : 0x4d7d92)
        }
        fill(context, CGRect(x: station.midX - 3 * u, y: base, width: 6 * u,
                             height: 6 * u), color: isNight ? 0x302836 : 0x755953)
        let lamp: UInt32 = simulation.boardingProgress != nil ? 0x81eda4 : (simulation.stopRequested ? 0xffcc6a : 0xb7c6c9)
        fill(context, CGRect(x: station.maxX + 5 * u, y: g.rail + 3 * u, width: u,
                             height: 7 * u), color: 0x293740)
        fill(context, CGRect(x: station.maxX + 4 * u, y: g.rail + 10 * u, width: 3 * u,
                             height: 3 * u), color: lamp)
    }

    private func drawTrain(_ g: Geometry, _ context: CGContext) {
        if case .inTunnel = simulation.phase { return }
        let u = g.unit
        let train = g.train(at: simulation.position)
        let facingLeft = simulation.heading == .left
        PixelTrain.draw(in: train, facingLeft: facingLeft, showTrail: false,
                        doorOpen: simulation.boardingProgress.map { $0 < 0.88 } ?? false)
        if headlightIsOn {
            let front = train.midX + (facingLeft ? -14 : 14) * u
            fill(context, CGRect(x: front - u, y: train.midY, width: 3 * u, height: 2 * u), color: 0xffdd70)
            for index in 1...3 {
                let x = front + CGFloat(index) * (facingLeft ? -3 : 3) * u
                fill(context, CGRect(x: x, y: train.midY + CGFloat(index) * u, width: u, height: u), color: 0xffedaf)
            }
        }
        if let progress = simulation.boardingProgress {
            for index in 0..<3 {
                let step = (progress - Double(index) * 0.14) * 1.9
                guard step >= 0, step < 1 else { continue }
                let door = train.midX + (facingLeft ? 3 : -3) * u
                let x = door + (Double(index) * 3 + 9) * u * (1 - step)
                fill(context, CGRect(x: x, y: g.rail + 6 * u, width: 2 * u, height: 2 * u), color: 0xf4c4a0)
                fill(context, CGRect(x: x - u, y: g.rail + 3 * u, width: 3 * u, height: 3 * u),
                     color: [0x7857a6, 0x4491a6, 0xda7067][index])
            }
        }
    }

    private func drawTunnel(_ g: Geometry, _ context: CGContext, left: Bool) {
        let u = g.unit
        let width = 23 * u
        let x = left ? g.area.minX : g.area.maxX - width
        let wall: UInt32 = isNight ? 0x303747 : 0x657670
        fill(context, CGRect(x: x, y: g.rail - 2 * u, width: width, height: 16 * u), color: wall)
        fill(context, CGRect(x: x + 2 * u, y: g.rail + 14 * u, width: width - 4 * u,
                             height: 3 * u), color: wall)
        let mouth = x + (left ? 0 : 4 * u)
        fill(context, CGRect(x: mouth, y: g.rail - u, width: width - 4 * u, height: 11 * u), color: 0x152126)
        fill(context, CGRect(x: mouth + 2 * u, y: g.rail + 10 * u, width: width - 8 * u,
                             height: 2 * u), color: 0x152126)
    }

    private func fill(_ context: CGContext, _ rect: CGRect, color: UInt32) {
        let red = CGFloat((color >> 16) & 0xff) / 255
        let green = CGFloat((color >> 8) & 0xff) / 255
        let blue = CGFloat(color & 0xff) / 255
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(rect)
    }

    private static func hornWave() -> Data {
        let sampleRate = 22050
        let count = sampleRate / 3
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wave.append(contentsOf: $0) }
        }
        append(UInt32(36 + count * 2))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        append(UInt32(count * 2))
        for index in 0..<count {
            let time = Double(index) / Double(sampleRate)
            let envelope = min(1, time / 0.035, (1.0 / 3 - time) / 0.09)
            let chord = 0.16 * sin(2 * .pi * 330 * time) + 0.09 * sin(2 * .pi * 440 * time)
            append(Int16(chord * envelope * 32767))
        }
        return wave
    }
}
