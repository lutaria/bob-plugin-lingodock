import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
func draw(_ size: Int, _ destination: URL) throws {
  let bmp = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  let ctx = NSGraphicsContext(bitmapImageRep: bmp)!
  NSGraphicsContext.current = ctx
  let k = CGFloat(size) / 1024
  ctx.cgContext.scaleBy(x: k, y: k)
  func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
  }
  let bg = NSBezierPath(
    roundedRect: NSRect(x: 62, y: 62, width: 900, height: 900), xRadius: 215, yRadius: 215)
  NSGradient(starting: rgb(38, 28, 116), ending: rgb(92, 100, 248))!.draw(in: bg, angle: 70)
  let bridge = NSBezierPath()
  bridge.move(to: NSPoint(x: 247, y: 340))
  bridge.curve(
    to: NSPoint(x: 777, y: 340), controlPoint1: NSPoint(x: 255, y: 742),
    controlPoint2: NSPoint(x: 769, y: 742))
  bridge.lineCapStyle = .round
  bridge.lineWidth = 89
  NSColor.white.setStroke()
  bridge.stroke()
  rgb(101, 249, 219).setFill()
  NSBezierPath(ovalIn: NSRect(x: 450, y: 290, width: 124, height: 124)).fill()
  let bar = NSBezierPath()
  bar.move(to: NSPoint(x: 302, y: 709))
  bar.line(to: NSPoint(x: 722, y: 709))
  bar.lineWidth = 60
  bar.lineCapStyle = .round
  bar.stroke()
  NSGraphicsContext.restoreGraphicsState()
  try bmp.representation(using: .png, properties: [:])!.write(to: destination)
}
for n in [16, 32, 128, 256, 512] {
  for factor in 1...2 {
    try draw(
      n * factor, dir.appendingPathComponent("icon_\(n)x\(n)" + (factor == 2 ? "@2x" : "") + ".png")
    )
  }
}
