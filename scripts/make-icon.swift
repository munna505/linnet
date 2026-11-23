import AppKit
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: 100, dy: 100)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 1).setFill(); bg.fill()
NSColor(red: 0.12, green: 0.13, blue: 0.18, alpha: 1).setStroke(); bg.lineWidth = 6; bg.stroke()
let c = CGPoint(x: size/2, y: size/2)
let coral = NSColor(red: 0.878, green: 0.541, blue: 0.424, alpha: 1)
let amber = NSColor(red: 0.949, green: 0.722, blue: 0.502, alpha: 1)
for i in 0..<8 {
  let a = Double(i) / 8 * 2 * .pi
  let len = i % 2 == 0 ? 270.0 : 210.0
  let w = 80.0
  ctx.saveGState()
  ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: a)
  let p = NSBezierPath(roundedRect: CGRect(x: -w/2, y: 50, width: w, height: len), xRadius: w/2, yRadius: w/2)
  (i % 2 == 0 ? coral : amber).withAlphaComponent(i % 2 == 0 ? 1 : 0.8).setFill(); p.fill()
  ctx.restoreGState()
}
amber.setFill(); NSBezierPath(ovalIn: CGRect(x: c.x-60, y: c.y-60, width: 120, height: 120)).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
