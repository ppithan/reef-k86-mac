import Foundation

public struct RGB: Codable, Hashable, Sendable {
  public var r, g, b: UInt8
  public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { (self.r, self.g, self.b) = (r, g, b) }
  public static let black = RGB(0, 0, 0)
  public static let white = RGB(255, 255, 255)

  /// The firmware treats near-black as "LEDs off" and has its own idea of pure
  /// white, so both are nudged to the values the vendor's app sends.
  var wire: RGB {
    if max(r, g, b) < 8 { return RGB(8, 8, 8) }
    return self == .white ? RGB(250, 250, 250) : self
  }

  static let presets = [
    RGB(255, 0, 0), RGB(255, 128, 0), RGB(255, 255, 0), RGB(0, 255, 0),
    RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255),
  ]

  static func decode(flags: UInt8, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGB {
    let n = Int(flags & 0x0F)
    if n < presets.count { return presets[n] }
    let c = RGB(r, g, b)
    // The backlight stores white as 250 or, capped for power, 180.
    return c == RGB(250, 250, 250) || c == RGB(180, 180, 180) ? .white : c
  }
}

public enum Effect: UInt8, Codable, CaseIterable, Sendable, Identifiable {
  case solid = 1, breathing, spectrum, wave, ripple, stars, snake, reactive, layers, sine
  case spring, neon, perKey, radiant, loop, grid, rain, meteor, snow
  /// Driven by the Mac, which streams colours or sound levels while they run.
  case screen = 21, music = 22
  public var id: UInt8 { rawValue }

  public var name: String {
    switch self {
    case .solid: "Solid"
    case .breathing: "Breathing"
    case .spectrum: "Spectrum"
    case .wave: "Wave"
    case .ripple: "Ripple"
    case .stars: "Starlight"
    case .snake: "Snake"
    case .reactive: "Reactive"
    case .layers: "Converge"
    case .sine: "Sine wave"
    case .spring: "Kaleidoscope"
    case .neon: "Line wave"
    case .perKey: "Per-key"
    case .radiant: "Laser"
    case .loop: "Circle wave"
    case .grid: "Dazzle"
    case .rain: "Rainfall"
    case .meteor: "Meteor"
    case .snow: "Snowfall"
    case .screen: "Screen colour"
    case .music: "Music"
    }
  }

  public var directions: [String] {
    switch self {
    case .wave: ["Right", "Left", "Down", "Up"]
    case .snake: ["Zigzag", "Spiral"]
    case .spring: ["Outward", "Inward"]
    case .neon: ["Right", "Left"]
    case .music: ["Upright", "Split", "Crossing"]
    case .loop: ["Anticlockwise", "Clockwise"]
    default: []
    }
  }
  public var isLive: Bool { self == .screen || self == .music }
  public var hasSpeed: Bool { self != .solid && self != .perKey && !isLive }
  public var hasColor: Bool { self != .spectrum && self != .perKey && self != .screen }
}

public struct Light: Codable, Equatable, Sendable {
  public var effect: Effect = .solid
  public var speed = 2
  public var brightness = 4
  public var direction = 0
  public var rainbow = false
  public var color = RGB(0, 190, 255)
  public init() {}

  public init?(reply r: [UInt8], family: Family) {
    guard r.count >= 8, r[0] == Op.getLight, let e = Effect(rawValue: r[1]) else { return nil }
    effect = e
    speed = min(max((family == .yc500 ? 5 : 4) - Int(r[2]), 0), 4)
    brightness = min(Int(r[3]), 4)
    // Per-key mode keeps a pattern number in the flags, not a colour.
    if e == .perKey { return }
    direction = max(0, min(Int(r[4] >> 4), e.directions.count - 1))
    if e.isLive {
      // Music keeps its own flags: 0 for rainbow, 4 for the chosen colour.
      rainbow = e == .music && r[4] & 0x0F == 0
      if e == .music { color = .decode(flags: 7, r[5], r[6], r[7]) }
      return
    }
    rainbow = r[4] & 0x0F == 8
    color = .decode(flags: r[4], r[5], r[6], r[7])
  }
}

public enum SideEffect: UInt8, Codable, CaseIterable, Sendable, Identifiable {
  case off = 0, solid, breathing, spectrum, wave, snake
  public var id: UInt8 { rawValue }
  public var name: String {
    switch self {
    case .off: "Off"
    case .solid: "Solid"
    case .breathing: "Breathing"
    case .spectrum: "Spectrum"
    case .wave: "Wave"
    case .snake: "Snake"
    }
  }
}

public struct SideLight: Codable, Equatable, Sendable {
  public var effect: SideEffect = .solid
  public var speed = 2
  public var brightness = 4
  public var rainbow = false
  public var color = RGB(0, 190, 255)
  public init() {}

  public init?(reply r: [UInt8]) {
    guard r.count >= 8, r[0] == Op.getSide, let e = SideEffect(rawValue: r[1]) else { return nil }
    effect = e
    speed = min(Int(r[2]), 3)
    brightness = min(Int(r[3]), 4)
    rainbow = r[4] & 0x0F == 8
    color = .decode(flags: r[4], r[5], r[6], r[7])
  }
}

/// Seconds before the board naps, then before it fully powers down.
public struct SleepTimes: Codable, Equatable, Sendable {
  public var bluetooth = 120, wireless = 120, deepBluetooth = 1680, deepWireless = 1680
  public init() {}

  public init?(reply r: [UInt8], family: Family) {
    let o = family == .yc500 ? 1 : 8  // the first generation replies at a different offset
    guard r.count >= o + 8, r[0] == family.getSleep else { return nil }
    func u16(_ i: Int) -> Int { Int(r[o + i]) | Int(r[o + i + 1]) << 8 }
    bluetooth = u16(0); wireless = u16(2); deepBluetooth = u16(4); deepWireless = u16(6)
  }
}

/// First-generation option bits. Untouched bits are kept exactly as read.
public struct Options: Equatable, Sendable {
  var flags: UInt8
  var fnMatrix: UInt8
  public var powerSave: Bool

  public init?(reply r: [UInt8]) {
    guard r.count >= 5, r[0] == 0x86 else { return nil }
    (flags, fnMatrix, powerSave) = (r[2], r[3], r[4] != 0)
  }

  private func has(_ bit: UInt8) -> Bool { flags & bit != 0 }
  private mutating func put(_ bit: UInt8, _ on: Bool) { flags = on ? flags | bit : flags & ~bit }

  public var winLock: Bool { get { has(1) } set { put(1, newValue) } }
  /// Set with the switch on the back of the board, so it is only shown.
  public var macMode: Bool { has(2) }
  public var wasdSwap: Bool { get { has(8) } set { put(8, newValue) } }
  public var lightsOff: Bool { get { has(16) } set { put(16, newValue) } }
  public var sideOff: Bool { get { has(32) } set { put(32, newValue) } }

  var packet: [UInt8] { Packet.make([0x06, 0, flags, fnMatrix, powerSave ? 1 : 0]) }
}
