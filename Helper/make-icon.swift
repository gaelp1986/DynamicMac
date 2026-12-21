// Draws the app icon: a porcelain squircle with the Mac's notch cut into its top edge.
// Run with: swift Helper/make-icon.swift   (writes Resources/AppIcon.icns)
import AppKit

func squircle(_ r: CGRect) -> CGPath {
    // A superellipse, close to the continuous corners of macOS icons.
    let p = CGMutablePath(), n = 5.0, a = r.width / 2, b = r.height / 2
    for i in 0...720 {
        let t = Double(i) / 720 * 2 * .pi, c = cos(t), s = sin(t)
        let x = r.midX + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = r.midY + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px) / 1024
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s, y: s)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824), path = squircle(body)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: CGColor(gray: 0, alpha: 0.28))
    ctx.addPath(path); ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.94, blue: 0.92, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let porcelain = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(srgbRed: 0.984, green: 0.976, blue: 0.960, alpha: 1),
        CGColor(srgbRed: 0.905, green: 0.890, blue: 0.862, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(porcelain, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // The notch, flush with the top edge, with the small inward curves a real notch has where it meets the bezel.
    let top: CGFloat = 930, l: CGFloat = 362, r: CGFloat = 662, bottom: CGFloat = 834, f: CGFloat = 18, c: CGFloat = 46
    let notch = CGMutablePath()
    notch.move(to: CGPoint(x: l - f, y: top))
    notch.addQuadCurve(to: CGPoint(x: l, y: top - f - 6), control: CGPoint(x: l, y: top))
    notch.addLine(to: CGPoint(x: l, y: bottom + c))
    notch.addArc(tangent1End: CGPoint(x: l, y: bottom), tangent2End: CGPoint(x: l + c, y: bottom), radius: c)
    notch.addArc(tangent1End: CGPoint(x: r, y: bottom), tangent2End: CGPoint(x: r, y: bottom + c), radius: c)
    notch.addLine(to: CGPoint(x: r, y: top - f - 6))
    notch.addQuadCurve(to: CGPoint(x: r + f, y: top), control: CGPoint(x: r, y: top))
    notch.closeSubpath()
    ctx.addPath(notch); ctx.setFillColor(CGColor(srgbRed: 0.035, green: 0.035, blue: 0.04, alpha: 1)); ctx.fillPath()
    // The camera, barely there.
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: 512 - 11, y: 874 - 11, width: 22, height: 22))
    ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.23, blue: 0.30, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: 512 - 4, y: 877 - 4, width: 7, height: 7))
    ctx.restoreGState()

    // A hairline edge, so the light icon holds its shape on a white desktop.
    ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.10)); ctx.setLineWidth(2); ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns")
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]; try! p.run(); p.waitUntilExit()
try! render(1024).write(to: out.deletingPathExtension().appendingPathExtension("png"))
print("Wrote \(out.path)")
