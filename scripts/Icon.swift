import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for side in [16,32,128,256,512] {
    for scale in 1...2 {
        let n = side * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(n) / 1024)
        transform.concat()
        let rect = NSRect(x: 96,y: 96,width: 832,height: 832)
        let square = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.shadowBlurRadius = CGFloat(n) * 0.025
        shadow.shadowOffset = NSSize(width: 0,height: -CGFloat(n) * 0.013)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.systemBlue.setFill()
        square.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(srgbRed: 0.07,green: 0.24,blue: 0.84,alpha: 1),
                   ending: NSColor(srgbRed: 0.25,green: 0.75,blue: 1,alpha: 1))!.draw(in: square, angle: 70)
        let config = NSImage.SymbolConfiguration(pointSize: 420, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        let sign = NSImage(systemSymbolName:"signature", accessibilityDescription:nil)!.withSymbolConfiguration(config)!
        let h = 630 * sign.size.height / sign.size.width
        sign.draw(in: NSRect(x: 197,y: 512-h/2,width: 630,height: h))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(side)x\(side)" + (scale == 1 ? "" : "@2x") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
