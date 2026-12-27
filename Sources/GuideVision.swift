import Foundation
import Vision
import ImageIO
import CoreGraphics

/// Coordinates are normalized to the 1280x720 video, never to a desktop.
struct GuideFocus: Equatable {
    let picker: Bool
    let top: Int
    let bottom: Int
    var middle: Int { (top + bottom) / 2 }
    func contains(_ y: Int) -> Bool { y > top + 7 && y < bottom - 7 }
}

struct GuideImage {
    let image: CGImage
    private var rgba = [UInt8](repeating: 0, count: 1280 * 720 * 4)
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == 1280, props[kCGImagePropertyPixelHeight] as? Int == 720,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.image = image
        let ok = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: 1280, height: 720, bitsPerComponent: 8,
                bytesPerRow: 1280 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
            return true
        }
        if !ok { return nil }
    }

    struct Color {
        let r: Int, g: Int, b: Int
        func distance(_ c: Color) -> Int { abs(r - c.r) + abs(g - c.g) + abs(b - c.b) }
        var accent: Bool { max(r,g,b) >= 85 && (max(r,g,b) - min(r,g,b) > 36 || min(r,g,b) > 166) }
    }

    func color(_ x: Int, _ y: Int) -> Color {
        let i = (y * 1280 + x) * 4
        return Color(r: Int(rgba[i]), g: Int(rgba[i+1]), b: Int(rgba[i+2]))
    }

    // Accept one complete, high-contrast outline only. Its horizontal edges
    // must share a color and be joined on both sides. No assumption that the
    // Xbox accent is green. Ambiguous, inset or incomplete boxes fail closed.
    func focus() -> GuideFocus? {
        var rows = [(Int, Color)]()
        for y in 74...694 {
            let c = color(180, y)
            guard c.accent else { continue }
            var matches = 0, contrast = 0
            for x in stride(from: 134, through: 385, by: 7) {
                guard c.distance(color(x, y)) < 56 else { continue }
                matches += 1
                if c.distance(color(x, y-6)) > 72 && c.distance(color(x, y+6)) > 72 { contrast += 1 }
            }
            if matches >= 33 && contrast >= 24 { rows.append((y, c)) }
        }
        var bands = [[(Int, Color)]]()
        for edge in rows {
            if let last = bands.last?.last, edge.0 - last.0 <= 2 {
                bands[bands.count-1].append(edge)
            } else { bands.append([edge]) }
        }
        let edges = bands.filter { (2...8).contains($0.count) }.map { $0[$0.count/2] }
        guard edges.count == 2, edges[0].1.distance(edges[1].1) < 70 else { return nil }
        let top = edges[0].0, bottom = edges[1].0
        guard (38...115).contains(bottom - top) else { return nil }
        func side(_ xs: ClosedRange<Int>) -> Bool {
            xs.contains { x in
                var n = 0
                for y in stride(from: top+7, through: bottom-7, by: 3) {
                    if color(x, y).distance(edges[0].1) < 85 { n += 1 }
                }
                return n >= (bottom - top - 14) / 4
            }
        }
        let outer = side(30...78) && side(390...424)
        let inner = side(90...127) && side(435...478)
        guard outer != inner else { return nil }
        return GuideFocus(picker: inner, top: top, bottom: bottom)
    }
}
