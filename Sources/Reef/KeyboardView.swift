import ReefCore
import SwiftUI

/// The K86, drawn to scale. One Canvas draws every key, which keeps the
/// animation cheap; accessibility gets real elements alongside it.
struct KeyboardView: View {
  enum Mode: Equatable { case light, paint, keys(fn: Bool) }

  @Environment(AppModel.self) private var model
  @Environment(\.controlActiveState) private var active
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var mode: Mode
  @Binding var selection: Int?
  var onPaint: (Int) -> Void = { _ in }
  @FocusState private var focused: Bool
  /// The key the arrow keys are on while painting.
  @State private var cursor: Int?

  private static let bezel = 0.45
  private static let aspect = (KeyLayout.width + bezel * 2) / (KeyLayout.height + bezel * 2)

  var body: some View {
    let preview = EffectPreview(light: model.light, paint: model.saved.paint, keys: model.layout.keys,
      // Read only when shown, so other tabs don't redraw with every beat.
      levels: !isKeys && model.light.effect == .music ? model.live.levels : .init(repeating: 0, count: 16),
      screen: !isKeys && model.light.effect == .screen ? model.live.colour : .black)
    let still = !preview.animates || active == .inactive || reduceMotion || isKeys
    GeometryReader { geo in
      let unit = geo.size.width / (KeyLayout.width + Self.bezel * 2)
      ZStack(alignment: .topLeading) {
        chassis(unit)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { tl in
          let t = reduceMotion ? 1.3 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
          Canvas { ctx, _ in draw(&ctx, unit, preview, t) }
        }
        if focused, let p = spot(isKeys ? selection : cursor) {
          RoundedRectangle(cornerRadius: unit * 0.2, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 3)
            .frame(width: p.w * unit, height: unit)
            .offset(x: (Self.bezel + p.x) * unit, y: (Self.bezel + p.y) * unit)
            .allowsHitTesting(false)
        }
        ScreenAndKnob(unit: unit, selectedKnob: isKeys ? selection.flatMap(model.layout.knobAction) : nil) {
          if isKeys { selection = model.layout.slot(.press) }
        }
        .offset(x: (Self.bezel + 15.25) * unit, y: Self.bezel * unit)
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { g in touch(g.location, unit, dragging: g.translation != .zero) })
      .accessibilityChildren {
        // Placed exactly over the drawn keys, so VoiceOver's cursor and
        // Voice Control's clicks land where the key appears.
        ZStack(alignment: .topLeading) {
          Color.clear
          // The lighting preview has nothing to press, so it is one element.
          ForEach(mode == .light ? [] : model.layout.keys) { k in
            axKey(axLabel(k), x: k.x, y: k.y, w: k.w, unit, chosen: isKeys && selection == k.slot) { pick(k.slot) }
          }
          if isKeys {
            let knob = model.layout.slot(.press)
            axKey("Knob", x: 15.25 + 1.78 + 0.15, y: 0, w: 1, unit, chosen: selection.flatMap(model.layout.knobAction) != nil) {
              selection = knob
            }
          }
        }
      }
    }
    .aspectRatio(Self.aspect, contentMode: .fit)
    .accessibilityElement(children: mode == .light ? .ignore : .contain)
    .accessibilityLabel(mode == .light ? "Preview of \(model.light.effect.name)" : "Keyboard")
    .focusable(mode != .light, interactions: .edit)
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { e in move(e.key); return .handled }
    .onKeyPress(.space) {
      guard mode == .paint, let cursor else { return .ignored }
      onPaint(cursor)
      return .handled
    }
  }

  private typealias Spot = (slot: Int, x: Double, y: Double, w: Double)
  private var spots: [Spot] {
    let k = model.layout.keys.map { Spot($0.slot, $0.x, $0.y, $0.w) }
    return isKeys ? k + [(model.layout.slot(.press), 15.25 + 1.78 + 0.15, 0, 1)] : k
  }
  private func spot(_ slot: Int?) -> Spot? {
    guard let slot else { return nil }
    let s = model.layout.knobAction(at: slot) == nil ? slot : model.layout.slot(.press)
    return spots.first { $0.slot == s }
  }

