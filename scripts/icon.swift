// Draws the app icon: a keycap with light spilling from under it.
import AppKit
let out = CommandLine.arguments[1]
for (px, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let t = NSAffineTransform(); t.scale(by: Double(px) / 1024); t.concat()
  let c = NSGraphicsContext.current!.cgContext
  func rgb(_ v: UInt32) -> NSColor { NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1) }
  let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
  NSGradient(starting: rgb(0x1B2A38), ending: rgb(0x0C131B))!.draw(in: body, angle: -90)
  body.addClip()
  let glow = NSGradient(colors: [rgb(0x00D0FF), rgb(0x00D0FF).withAlphaComponent(0)])!
  glow.draw(fromCenter: NSPoint(x: 512, y: 430), radius: 0, toCenter: NSPoint(x: 512, y: 430), radius: 430, options: [])
  c.setShadow(offset: CGSize(width: 0, height: -14 * Double(px) / 1024), blur: 40 * Double(px) / 1024, color: NSColor.black.withAlphaComponent(0.45).cgColor)
  let cap = NSBezierPath(roundedRect: NSRect(x: 282, y: 270, width: 460, height: 460), xRadius: 96, yRadius: 96)
  rgb(0xC6D3DF).setFill(); cap.fill()
  c.setShadow(offset: .zero, blur: 0, color: nil)
  let top = NSBezierPath(roundedRect: NSRect(x: 326, y: 338, width: 372, height: 362), xRadius: 72, yRadius: 72)
  NSGradient(starting: rgb(0xFFFFFF), ending: rgb(0xE6EDF3))!.draw(in: top, angle: -90)
  // Shark fin
  let fin = NSBezierPath()
  fin.move(to: NSPoint(x: 408, y: 434))
  fin.curve(to: NSPoint(x: 584, y: 614), controlPoint1: NSPoint(x: 440, y: 540), controlPoint2: NSPoint(x: 500, y: 604))
  fin.curve(to: NSPoint(x: 618, y: 434), controlPoint1: NSPoint(x: 552, y: 552), controlPoint2: NSPoint(x: 560, y: 482))
  fin.close(); rgb(0x0F2230).setFill(); fin.fill()
  NSGraphicsContext.restoreGraphicsState()
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(out)/icon_\(name).png"))
}
