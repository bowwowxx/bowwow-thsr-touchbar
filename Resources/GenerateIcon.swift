import AppKit

@main
enum GenerateIcon {
    static func main() throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for size in [16, 32, 128, 256, 512] {
            for multiplier in [1, 2] {
                let pixels = size * multiplier
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let unit = CGFloat(pixels)
                let tile = CGRect(x: unit * 0.08, y: unit * 0.08, width: unit * 0.84, height: unit * 0.84)
                NSColor(srgbRed: 0.065, green: 0.073, blue: 0.09, alpha: 1).setFill()
                NSBezierPath(roundedRect: tile, xRadius: unit * 0.17, yRadius: unit * 0.17).fill()
                PixelTrain.draw(in: CGRect(x: unit * 0.13, y: unit * 0.27, width: unit * 0.74, height: unit * 0.46))
                NSGraphicsContext.restoreGraphicsState()
                let name = "icon_\(size)x\(size)\(multiplier == 2 ? "@2x" : "").png"
                let data = bitmap.representation(using: .png, properties: [:])!
                try data.write(to: destination.appendingPathComponent(name))
            }
        }
    }
}
