import AppKit
// Renders Linnet's app icon: a round geometric songbird with a coral breast, perched, on a dark tile.
// Usage: swift scripts/make-icon.swift <out.iconset>   (then: iconutil -c icns <out.iconset>)
// Every iconset size is drawn natively from the vector shapes rather than downsampled from 1024 px.
// At 16 and 32 px the bird is drawn larger, and the eye, beak and perch get minimum pixel sizes and
// pixel-grid snapping so they stay legible instead of blurring away.
// Shapes are laid out in a unit square with y pointing down.
func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
}

func render(_ px: Int) -> CGImage {
    let s = CGFloat(px)
    let tiny = px <= 16, small = px <= 32
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: s); ctx.scaleBy(x: s, y: -s)
    func fill(_ p: CGPath, _ c: CGColor) { ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath() }
    func snapEdge(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
    func snapCenter(_ v: CGFloat) -> CGFloat { ((v * s - 0.5).rounded() + 0.5) / s }

    // Tile, with its edges on whole pixels
    let inset = max(1, floor(0.098 * s)) / s
    let tileRect = CGRect(x: inset, y: inset, width: 1 - 2 * inset, height: 1 - 2 * inset)
    let corner = tileRect.width * 0.224
    let tile = CGPath(roundedRect: tileRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.saveGState(); ctx.addPath(tile); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [col(0x1E2A33), col(0x0E141A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0.5, y: 0.1), end: CGPoint(x: 0.5, y: 0.9), options: [])
    ctx.restoreGState()
    if px >= 64 { ctx.addPath(tile); ctx.setStrokeColor(col(0xFFFFFF, 0.08)); ctx.setLineWidth(0.006); ctx.strokePath() }

    // The bird is scaled up about its own centre at small sizes so it covers more pixels.
    let k: CGFloat = tiny ? 1.15 : small ? 1.1 : 1
    let c = CGPoint(x: 0.495, y: 0.52)
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + (x - c.x) * k, y: c.y + (y - c.y) * k) }

    // Perch (drawn first, in tile space, so its top and thickness land on whole pixels)
    let perchH = max(1, (0.03 * k * s).rounded()) / s
    let perchY = snapEdge(P(0, 0.755).y)
    let perch = CGRect(x: P(0.22, 0).x, y: perchY, width: P(0.72, 0).x - P(0.22, 0).x, height: perchH)
    fill(CGPath(roundedRect: perch, cornerWidth: perchH / 2, cornerHeight: perchH / 2, transform: nil),
         col(small ? 0x8494A0 : 0x5A6A75))

    ctx.saveGState()
    ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -c.x, y: -c.y)
    let slate = col(0xC9D6DF), coral = col(0xE08A6C)
    // Tail
    let tail = CGMutablePath(); tail.move(to: CGPoint(x: 0.56, y: 0.60))
    tail.addQuadCurve(to: CGPoint(x: 0.80, y: 0.77), control: CGPoint(x: 0.70, y: 0.62))
    tail.addQuadCurve(to: CGPoint(x: 0.52, y: 0.70), control: CGPoint(x: 0.66, y: 0.76)); tail.closeSubpath()
    fill(tail, col(0x8FA3B0))
    // Body + head
    fill(circle(0.47, 0.55, 0.20), slate)
    fill(circle(0.37, 0.37, 0.12), slate)
    // Coral breast and throat, clipped to body/head
    ctx.saveGState(); ctx.addPath(circle(0.47, 0.55, 0.20)); ctx.clip(); fill(circle(0.33, 0.58, 0.16), coral); ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(circle(0.37, 0.37, 0.12)); ctx.clip(); fill(circle(0.30, 0.47, 0.08), coral); ctx.restoreGState()
    // Wing (a touch darker when small, so it separates from the body)
    let wing = CGMutablePath(); wing.move(to: CGPoint(x: 0.42, y: 0.50))
    wing.addCurve(to: CGPoint(x: 0.72, y: 0.66), control1: CGPoint(x: 0.55, y: 0.40), control2: CGPoint(x: 0.72, y: 0.50))
    wing.addCurve(to: CGPoint(x: 0.42, y: 0.50), control1: CGPoint(x: 0.60, y: 0.70), control2: CGPoint(x: 0.46, y: 0.62))
    fill(wing, col(small ? 0x6E8393 : 0x7E92A0))
    // Beak, enlarged about its base when small
    let b: CGFloat = tiny ? 1.6 : small ? 1.3 : 1
    let base = CGPoint(x: 0.268, y: 0.375)
    func B(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + (x - base.x) * b, y: base.y + (y - base.y) * b) }
    let beak = CGMutablePath(); beak.move(to: B(0.265, 0.35)); beak.addLine(to: B(0.19, 0.385))
    beak.addLine(to: B(0.27, 0.40)); beak.closeSubpath()
    fill(beak, col(small ? 0xF2B880 : 0xE9B872))
    ctx.restoreGState()

    // Eye, in tile space: never smaller than ~1.6 px across, centred on a pixel when small
    let e = P(0.345, 0.35)
    let eyeR = max(0.022 * k, 0.8 / s)
    let ex = small ? snapCenter(e.x) : e.x, ey = small ? snapCenter(e.y) : e.y
    fill(circle(ex, ey, eyeR), col(0x0E141A))
    if px >= 128 { fill(circle(ex + 0.007, ey - 0.007, 0.007), col(0xFFFFFF)) }

    return ctx.makeImage()!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! NSBitmapImageRep(cgImage: render(px)).representation(using: .png, properties: [:])!
        .write(to: out.appendingPathComponent("icon_\(name).png"))
}