  /// Steps to the nearest key in that direction, favouring the same row or column.
  private func move(_ key: KeyEquivalent) {
    let now = spot(isKeys ? selection : cursor)
    var next = spots.first
    if let a = now {
      let sideways = key == .leftArrow || key == .rightArrow
      let sign = key == .leftArrow || key == .upArrow ? -1.0 : 1.0
      func gap(_ b: Spot) -> (along: Double, across: Double) {
        let dx = (b.x + b.w / 2) - (a.x + a.w / 2), dy = b.y - a.y
        return sideways ? (dx * sign, abs(dy)) : (dy * sign, abs(dx))
      }
      next = spots.filter { let g = gap($0); return g.along > 0.1 && (!sideways || g.across < 0.6) }
        .min { let p = gap($0), q = gap($1); return p.along * 3 + p.across < q.along * 3 + q.across } ?? a
    }
    if isKeys { selection = next?.slot } else { cursor = next?.slot }
  }

  private var isKeys: Bool { if case .keys = mode { true } else { false } }

  private func axKey(
    _ label: String, x: Double, y: Double, w: Double, _ u: Double, chosen: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) { Color.clear.frame(width: w * u, height: u).contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .accessibilityLabel(label)
      .accessibilityAddTraits(chosen ? .isSelected : [])
      .offset(x: (Self.bezel + x) * u, y: (Self.bezel + y) * u)
  }

  private func axLabel(_ k: PhysicalKey) -> String {
    if case .keys(let fn) = mode { return "\(k.legend), does \(model.label(model.value(k.slot, fn: fn)))" }
    return "\(k.legend), \(model.saved.paint[k.slot].spoken)"
  }

