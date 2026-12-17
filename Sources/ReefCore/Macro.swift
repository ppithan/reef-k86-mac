import Foundation

public struct MacroEvent: Codable, Hashable, Identifiable, Sendable {
  public var id = UUID()
  /// HID usage, or 0xF0...0xF4 for mouse buttons.
  public var code: UInt8
  public var pressed: Bool
  /// Pause after this event, in milliseconds.
  public var delay: Int
  public init(code: UInt8, pressed: Bool, delay: Int) {
    (self.code, self.pressed, self.delay) = (code, pressed, delay)
  }
  public var label: String {
    switch code {
    case 0xF0: "Left click"
    case 0xF1: "Right click"
    case 0xF2: "Middle click"
    case 0xF3: "Mouse back"
    case 0xF4: "Mouse forward"
    default: Usage.name(code)
    }
  }
}

public struct Macro: Codable, Hashable, Identifiable, Sendable {
  public var id = UUID()
  public var name: String
  public var repeats = 1
  public var mode: MacroMode = .count
  public var events: [MacroEvent] = []
  public init(name: String) { self.name = name }

  public static let byteLimit = 250  // 256 minus repeat header and terminator

  public var byteCount: Int { events.reduce(0) { $0 + ((1...127).contains($1.delay) ? 2 : 4) } }
  public var fits: Bool { byteCount <= Self.byteLimit }

  /// nil when the recording is too long for the board's 256-byte slot.
  public var blob: [UInt8]? {
    guard fits else { return nil }
    let n = UInt16(clamping: max(1, repeats))
    var out: [UInt8] = [UInt8(n & 0xFF), UInt8(n >> 8)]
    for e in events {
      let hi: UInt8 = e.pressed ? 0x80 : 0
      if (1...127).contains(e.delay) {
        out += [e.code, hi | UInt8(e.delay)]
      } else {
        let d = UInt16(clamping: e.delay)
        out += [e.code, hi, UInt8(d & 0xFF), UInt8(d >> 8)]
      }
    }
    return out + [UInt8](repeating: 0, count: 256 - out.count)
  }

  public static func decode(_ b: [UInt8]) -> (repeats: Int, events: [MacroEvent]) {
    guard b.count >= 4 else { return (1, []) }
    var ev: [MacroEvent] = []
    var i = 2
    while i + 1 < b.count, b[i] != 0 {
      let low = Int(b[i + 1] & 0x7F)
      var delay = low, step = 2
      if low == 0 {
        guard i + 3 < b.count else { break }
        delay = Int(b[i + 2]) | Int(b[i + 3]) << 8
        step = 4
      }
      ev.append(MacroEvent(code: b[i], pressed: b[i + 1] & 0x80 != 0, delay: delay))
      i += step
    }
    return (max(1, Int(b[0]) | Int(b[1]) << 8), ev)
  }
}
