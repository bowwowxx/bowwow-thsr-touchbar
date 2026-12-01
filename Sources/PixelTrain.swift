import AppKit

enum PixelTrain {
    static let orange = NSColor(srgbRed: 1, green: 0.43, blue: 0.18, alpha: 1)
    private static let sprite = [
        "..................",
        "....wwwwwwww......",
        "..wwwwwwwwwwww....",
        "..wddwddwddwddww..",
        ".wwwwwwwwwwwwwwww.",
        ".ooooooooooooooooo",
        ".wwwwwwwwwwwwwwww.",
        "....dd.......dd...",
        ".................."
    ]

    static func draw(in rectangle: CGRect, frame: Int = 0, monochrome: Bool = false,
                     facingLeft: Bool = false, showTrail: Bool = true, doorOpen: Bool = false) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let pixel = floor(min(rectangle.width / 18, rectangle.height / 9) * 2) / 2
        guard pixel > 0 else { return }
        let start = CGPoint(x: rectangle.midX - 9 * pixel, y: rectangle.midY - 4.5 * pixel)
        context.saveGState()
        context.setShouldAntialias(false)
        if facingLeft {
            context.translateBy(x: 2 * rectangle.midX, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        for (row, pixels) in sprite.enumerated() {
            for (column, color) in pixels.enumerated() where color != "." {
                if monochrome && color == "d" && row != 7 { continue }
                let ink: NSColor
                if monochrome { ink = .black }
                else if color == "o" { ink = orange }
                else if color == "d" { ink = row == 7 ? .lightGray : NSColor(srgbRed: 0.15, green: 0.20, blue: 0.26, alpha: 1) }
                else { ink = .white }
                context.setFillColor(ink.cgColor)
                context.fill(CGRect(x: start.x + CGFloat(column) * pixel, y: start.y + CGFloat(8 - row) * pixel,
                    width: pixel, height: pixel))
            }
        }
        if doorOpen && !monochrome {
            context.setFillColor(red: 0.11, green: 0.16, blue: 0.20, alpha: 1)
            context.fill(CGRect(x: start.x + 7 * pixel, y: start.y + 2 * pixel, width: 2 * pixel, height: 4 * pixel))
        }
        if !monochrome && showTrail {
            context.setFillColor(orange.withAlphaComponent(0.6).cgColor)
            for column in stride(from: frame % 4, to: 18, by: 4) {
                context.fill(CGRect(x: start.x + CGFloat(column) * pixel, y: start.y, width: 2 * pixel, height: pixel / 2))
            }
        }
        context.restoreGState()
    }

    static func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 23, height: 17), flipped: false) { rect in
            draw(in: rect, monochrome: true)
            return true
        }
        image.isTemplate = true
        return image
    }
}
