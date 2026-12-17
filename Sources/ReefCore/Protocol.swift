import Foundation

/// The K86 shipped in two hardware generations whose opcodes collide: the
/// "write keymap" opcode of one is "write options" on the other. The family is
/// always taken from the board's own id reply, never from the USB product id.
public enum Family: String, Codable, Sendable {
  case yc500, gen2
}

public struct Board: Equatable, Sendable {
  public let id: UInt32
  public let name: String
  public let family: Family

  public static let known: [UInt32: Board] = [
    1168: Board(id: 1168, name: "K86", family: .yc500),
    2730: Board(id: 2730, name: "K86", family: .gen2),
  ]

  public static let profileCount = 3
  public static let screenWidth = 240
  public static let screenHeight = 135
  public static let screenSlots = 5
  public static let macroSlots = 50
}

public enum Op {
  // Shared by both families
  public static let identify: UInt8 = 0x8F
  public static let revision: UInt8 = 0x80
  public static let setLight: UInt8 = 0x07
  public static let getLight: UInt8 = 0x87
  public static let setSide: UInt8 = 0x08
  public static let getSide: UInt8 = 0x88
  public static let setPicture: UInt8 = 0x0C
  public static let streamMusic: UInt8 = 0x0D
  public static let streamColour: UInt8 = 0x0E
  public static let setFn: UInt8 = 0x10
  public static let getFn: UInt8 = 0x90
  public static let getMacro: UInt8 = 0x8B
  public static let screenAnnounce: UInt8 = 0xA5
  public static let screenData: UInt8 = 0x25
  public static let clock: UInt8 = 0x28

  /// Flash erase, bootloader entry and display-boot commands. Nothing in this
  /// app needs them and a stray one can wipe or brick the board.
  public static let forbidden: Set<UInt8> = [0xAC, 0x2C, 0x7F, 0x30, 0x31, 0xBA]
}

extension Family {
  var reset: UInt8 { self == .yc500 ? 0x02 : 0x01 }
  var setProfile: UInt8 { self == .yc500 ? 0x05 : 0x04 }
  var getProfile: UInt8 { self == .yc500 ? 0x85 : 0x84 }
  var setDebounce: UInt8 { self == .yc500 ? 0x11 : 0x06 }
  var getDebounce: UInt8 { self == .yc500 ? 0x91 : 0x86 }
  var setSleep: UInt8 { self == .yc500 ? 0x12 : 0x11 }
  var getSleep: UInt8 { self == .yc500 ? 0x92 : 0x91 }
  var setMacro: UInt8 { self == .yc500 ? 0x16 : 0x0B }
}

public enum Packet {
  public static let size = 64
  public static let pageData = 56

  /// Header bytes 0...6 plus checksum at 7, optional payload from byte 8.
  public static func make(_ header: [UInt8], payload: [UInt8] = []) -> [UInt8] {
    precondition(header.count <= 7 && payload.count <= pageData)
    var p = [UInt8](repeating: 0, count: size)
    p.replaceSubrange(0..<header.count, with: header)
    p[7] = checksum(p[0..<7])
    p.replaceSubrange(8..<(8 + payload.count), with: payload)
    return p
  }

  /// The two light commands use byte 7 for data, so their checksum sits at 8.
  public static func makeLight(_ bytes: [UInt8]) -> [UInt8] {
    precondition(bytes.count == 8)
    var p = bytes + [UInt8](repeating: 0, count: size - 8)
    p[8] = checksum(p[0..<8])
    return p
  }

