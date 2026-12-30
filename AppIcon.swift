import AppKit
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let canvas = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = canvas
        let factor = CGFloat(pixels) / 1024
        canvas.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100,y: 100,width: 824,height: 824), xRadius: 187, yRadius: 187)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 26 * factor
        shadow.shadowOffset = NSSize(width: 0, height: -14 * factor)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.set()
        NSColor.black.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        let top = NSColor(srgbRed: 0.18, green: 0.69, blue: 0.85, alpha: 1)
        let bottom = NSColor(srgbRed: 0.09, green: 0.22, blue: 0.68, alpha: 1)
        NSGradient(starting: bottom, ending: top)!.draw(in: tile, angle: 62)
        NSColor.white.withAlphaComponent(0.35).setStroke()
        tile.lineWidth = 6
        tile.stroke()
        if base >= 32 {
            for size in [550,650,750] {
                let box = NSRect(x: (1024-size)/2, y: (1024-size)/2, width: size, height: size)
                let circle = NSBezierPath(ovalIn: box)
                NSColor.white.withAlphaComponent(0.13).setStroke()
                circle.lineWidth = 6
                circle.stroke()
            }
        }
        let glyph = NSBezierPath()
        glyph.appendOval(in: NSRect(x: 36,y: -158,width: 316,height: 316))
        glyph.appendOval(in: NSRect(x: 153,y: -52,width: 104,height: 104))
        glyph.windingRule = .evenOdd
        let shaft = NSBezierPath(roundedRect: NSRect(x: -279,y: -52,width: 332,height: 104), xRadius: 27, yRadius: 27)
        for x in [-279, -148] {
            shaft.appendRoundedRect(NSRect(x: x, y: -142, width: 83, height: 136), xRadius: 22, yRadius: 22)
        }
        canvas.cgContext.translateBy(x: 489, y: 478)
        canvas.cgContext.rotate(by: .pi / 4)
        NSColor.white.setFill()
        glyph.fill()
        shaft.fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try bitmap.representation(using: .png, properties: [:])!.write(to:
            output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}
