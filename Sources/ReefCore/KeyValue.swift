import Foundation

/// The 4-byte action stored in a keymap slot.
public struct KeyValue: Hashable, Sendable, Codable {
  public var bytes: [UInt8]
  public init(_ bytes: [UInt8]) { precondition(bytes.count == 4); self.bytes = bytes }

  public static let none = KeyValue([0, 0, 0, 0])
  public static let fn = KeyValue([10, 1, 0, 0])
  public static func key(_ usage: UInt8) -> KeyValue { KeyValue([0, 0, usage, 0]) }
  public static func media(_ usage: UInt16) -> KeyValue {
    KeyValue([3, 0, UInt8(usage & 0xFF), UInt8(usage >> 8)])
  }
  public static func mouse(_ code: UInt8, _ amount: UInt8 = 0) -> KeyValue { KeyValue([1, 0, code, amount]) }
  public static func special(_ code: UInt8) -> KeyValue { KeyValue([10, code, 0, 0]) }
  public static func macro(_ slot: Int, mode: MacroMode) -> KeyValue {
    KeyValue([9, mode.rawValue, UInt8(slot), 0])
  }

  /// Up to two modifiers plus a key. The slot packs whole usage codes, not a
  /// modifier bitmask: factory keymaps store ⌃⌘Q as 00 E0 E3 14.
  public static func combo(_ modifiers: [UInt8], _ usage: UInt8) -> KeyValue? {
    switch modifiers.count {
    case 0: .key(usage)
    case 1: KeyValue([0, modifiers[0], usage, 0])
    case 2: KeyValue([0, modifiers[0], modifiers[1], usage])
    default: nil
    }
  }

  public var macroSlot: Int? { bytes[0] == 9 ? Int(bytes[2]) : nil }

  public var label: String {
    if self == .none { return "None" }
    switch bytes[0] {
    case 0:
      let parts = bytes[1...3].filter { $0 != 0 }.map(Usage.name)
      return parts.joined(separator: parts.count > 1 ? " " : "")
    case 1, 2, 3, 10, 13, 14, 19:
      return Catalog.byValue[self] ?? "Custom"
    case 9: return "Macro \(Int(bytes[2]) + 1)"
    default: return "Custom"
    }
  }
}

public enum MacroMode: UInt8, CaseIterable, Codable, Sendable, Identifiable {
  case count = 0, toggle, hold
  public var id: UInt8 { rawValue }
  public var name: String {
    switch self {
    case .count: "Play set number of times"
    case .toggle: "Press to start, press to stop"
    case .hold: "Repeat while held"
    }
  }
}

public enum Usage {
  /// HID keyboard usages with Mac names.
  public static let names: [UInt8: String] = {
    var n: [UInt8: String] = [
      40: "Return", 41: "Esc", 42: "⌫", 43: "Tab", 44: "Space", 45: "-", 46: "=", 47: "[", 48: "]",
      49: "\\", 51: ";", 52: "'", 53: "`", 54: ",", 55: ".", 56: "/", 57: "Caps", 70: "PrtSc",
      71: "ScrLk", 72: "Pause", 73: "Ins", 74: "Home", 75: "PgUp", 76: "Del", 77: "End", 78: "PgDn",
      79: "→", 80: "←", 81: "↓", 82: "↑", 100: "ISO \\", 101: "Menu",
      0xE0: "⌃", 0xE1: "⇧", 0xE2: "⌥", 0xE3: "⌘", 0xE4: "R⌃", 0xE5: "R⇧", 0xE6: "R⌥", 0xE7: "R⌘",
    ]
    for i in 0..<26 { n[UInt8(4 + i)] = String(UnicodeScalar(UInt8(65 + i))) }
    for i in 0..<10 { n[UInt8(30 + i)] = String((i + 1) % 10) }
    for i in 0..<12 { n[UInt8(58 + i)] = "F\(i + 1)" }
    for i in 0..<12 { n[UInt8(104 + i)] = "F\(i + 13)" }
    return n
  }()
  public static func name(_ u: UInt8) -> String { names[u] ?? String(format: "0x%02X", u) }

  /// macOS virtual key code → HID usage, for recording.
  public static let fromMac: [UInt16: UInt8] = [
    0: 4, 11: 5, 8: 6, 2: 7, 14: 8, 3: 9, 5: 10, 4: 11, 34: 12, 38: 13, 40: 14, 37: 15, 46: 16,
    45: 17, 31: 18, 35: 19, 12: 20, 15: 21, 1: 22, 17: 23, 32: 24, 9: 25, 13: 26, 7: 27, 16: 28, 6: 29,
    18: 30, 19: 31, 20: 32, 21: 33, 23: 34, 22: 35, 26: 36, 28: 37, 25: 38, 29: 39,
    36: 40, 53: 41, 51: 42, 48: 43, 49: 44, 27: 45, 24: 46, 33: 47, 30: 48, 42: 49, 41: 51, 39: 52,
    50: 53, 43: 54, 47: 55, 44: 56, 57: 57,
    122: 58, 120: 59, 99: 60, 118: 61, 96: 62, 97: 63, 98: 64, 100: 65, 101: 66, 109: 67, 103: 68,
    111: 69, 105: 70, 107: 71, 113: 72, 114: 73, 115: 74, 116: 75, 117: 76, 119: 77, 121: 78,
    124: 79, 123: 80, 125: 81, 126: 82, 10: 100,
    59: 0xE0, 56: 0xE1, 58: 0xE2, 55: 0xE3, 62: 0xE4, 60: 0xE5, 61: 0xE6, 54: 0xE7,
  ]
}

