import AppKit
import SwiftUI

/// Album art plus the colors the equalizer bars take from it.
final class Cover {
    let image: NSImage
    let colors: [Color]

    init(_ cgImage: CGImage) {
        image = NSImage(cgImage: cgImage, size: .zero)
        colors = Self.palette(of: cgImage)
    }

    /// The strongest hue and, if there is one, a clearly different second hue.
    /// Colorless covers give light grays. All results are bright enough to see on black.
    static func palette(of image: CGImage) -> [Color] {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none // Blending would wash out thin shapes.
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        let gray = [Color(white: 0.95), Color(white: 0.6)]
        guard drawn else { return gray }

        struct Bucket { var weight = 0.0, r = 0.0, g = 0.0, b = 0.0 }
        let count = 18
        var buckets = [Bucket](repeating: Bucket(), count: count)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let (h, s, v) = hsv(r, g, b)
            guard s > 0.2, v > 0.15 else { continue }
            let weight = s * s * v
            let k = min(count - 1, Int(h * Double(count)))
            buckets[k].weight += weight
            buckets[k].r += r * weight; buckets[k].g += g * weight; buckets[k].b += b * weight
        }
        let ranked = buckets.indices.sorted { buckets[$0].weight > buckets[$1].weight }
        guard let first = ranked.first, buckets[first].weight > Double(side * side) * 0.01 else { return gray }

        func color(_ k: Int, dimmed: Bool = false) -> Color {
            let q = buckets[k]
            let (h, s, v) = hsv(q.r / q.weight, q.g / q.weight, q.b / q.weight)
            // Saturated blues look dark on black, so cap saturation as well as lifting brightness.
            return Color(hue: h, saturation: min(s, 0.75), brightness: dimmed ? 0.65 : max(v, 0.85))
        }
        let second = ranked.dropFirst().first {
            let gap = abs($0 - first)
            return min(gap, count - gap) >= 2 && buckets[$0].weight > buckets[first].weight * 0.15
        }
        return [color(first), second.map { color($0) } ?? color(first, dimmed: true)]
    }

    private static func hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let high = max(r, g, b), range = high - min(r, g, b)
        guard range > 0 else { return (0, 0, high) }
        let h = high == r ? (g - b) / range : high == g ? (b - r) / range + 2 : (r - g) / range + 4
        return ((h < 0 ? h + 6 : h) / 6, range / high, high)
    }
}
