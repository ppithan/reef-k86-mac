import ImageIO
import ReefCore
import SwiftUI
import UniformTypeIdentifiers

/// Artwork for the 240×135 panel: source frames plus anything drawn on top.
@MainActor @Observable
final class Artwork {
  struct Stroke { var points: [CGPoint]; var color: RGB; var width: Double }
  static let size = CGSize(width: Board.screenWidth, height: Board.screenHeight)
  static let maxFrames = 30

  var images: [CGImage] = [] { didSet { cache = [:] } }
  var delays: [Int] = []  // ms
  var strokes: [Stroke] = [] { didSet { cache = [:] } }
  var fill = true { didSet { cache = [:] } }
  var background = RGB.black { didSet { cache = [:] } }
  @ObservationIgnored private var cache: [Int: CGImage] = [:]
  var trimmed = false

  var isEmpty: Bool { images.isEmpty && strokes.isEmpty }

  func load(_ url: URL) -> Bool {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
    let total = CGImageSourceGetCount(src), n = min(total, Self.maxFrames)
    func seconds(_ i: Int) -> Double {
      let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
      let g = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
      let s = (g?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (g?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
      return s < 0.011 ? 0.1 : s  // 0 and 10 ms mean "unset"; browsers play them at 100 ms
    }
    var imgs: [CGImage] = [], ds: [Int] = []
    for i in 0..<n {
      // Long GIFs are sampled evenly, so the whole loop survives the limit.
      let at = i * total / n
      guard let im = Self.upright(src, at) else { continue }
      // Each kept frame also stands in for the ones skipped after it.
      let s = (at..<(i + 1) * total / n).reduce(0) { $0 + seconds($1) }
      imgs.append(im)
      ds.append(min(max(Int((s * 1000).rounded()), 20), 2550))
    }
    guard !imgs.isEmpty else { return false }
    (images, delays, trimmed, strokes) = (imgs, ds, total > n, [])
    return true
  }

  /// Phone photos are stored sideways with a tag saying how to turn them.
  private static func upright(_ src: CGImageSource, _ i: Int) -> CGImage? {
    let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
    guard let o = p?[kCGImagePropertyOrientation] as? Int, o != 1 else { return CGImageSourceCreateImageAtIndex(src, i, nil) }
    return CGImageSourceCreateThumbnailAtIndex(src, i, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
    ] as CFDictionary)
  }

  func clear() { (images, delays, strokes, trimmed) = ([], [], [], false) }

  func render(_ i: Int) -> CGImage? {
    // Read first, so a cached frame still redraws when any of these change.
    _ = (images.count, strokes.count, fill, background)
    if let im = cache[i] { return im }
    let im = compose(i)
    cache[i] = im
    return im
  }

  private func compose(_ i: Int) -> CGImage? {
    let w = Board.screenWidth, h = Board.screenHeight
    guard let c = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    c.setFillColor(NSColor(background.color).cgColor)
    c.fill(CGRect(origin: .zero, size: Self.size))
    c.interpolationQuality = .high
    if i < images.count {
      let im = images[i]
      let sx = Double(w) / Double(im.width), sy = Double(h) / Double(im.height)
      let k = fill ? max(sx, sy) : min(sx, sy)
      let iw = Double(im.width) * k, ih = Double(im.height) * k
      c.draw(im, in: CGRect(x: (Double(w) - iw) / 2, y: (Double(h) - ih) / 2, width: iw, height: ih))
    }
    c.translateBy(x: 0, y: Double(h))
    c.scaleBy(x: 1, y: -1)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    for s in strokes {
      c.setStrokeColor(NSColor(s.color.color).cgColor)
      c.setLineWidth(s.width)
      c.addLines(between: s.points.count == 1 ? [s.points[0], s.points[0]] : s.points)
      c.strokePath()
    }
    return c.makeImage()
  }

  func frames() -> [Keyboard.Frame] {
    (0..<max(1, images.count)).compactMap { i in
      guard let im = render(i), let d = im.dataProvider?.data as Data? else { return nil }
      let delay = i < delays.count ? UInt8(clamping: delays[i] / 10) : 0
      return .init(pixels: Packet.rgb565(rgba: [UInt8](d), width: im.width, height: im.height), delay: delay)
    }
  }
}

struct ScreenView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.controlActiveState) private var active
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var art: Artwork { model.art }
  @State private var slot = 0
  @State private var picking = false
  @State private var brush = RGB.white
  @State private var width = 5.0
  @State private var started = Date()
  @State private var targeted = false

  private var wired: Bool { model.demo || model.info?.link == .usb }

  var body: some View {
    ScrollView {
      HStack(alignment: .top, spacing: 16) {
        Card { panel }
        VStack(spacing: 16) {
          sendCard
          drawCard
          Card(title: "Clock") {
            Text("The keyboard's screen shows this Mac's time.").foregroundStyle(.secondary)
            Button("Set clock now") { model.syncClock() }
          }
        }
        .frame(width: 360)
      }
      .padding(24)
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { r in if case .success(let u) = r { open(u) } }
  }

  private var panel: some View {
    @Bindable var art = art
    return VStack(alignment: .leading, spacing: 14) {
      TimelineView(.animation(minimumInterval: 1 / 30, paused: art.images.count < 2 || active == .inactive || reduceMotion)) { tl in
        let i = index(at: tl.date)
        GeometryReader { geo in
          ZStack {
            if let im = art.render(i) { Image(decorative: im, scale: 1).resizable().interpolation(.none) }
            if art.isEmpty {
              VStack(spacing: 8) {
                Image(systemName: "photo.badge.plus").font(.system(size: 34, weight: .light))
                Text("Drop an image or GIF, or draw here")
              }
              .foregroundStyle(.white.opacity(0.7)).allowsHitTesting(false)
            }
          }
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 0).onChanged { g in draw(g, geo.size) })
        }
      }
      .aspectRatio(Artwork.size, contentMode: .fit)
      .clipShape(.rect(cornerRadius: 12, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(targeted ? Color.accentColor : .primary.opacity(0.15), lineWidth: targeted ? 3 : 1))
      .dropDestination(for: URL.self) { urls, _ in urls.first.map(open) ?? false } isTargeted: { targeted = $0 }
      .accessibilityLabel("Screen preview")

      HStack {
        Button("Choose image…", systemImage: "photo") { picking = true }
        Picker("Fit", selection: $art.fill) { Text("Fill screen").tag(true); Text("Show whole image").tag(false) }
          .labelsHidden().fixedSize().disabled(art.images.isEmpty)
        Spacer()
        if art.images.count > 1 {
          Text("\(art.images.count) frames").foregroundStyle(.secondary).monospacedDigit()
          Menu("Speed") {
            ForEach([50, 80, 100, 150, 200, 500], id: \.self) { ms in
              Button("\(ms) ms per frame") { art.delays = .init(repeating: ms, count: art.images.count) }
            }
          }
          .fixedSize()
        }
        Button("Clear") {
          let old = (art.images, art.delays, art.strokes, art.trimmed), art = art
          art.clear()
          model.undoable("Picture cleared") { (art.images, art.delays, art.strokes, art.trimmed) = old }
        }.disabled(art.isEmpty)
      }
      if art.trimmed {
        Text("This GIF is long, so Reef picked \(Artwork.maxFrames) evenly spaced frames.").font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private var sendCard: some View {
    Card(title: "Send to keyboard") {
      if art.images.count < 2 {
        Picker("Slot", selection: $slot) { ForEach(0..<Board.screenSlots, id: \.self) { Text("\($0 + 1)").tag($0) } }
          .pickerStyle(.segmented)
      }
      if let p = model.upload {
        ProgressView(value: p) { Text("Sending… \(Int(p * 100))%").monospacedDigit() }
        Text("Keep the cable plugged in.").font(.callout).foregroundStyle(.secondary)
      } else {
        Button { model.show(art.frames(), slot: art.images.count > 1 ? 0 : slot) } label: {
          Text(art.images.count > 1 ? "Send animation" : "Send picture").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).disabled(art.isEmpty || !wired)
        Text(wired ? "Replaces what's in slot \(art.images.count > 1 ? 1 : slot + 1) on the keyboard." : "Sending pictures needs the USB cable.")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private var drawCard: some View {
    @Bindable var art = art
    return Card(title: "Draw") {
      Swatches(color: $brush) {}
      HStack { Text("Brush size"); Slider(value: $width, in: 1...24).accessibilityLabel("Brush size") }
      HStack {
        ColorPicker("Background", selection: Binding(get: { art.background.color }, set: { art.background = RGB($0) }), supportsOpacity: false)
        Spacer()
        Button("Undo") { _ = art.strokes.popLast() }.disabled(art.strokes.isEmpty).keyboardShortcut("z")
      }
    }
  }

  private func index(at d: Date) -> Int {
    guard art.images.count > 1 else { return 0 }
    var t = Int(d.timeIntervalSince(started) * 1000) % max(1, art.delays.reduce(0, +))
    for (i, x) in art.delays.enumerated() { if t < x { return i }; t -= x }
    return 0
  }

  private func draw(_ g: DragGesture.Value, _ size: CGSize) {
    let k = Artwork.size.width / size.width
    let p = CGPoint(x: g.location.x * k, y: g.location.y * k)
    if g.translation == .zero || art.strokes.isEmpty { art.strokes.append(.init(points: [p], color: brush, width: width)) }
    else { art.strokes[art.strokes.count - 1].points.append(p) }
  }

  @discardableResult private func open(_ u: URL) -> Bool {
    let ok = art.load(u)
    if ok { started = Date() } else { model.say("That file isn't an image Reef can open.", bad: true) }
    return ok
  }
}
