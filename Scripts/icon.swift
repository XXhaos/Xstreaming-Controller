import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: 1)
}
for points in [16, 32, 128, 256, 512] {
    for resolution in [1, 2] {
        let size = points * resolution
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let gc = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let scale = CGFloat(size) / 1024
        gc.cgContext.scaleBy(x: scale, y: scale)
        let bg = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 198, yRadius: 198)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.shadowOffset = NSSize(width: 0, height: -15)
        shadow.shadowBlurRadius = 26
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        color(74,196,113).setFill()
        bg.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: color(192,252,189), ending: color(63,199,134))!.draw(in: bg, angle: -68)
        let pad = NSBezierPath()
        pad.move(to: NSPoint(x: 348, y: 708))
        pad.curve(to: NSPoint(x: 186, y: 390), controlPoint1: NSPoint(x: 245, y: 708), controlPoint2: NSPoint(x: 201, y: 566))
        pad.curve(to: NSPoint(x: 345, y: 311), controlPoint1: NSPoint(x: 171, y: 257), controlPoint2: NSPoint(x: 256, y: 218))
        pad.line(to: NSPoint(x: 431, y: 402))
        pad.line(to: NSPoint(x: 593, y: 402))
        pad.line(to: NSPoint(x: 679, y: 311))
        pad.curve(to: NSPoint(x: 838, y: 390), controlPoint1: NSPoint(x: 768, y: 218), controlPoint2: NSPoint(x: 853, y: 257))
        pad.curve(to: NSPoint(x: 676, y: 708), controlPoint1: NSPoint(x: 823, y: 566), controlPoint2: NSPoint(x: 779, y: 708))
        pad.close()
        NSGradient(starting: color(41,71,65), ending: color(13,30,31))!.draw(in: pad, angle: -90)
        color(198,255,204).setFill()
        for rect in [NSRect(x: 282,y: 538,width: 164,height: 48), NSRect(x: 340,y: 480,width: 48,height: 164)] {
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
        }
        NSBezierPath(ovalIn: NSRect(x: 581,y: 492,width: 76,height: 76)).fill()
        NSBezierPath(ovalIn: NSRect(x: 670,y: 574,width: 76,height: 76)).fill()
        gc.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (resolution == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
