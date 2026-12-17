import ReefCore
import SwiftUI

extension RGB {
  var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
  /// The nearest named swatch, for VoiceOver.
  @MainActor var spoken: String {
    if self == .black { return "off" }
    func far(_ o: RGB) -> Int { [(r, o.r), (g, o.g), (b, o.b)].reduce(0) { $0 + (Int($1.0) - Int($1.1)) * (Int($1.0) - Int($1.1)) } }
    return Swatches.all.min { far($0.1) < far($1.1) }?.0.lowercased() ?? ""
  }
  init(_ c: Color) {
    let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
    func u(_ v: CGFloat) -> UInt8 { UInt8(min(max(v * 255, 0), 255).rounded()) }
    self.init(u(n.redComponent), u(n.greenComponent), u(n.blueComponent))
  }
}

/// Approximates each firmware effect for the on-screen keyboard.
struct EffectPreview {
  var light: Light
  var paint: [RGB]
  var keys: [PhysicalKey]
  var levels = [UInt8](repeating: 0, count: 16)
  var screen = RGB.black

  var animates: Bool {
    light.brightness > 0 && !light.effect.isLive && light.effect != .perKey && !(light.effect == .solid && !light.rainbow)
  }

  private func noise(_ n: Int) -> Double {
    let v = sin(Double(n) * 127.1 + 311.7) * 43758.5453
    return v - v.rounded(.down)
  }

  /// The firmware adds neighbouring levels into eight bars.
  private func music(_ x: Double, _ y: Double, _ level: Double) -> (color: Color, glow: Double) {
    func bar(_ n: Int) -> Double { min(8, Double(levels[n * 2]) + Double(levels[n * 2 + 1])) / 8 }
    let w = KeyLayout.width, h = KeyLayout.height, across = x / w, down = min(max(y / h, 0), 0.999)
    let lit: Bool
    if light.direction == 0 { lit = 1 - down < bar(min(7, Int(across * 8))) + 0.01 } else {
      let v = bar(min(7, Int(down * 8)))
      lit = (light.direction == 1 ? abs(across - 0.5) * 2 : across) < v
    }
    let c = light.rainbow ? Color(hue: across, saturation: 0.85, brightness: 1) : light.color.color
    return (c, lit ? level : 0)
  }

  func color(slot: Int, x: Double, y: Double, time: Double) -> (color: Color, glow: Double) {
    let level = Double(light.brightness) / 4
    if light.effect == .perKey {
      let c = slot < paint.count ? paint[slot] : .black
      return (c.color, max(c.r, c.g, c.b) < 8 ? 0 : level)
    }
    if light.effect == .screen { return (screen.color, max(screen.r, screen.g, screen.b) < 8 ? 0 : level) }
    if light.effect == .music { return music(x, y, level) }
    let t = time * (0.35 + Double(light.speed) * 0.35)
    let cx = KeyLayout.width / 2, cy = KeyLayout.height / 2
    let dx = x - cx, dy = (y - cy) * 1.4
    let dist = (dx * dx + dy * dy).squareRoot()
    let dir = light.direction
    func wave(_ v: Double) -> Double { 0.5 + 0.5 * sin(v) }
    func band(_ v: Double, _ width: Double) -> Double { max(0, 1 - abs(v) / width) }
    func wrap(_ v: Double, _ n: Double) -> Double { let m = v.truncatingRemainder(dividingBy: n); return m < 0 ? m + n : m }

    var hue = x / KeyLayout.width + t * 0.12
    var i = 1.0
    switch light.effect {
    case .solid, .perKey, .screen, .music: break
    case .breathing: i = wave(t * 1.8); hue = t * 0.08
    case .spectrum: hue = t * 0.12
    case .wave:
      let p = [x, -x, y * 2, -y * 2][min(dir, 3)]
      hue = p / KeyLayout.width - t * 0.3
      if !light.rainbow { i = 0.15 + 0.85 * wave(p * 0.7 - t * 3) }
    case .ripple: i = band(wrap(dist - t * 5, 12) - 2, 2); hue = dist / 12
    case .stars: i = pow(wave(t * 2 + noise(slot) * 40), 6); hue = noise(slot + 9)
    case .snake:
      let cols = KeyLayout.width, row = y.rounded(.down)
      let along = dir == 0
        ? row * cols + (Int(row) % 2 == 0 ? x : cols - x)
        : (atan2(dy, dx) / (2 * .pi) + 0.5) * cols + dist * 3
      i = band(wrap(along - t * 14, cols * 6) - 5, 5)
    case .reactive:
      let beat = (t * 1.6).rounded(.down)
      let hit = keys[Int(noise(Int(beat)) * Double(keys.count - 1))]
      i = hit.slot == slot ? 1 - (t * 1.6 - beat) : 0
    case .layers: i = band(wrap(abs(dx) + t * 4, 9) - 2, 2)
    case .sine: i = band(y - (cy + sin(x * 0.7 - t * 3) * 2.6), 1.4)
    case .spring: i = wave((dir == 0 ? -1 : 1) * t * 4 + abs(dx) + abs(dy)); hue = dist / 10 + t * 0.1
    case .neon: i = band(wrap((dir == 0 ? x : -x) - t * 6, KeyLayout.width) - 3, 3)
    case .radiant: i = band(wrap(abs(dy) * 1.5 + abs(dx) * 0.4 - t * 4, 7) - 1.5, 1.5)
    case .loop:
      let a = atan2(dy, dx) / (2 * .pi) * (dir == 0 ? 1 : -1)
      hue = a + t * 0.25; i = light.rainbow ? 1 : 0.1 + 0.9 * wrap(a + t * 0.4, 1)
    case .grid: hue = noise(slot + Int(t * 2)); i = 0.4 + 0.6 * noise(slot + 5 + Int(t * 2))
    case .rain: i = band(wrap(y - t * 5 + noise(Int(x)) * 9, 9) - 1, 1.6); hue = noise(Int(x))
    case .meteor: i = band(wrap(y * 1.2 + x * 0.6 - t * 6 + noise(Int(x + y)) * 4, 11) - 1.5, 2)
    case .snow: i = 0.8 * band(wrap(y - t * 1.6 + noise(Int(x) * 3) * 8, 8) - 1, 1); hue = noise(Int(x) + 3)
    }
    let usesHue = light.rainbow || light.effect == .spectrum
    let c = usesHue ? Color(hue: wrap(hue, 1), saturation: 0.85, brightness: 1) : light.color.color
    return (c, min(max(i, 0), 1) * level)
  }
}