  private func chassis(_ u: Double) -> some View {
    let shape = RoundedRectangle(cornerRadius: u * 0.35, style: .continuous)
    let side = model.side
    let lit = !isKeys && side.effect != .off && side.brightness > 0
    let strip: AnyShapeStyle = side.rainbow || side.effect == .spectrum
      ? AnyShapeStyle(LinearGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple], startPoint: .top, endPoint: .bottom))
      : AnyShapeStyle(side.color.color)
    return shape.fill(Color("chassis", light: 0xE4E7EC, dark: 0x22262E))
      .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
      .overlay {
        if lit {
          HStack {
            Capsule().frame(width: u * 0.09)
            Spacer()
            Capsule().frame(width: u * 0.09)
          }
          .foregroundStyle(strip).opacity(0.25 + Double(side.brightness) * 0.18)
          .padding(.vertical, u * 0.9).padding(.horizontal, u * 0.07)
        }
      }
      .shadow(color: .black.opacity(0.28), radius: u * 0.4, y: u * 0.22)
  }

  private func draw(_ ctx: inout GraphicsContext, _ u: Double, _ preview: EffectPreview, _ t: Double) {
    let gap = u * 0.05
    let cap = Color("cap", light: 0xFBFCFD, dark: 0x343A45)
    let ink = Color("ink", light: 0x2B313C, dark: 0xDCE2EC)
    let env = ctx.environment
    let capRGB = cap.resolve(in: env)
    let darkUI = env.colorScheme == .dark
    for k in model.layout.keys {
      let r = CGRect(
        x: (Self.bezel + k.x) * u + gap, y: (Self.bezel + k.y) * u + gap,
        width: k.w * u - gap * 2, height: u - gap * 2)
      let shape = Path(roundedRect: r, cornerRadius: u * 0.15, style: .continuous)
      var legend = k.legend
      var text = ink

      if case .keys(let fn) = mode {
        let v = model.value(k.slot, fn: fn)
        let changed = model.isRemapped(k.slot, fn: fn)
        let chosen = selection == k.slot
        ctx.fill(shape, with: .color(chosen ? .accentColor : cap))
        if changed, !chosen { ctx.fill(shape, with: .color(.accentColor.opacity(0.22))) }
        if changed { legend = model.label(v) }
        if fn, !changed { text = ink.opacity(0.65) }
        if chosen { text = .white }
      } else {
        let (c, glow) = preview.color(slot: k.slot, x: k.x + k.w / 2, y: k.y + 0.5, time: t)
        // Light leaks out around the cap, as it does on the real board.
        ctx.fill(
          Path(roundedRect: r.insetBy(dx: -gap * 1.1, dy: -gap * 1.1), cornerRadius: u * 0.19, style: .continuous),
          with: .color(c.opacity(glow * 0.95)))
        ctx.fill(shape, with: .color(cap))
        ctx.fill(shape, with: .linearGradient(
          Gradient(colors: [c.opacity(glow * 0.28), c.opacity(glow * 0.6)]),
          startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY)))
        // Pale legends vanish on a brightly lit cap, so those switch to dark ink.
        if darkUI {
          let l = c.resolve(in: env), a = Float(glow * 0.44)
          func mix(_ x: Float, _ y: Float) -> Float { x + (y - x) * a }
          let luma = 0.2126 * pow(mix(capRGB.red, l.red), 2.2) + 0.7152 * pow(mix(capRGB.green, l.green), 2.2) + 0.0722 * pow(mix(capRGB.blue, l.blue), 2.2)
          if luma > 0.17 { text = Color(.sRGB, red: 0.05, green: 0.06, blue: 0.08) }
        }
      }
      let size = u * (legend.count > 8 ? 0.15 : legend.count > 4 ? 0.19 : legend.count > 1 ? 0.24 : 0.3)
      let label = ctx.resolve(Text(legend).font(.system(size: size, weight: .medium, design: .rounded)).foregroundStyle(text))
      let box = r.insetBy(dx: u * 0.06, dy: u * 0.06)
      let s = label.measure(in: CGSize(width: box.width, height: box.height))
      ctx.draw(label, in: CGRect(x: box.midX - s.width / 2, y: box.midY - s.height / 2, width: s.width, height: s.height))
    }
  }

  private func touch(_ p: CGPoint, _ u: Double, dragging: Bool) {
    let x = p.x / u - Self.bezel, y = p.y / u - Self.bezel
    guard let k = model.layout.keys.first(where: { x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + 1 }) else { return }
    if mode != .light { focused = true }
    if mode == .paint { cursor = k.slot }
    if mode == .paint || !dragging { pick(k.slot) }
  }

  private func pick(_ slot: Int) {
    switch mode {
    case .light: break
    case .paint: onPaint(slot)
    case .keys: selection = slot
    }
  }
}

private struct ScreenAndKnob: View {
  var unit: Double
  var selectedKnob: KeyLayout.KnobAction?
  var onKnob: () -> Void

  var body: some View {
    HStack(spacing: unit * 0.15) {
      TimelineView(.everyMinute) { tl in
        RoundedRectangle(cornerRadius: unit * 0.1).fill(.black)
          .overlay(
            Text(tl.date, format: .dateTime.hour().minute())
              .font(.system(size: unit * 0.4, weight: .medium, design: .rounded)).foregroundStyle(.white)
              .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1).padding(2))
      }
      .frame(width: unit * 1.78, height: unit)
      .accessibilityHidden(true)
      Button(action: onKnob) {
        Circle()
          .fill(LinearGradient(colors: [Color("knobTop", light: 0xFFFFFF, dark: 0x5A6271), Color("knobLow", light: 0xC9CED8, dark: 0x2C313B)], startPoint: .top, endPoint: .bottom))
          .overlay(Circle().strokeBorder(selectedKnob != nil ? Color.accentColor : .black.opacity(0.18), lineWidth: selectedKnob != nil ? 3 : 1))
      }
      .buttonStyle(.plain)
      .frame(width: unit, height: unit)
      .accessibilityLabel("Knob")
    }
  }
}

extension Color {
  init(_ name: String, light: UInt32, dark: UInt32) {
    self.init(nsColor: NSColor(name: name) { a in
      let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
    })
  }
}
