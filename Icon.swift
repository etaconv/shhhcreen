import AppKit

// Render a monitor with a mint switch at each macOS icon scale.
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let ratio = CGFloat(pixels) / 1024
        NSGraphicsContext.current?.cgContext.scaleBy(x: ratio, y: ratio)
        func rect(_ left: CGFloat, _ bottom: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x: left, y: bottom, width: width, height: height), xRadius: radius, yRadius: radius)
        }
        let bg = rect(100, 100, 824, 824, 190)
        NSGradient(starting: NSColor(srgbRed: 0.15, green: 0.37, blue: 0.91, alpha: 1),
                   ending: NSColor(srgbRed: 0.04, green: 0.09, blue: 0.34, alpha: 1))!.draw(in: bg, angle: -70)
        NSColor.white.set()
        let display = rect(224, 351, 576, 406, 60)
        display.lineWidth = 48
        display.stroke()
        rect(488, 258, 48, 86, 0).fill()
        rect(380, 237, 264, 44, 22).fill()
        NSColor(srgbRed: 0.15, green: 0.86, blue: 0.70, alpha: 1).setFill()
        rect(354, 465, 316, 178, 89).fill()
        NSColor.white.setFill()
        rect(514, 487, 134, 134, 67).fill()
        NSGraphicsContext.restoreGraphicsState()
        let file = "build/Shhhcreen.iconset/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
    }
}
