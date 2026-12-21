// Génère icon/AppIcon.icns : swift icon/make-icon.swift (depuis la racine du repo).
// Squircle sombre (grille macOS : 824 px dans 1024) + anneau de progression vert néon, comme la ligne de la barre de menus.
import AppKit

let canvas: CGFloat = 1024
let body: CGFloat = 824
let inset = (canvas - body) / 2

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// Superellipse (coins continus, proche du squircle Apple).
func squircle(_ rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let p = CGMutablePath(), cx = rect.midX, cy = rect.midY, a = rect.width / 2, b = rect.height / 2
    for i in 0...720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func render(size px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let k = CGFloat(px) / canvas
    ctx.scaleBy(x: k, y: k)

    // Ombre portée légère, comme les icônes système.
    let shape = squircle(CGRect(x: inset, y: inset, width: body, height: body))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(color(0x0b0f0d)); ctx.fillPath()
    ctx.restoreGState()

    // Fond : dégradé sombre légèrement teinté de vert.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x1c2a22), color(0x070a08)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: inset + body), end: CGPoint(x: 512, y: inset), options: [])
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x22c55e, 0.22), color(0x22c55e, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 476), startRadius: 0, endCenter: CGPoint(x: 512, y: 476), endRadius: 380, options: [])

    let center = CGPoint(x: 512, y: 476), r: CGFloat = 250, w: CGFloat = 64
    // Piste de l'anneau.
    ctx.setLineWidth(w); ctx.setLineCap(.round)
    ctx.setStrokeColor(color(0xffffff, 0.08))
    ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: false); ctx.strokePath()

    // Arc de progression : part de midi, sens horaire, ~70 %.
    let start = CGFloat.pi / 2, end = start - 0.7 * 2 * .pi
    let arc = CGMutablePath(); arc.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: true)
    let stroked = arc.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 50, color: color(0x4ade80, 0.9))
    ctx.addPath(stroked); ctx.setFillColor(color(0x22c55e)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(stroked); ctx.clip()
    let neon = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x15803d), color(0x22c55e), color(0x86efac)] as CFArray, locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(neon, start: CGPoint(x: center.x + r, y: center.y + r), end: CGPoint(x: center.x - r, y: center.y - r), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Tête lumineuse au bout de l'arc.
    let head = CGPoint(x: center.x + r * cos(end), y: center.y + r * sin(end))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: color(0xbbf7d0, 1))
    ctx.setFillColor(color(0xf0fdf4))
    ctx.fillEllipse(in: CGRect(x: head.x - w * 0.42, y: head.y - w * 0.42, width: w * 0.84, height: w * 0.84))
    ctx.restoreGState()

    // Bouton du chronomètre en haut.
    ctx.setFillColor(color(0x22c55e))
    let crown = CGPath(roundedRect: CGRect(x: 512 - 44, y: center.y + r + w / 2 + 26, width: 88, height: 46), cornerWidth: 16, cornerHeight: 16, transform: nil)
    ctx.addPath(crown); ctx.fillPath()
    ctx.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! task.run(); task.waitUntilExit()
try! render(size: 1024).write(to: out.deletingPathExtension().appendingPathExtension("png"))
print("OK -> \(out.path)")