  static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
    0xFF - UInt8(bytes.reduce(0) { $0 + Int($1) } & 0xFF)
  }

  // MARK: Lights

  public static func light(_ l: Light, family: Family) -> [UInt8] {
    let c = l.color.wire
    if l.effect == .perKey {
      return makeLight([Op.setLight, l.effect.rawValue, wireSpeed(l.speed, family), bright(l), 0, 0, 200, 200])
    }
    let low: UInt8 = l.effect == .music ? (l.rainbow ? 0 : 4) : l.rainbow ? 8 : 7
    let flags = l.effect == .screen ? 0 : UInt8(clamping: l.direction) << 4 | low
    return makeLight([
      Op.setLight, l.effect.rawValue, wireSpeed(l.speed, family), bright(l), flags, c.r, c.g, c.b,
    ])
  }

  /// Sixteen sound levels, bass first, 0...5. Wireless packs two into a byte
  /// from byte 1 with no checksum; the cable takes one per byte from byte 8.
  public static func music(_ levels: [UInt8], link: Link) -> [UInt8] {
    precondition(levels.count == 16)
    let v = levels.map { min($0, 5) }
    if link == .usb { return make([Op.streamMusic], payload: v) }
    var p = [UInt8](repeating: 0, count: size)
    p[0] = Op.streamMusic
    for i in 0..<8 { p[1 + i] = v[2 * i] | v[2 * i + 1] << 4 }
    return p
  }

  public static func screenColour(_ c: RGB) -> [UInt8] { make([Op.streamColour, c.r, c.g, c.b]) }

  /// The wire value is a frame divider, so it runs opposite to the slider.
  static func wireSpeed(_ speed: Int, _ family: Family) -> UInt8 {
    UInt8((family == .yc500 ? 5 : 4) - min(max(speed, 0), 4))
  }

  private static func bright(_ l: Light) -> UInt8 { UInt8(min(max(l.brightness, 0), 4)) }

  public static func side(_ s: SideLight) -> [UInt8] {
    let c = s.color.wire
    return makeLight([
      Op.setSide, s.effect.rawValue, UInt8(min(max(s.speed, 0), 3)),
      UInt8(min(max(s.brightness, 0), 4)), s.rainbow || s.effect == .spectrum ? 8 : 7, c.r, c.g, c.b,
    ])
  }

  // MARK: Keys

  public static func readKeys(profile: Int, page: Int, fn: Bool, family: Family) -> [UInt8] {
    let p = UInt8(profile), g = UInt8(page)
    switch (family, fn) {
    case (.yc500, false): return make([0x89, p, g])
    case (.yc500, true): return make([Op.getFn, p, g])
    case (.gen2, false): return make([0x8A, p, 0xFF, g, 0])
    case (.gen2, true): return make([Op.getFn, 0, p, 0xFF, g])
    }
  }

  public static func writeKey(
    profile: Int, slot: Int, fn: Bool, value: KeyValue, family: Family
  ) -> [UInt8] {
    let p = UInt8(profile), s = UInt8(slot)
    switch (family, fn) {
    case (.yc500, false): return make([0x13, p, s], payload: value.bytes)
    case (.yc500, true): return make([0x15, p, s], payload: value.bytes)
    case (.gen2, false): return make([0x0A, p, s, 0, 0, 1, 0], payload: value.bytes)
    case (.gen2, true): return make([Op.setFn, 0, p, s], payload: value.bytes)
    }
  }

  // MARK: Per-key colour

  /// `colors` is indexed by matrix slot.
  public static func perKey(_ colors: [RGB], family: Family) -> [[UInt8]] {
    let slots = family == .yc500 ? 128 : 126
    var blob = [UInt8]()
    for i in 0..<slots {
      let c = i < colors.count ? colors[i] : .black
      blob += [c.r, c.g, c.b]
    }
    let pages = blob.chunked(pageData)
    return pages.enumerated().map { i, chunk in
      switch family {
      case .yc500:
        return make(
          [Op.setPicture, 0, UInt8(blob.count & 0xFF), UInt8(blob.count >> 8), UInt8(i)],
          payload: chunk)
      case .gen2:
        return make(
          [Op.setPicture, 0, 0xFF, UInt8(i), UInt8(chunk.count), i == pages.count - 1 ? 1 : 0],
          payload: chunk)
      }
    }
  }

  // MARK: Macros

  public static func macro(slot: Int, blob: [UInt8], family: Family) -> [[UInt8]] {
    let pages = blob.chunked(pageData)
    // Through the page holding the four-zero terminator, so an older, longer
    // macro in the same slot can't play on past the end of this one.
    let end = (blob.lastIndex { $0 != 0 } ?? 0) + 4
    let last = min(end / pageData, pages.count - 1)
    return (0...last).map { i in
      make(
        [family.setMacro, UInt8(slot), UInt8(i), UInt8(pageData), i == last ? 1 : 0],
        payload: pages[i])
    }
  }

  // MARK: Screen

  public static func announce(frame: Int, frames: Int, delay: UInt8, byteCount n: Int, slot: Int) -> [UInt8] {
    let w = Board.screenWidth, h = Board.screenHeight
    return make(
      [Op.screenAnnounce, UInt8(frame), UInt8(frames), delay, UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF)],
      payload: [
        0, 0, UInt8(w & 0xFF), UInt8(h & 0xFF), 0, 0, UInt8(w >> 8), UInt8(h >> 8),
        UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF), UInt8(slot),
      ])
  }

  public static func screenPage(
    frame: Int, frames: Int, delay: UInt8, page: Int, data: ArraySlice<UInt8>
  ) -> [UInt8] {
    make(
      [Op.screenData, UInt8(frame), UInt8(frames), delay, UInt8(page & 0xFF), UInt8(page >> 8),
        UInt8(data.count)],
      payload: Array(data))
  }

  /// RGB565, high byte first, column by column.
  public static func rgb565(rgba: [UInt8], width: Int, height: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: width * height * 2)
    var o = 0
    for x in 0..<width {
      for y in 0..<height {
        let i = (y * width + x) * 4
        let v = UInt16(rgba[i] >> 3) << 11 | UInt16(rgba[i + 1] >> 2) << 5 | UInt16(rgba[i + 2] >> 3)
        out[o] = UInt8(v >> 8)
        out[o + 1] = UInt8(v & 0xFF)
        o += 2
      }
    }
    return out
  }

  public static func clock(_ date: Date, calendar: Calendar = .init(identifier: .gregorian)) -> [UInt8] {
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let y = c.year ?? 2026
    return make([Op.clock], payload: [
      UInt8(y >> 8), UInt8(y & 0xFF), UInt8(c.month!), UInt8(c.day!), UInt8(c.hour!),
      UInt8(c.minute!), UInt8(c.second!),
    ])
  }

  // MARK: Settings

  public static func debounce(_ ms: Int, family: Family) -> [UInt8] {
    let v = UInt8(min(max(ms, 1), 10))
    return family == .yc500 ? make([family.setDebounce, 0, v]) : make([family.setDebounce, v])
  }

  public static func sleep(_ s: SleepTimes, family: Family) -> [UInt8] {
    make([family.setSleep], payload: [s.bluetooth, s.wireless, s.deepBluetooth, s.deepWireless]
      .flatMap { v -> [UInt8] in let n = UInt16(clamping: v); return [UInt8(n & 0xFF), UInt8(n >> 8)] })
  }
}

extension Array {
  public func chunked(_ n: Int) -> [[Element]] {
    stride(from: 0, to: count, by: n).map { Array(self[$0..<Swift.min($0 + n, count)]) }
  }
}