/// Everything assignable besides plain keys, grouped for the picker.
public enum Catalog {
  public struct Item: Hashable, Sendable {
    public let name: String
    public let value: KeyValue
    public init(name: String, value: KeyValue) { (self.name, self.value) = (name, value) }
  }
  public struct Group: Sendable { public let name: String; public let items: [Item] }

  private static func g(_ name: String, _ items: [(String, KeyValue)]) -> Group {
    Group(name: name, items: items.map { Item(name: $0.0, value: $0.1) })
  }

  public static let mediaGroups: [Group] = [
    g("Playback", [
      ("Play / Pause", .media(0xCD)), ("Next track", .media(0xB5)), ("Previous track", .media(0xB6)),
      ("Stop", .media(0xB7)),
    ]),
    g("Sound and display", [
      ("Volume up", .media(0xE9)), ("Volume down", .media(0xEA)), ("Mute", .media(0xE2)),
      ("Brightness up", .media(0x6F)), ("Brightness down", .media(0x70)),
    ]),
    g("Browser and apps", [
      ("Home page", .media(0x223)), ("Back", .media(0x224)), ("Forward", .media(0x225)),
      ("Refresh", .media(0x227)), ("Search", .media(0x221)), ("Mail", .media(0x18A)),
      ("Calculator", .media(0x192)),
    ]),
  ]
  public static let mouseGroups: [Group] = [
    g("Buttons", [
      ("Left click", .mouse(0xF0)), ("Right click", .mouse(0xF1)), ("Middle click", .mouse(0xF2)),
      ("Mouse back", .mouse(0xF3)), ("Mouse forward", .mouse(0xF4)),
    ]),
    g("Wheel and pointer", [
      ("Scroll up", .mouse(0xF5, 1)), ("Scroll down", .mouse(0xF5, 255)),
      ("Pointer left", .mouse(0xF6, 251)), ("Pointer right", .mouse(0xF6, 5)),
      ("Pointer up", .mouse(0xF7, 251)), ("Pointer down", .mouse(0xF7, 5)),
    ]),
  ]
  public static let keyboardGroups: [Group] = [
    g("Keyboard", [
      ("Fn", .fn), ("Fn lock", .special(13)), ("Lights on/off", .special(9)),
      ("Check battery", .special(8)), ("Win key lock", .special(3)), ("WASD swap", .special(10)),
      ("Power saving", .special(12)), ("Caps swap", .special(15)), ("Alt-Tab", .special(20)),
    ]),
    g("Key lights", [
      ("Next effect", KeyValue([13, 1, 1, 0])), ("Previous effect", KeyValue([13, 1, 2, 0])),
      ("Brighter", KeyValue([13, 2, 1, 0])), ("Dimmer", KeyValue([13, 2, 2, 0])),
      ("Faster", KeyValue([13, 3, 1, 0])), ("Slower", KeyValue([13, 3, 2, 0])),
      ("Change direction", KeyValue([13, 5, 0, 0])), ("Change colour", KeyValue([13, 5, 1, 0])),
    ]),
    g("Side lights", [
      ("Side effect", KeyValue([13, 8, 0, 0])), ("Side brightness", KeyValue([13, 8, 1, 0])),
      ("Side speed", KeyValue([13, 8, 2, 0])), ("Side colour", KeyValue([13, 8, 3, 0])),
    ]),
    g("Connection", [
      ("Bluetooth 1", KeyValue([14, 0, 0, 0])), ("Bluetooth 2", KeyValue([14, 0, 1, 0])),
      ("Bluetooth 3", KeyValue([14, 0, 2, 0])), ("2.4 GHz", KeyValue([14, 0, 5, 0])),
    ]),
  ]
  public static let macShortcuts: Group = g("Mac shortcuts", [
    ("Spotlight", .combo([0xE3], 44)!), ("Switch apps", .combo([0xE3], 43)!),
    ("Mission Control", .combo([0xE0], 82)!), ("Space left", .combo([0xE0], 80)!),
    ("Space right", .combo([0xE0], 79)!), ("Lock screen", .combo([0xE0, 0xE3], 20)!),
    ("Capture area", .combo([0xE1, 0xE3], 33)!), ("Capture tools", .combo([0xE1, 0xE3], 34)!),
    ("Emoji picker", .combo([0xE0, 0xE3], 44)!), ("Copy", .combo([0xE3], 6)!),
    ("Paste", .combo([0xE3], 25)!), ("Undo", .combo([0xE3], 29)!),
  ])

  static let byValue: [KeyValue: String] = {
    var d: [KeyValue: String] = [
      KeyValue([2, 129, 0, 0]): "Power", KeyValue([2, 130, 0, 0]): "Sleep", KeyValue([2, 131, 0, 0]): "Wake",
      KeyValue([10, 2, 0, 0]): "Factory reset", KeyValue([13, 1, 0, 0]): "Change effect",
      KeyValue([19, 1, 0, 0]): "Screen: next", KeyValue([19, 1, 1, 0]): "Screen: previous",
      KeyValue([19, 2, 0, 0]): "Screen on/off", KeyValue([19, 3, 0, 0]): "Screen menu",
    ]
    for i in (mediaGroups + mouseGroups + keyboardGroups).flatMap(\.items) { d[i.value] = i.name }
    return d
  }()
}
