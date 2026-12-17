import Foundation

public struct PhysicalKey: Identifiable, Hashable, Sendable {
  public let slot: Int
  public let x, y, w: Double
  public let factory: KeyValue
  public let legend: String
  public var id: Int { slot }
}

/// The K86's tenkeyless layout. Slots are matrix positions: column × 6 + row.
/// Both generations look the same from above but wire 35 keys and the knob to
/// different slots, so the layout always comes from the board's family.
public struct KeyLayout: Sendable {
  public static let width = 18.25
  public static let height = 6.25

  public let family: Family
  public let keys: [PhysicalKey]
  public let bySlot: [Int: PhysicalKey]
  private let knob: [KnobAction: Int]

  private static let yc500 = KeyLayout(.yc500)
  private static let gen2 = KeyLayout(.gen2)
  public static func of(_ f: Family) -> KeyLayout { f == .yc500 ? yc500 : gen2 }

  private init(_ f: Family) {
    family = f
    keys = Self.build(f)
    bySlot = Dictionary(uniqueKeysWithValues: keys.map { ($0.slot, $0) })
    knob = f == .yc500 ? [.press: 78, .left: 96, .right: 97] : [.press: 96, .left: 102, .right: 103]
  }

  /// First-generation slots that differ, by key usage (0 is Fn). Confirmed
  /// against the keymap of a real model 1168, firmware 114.
  private static let firstGeneration: [UInt8: Int] = [
    58: 6, 59: 12, 60: 18, 61: 24, 62: 30, 63: 36, 64: 42, 65: 48, 66: 54, 67: 60, 68: 66, 69: 72,
    229: 76, 227: 17, 226: 23, 230: 59, 0: 65, 101: 71, 228: 77,
    70: 84, 73: 85, 76: 86, 71: 90, 74: 91, 77: 92, 72: 87, 75: 93, 78: 94,
    82: 88, 80: 83, 81: 89, 79: 95,
  ]

  private static func build(_ family: Family) -> [PhysicalKey] {
    var out: [PhysicalKey] = []
    func add(_ col: Int, _ row: Int, _ x: Double, _ w: Double, _ usage: UInt8, _ legend: String? = nil) {
      let v: KeyValue = usage == 0 ? .fn : .key(usage)
      out.append(PhysicalKey(
        slot: (family == .yc500 ? firstGeneration[usage] : nil) ?? col * 6 + row, x: x, y: row == 0 ? 0 : Double(row) + 0.25, w: w, factory: v,
        legend: legend ?? (usage == 0 ? "Fn" : Usage.name(usage))))
    }
    add(0, 0, 0, 1, 41)
    for i in 0..<12 { add(i + 2, 0, 2 + Double(i) + Double(i / 4) * 0.5, 1, UInt8(58 + i)) }

    add(0, 1, 0, 1, 53)
    for (i, u) in ([30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46] as [UInt8]).enumerated() {
      add(i + 1, 1, Double(i + 1), 1, u)
    }
    add(13, 1, 13, 2, 42)

    add(0, 2, 0, 1.5, 43)
    for (i, u) in ([20, 26, 8, 21, 23, 28, 24, 12, 18, 19, 47, 48] as [UInt8]).enumerated() {
      add(i + 1, 2, 1.5 + Double(i), 1, u)
    }
    add(13, 2, 13.5, 1.5, 49)

    add(0, 3, 0, 1.75, 57)
    for (i, u) in ([4, 22, 7, 9, 10, 11, 13, 14, 15, 51, 52] as [UInt8]).enumerated() {
      add(i + 1, 3, 1.75 + Double(i), 1, u)
    }
    add(13, 3, 12.75, 2.25, 40)

    add(0, 4, 0, 2.25, 225, "Shift")
    for (i, u) in ([29, 27, 6, 25, 5, 17, 16, 54, 55, 56] as [UInt8]).enumerated() {
      add(i + 2, 4, 2.25 + Double(i), 1, u)
    }
    add(13, 4, 12.25, 2.75, 229, "Shift")

    add(0, 5, 0, 1.25, 224, "Ctrl")
    add(1, 5, 1.25, 1.25, 227, "Win")
    add(2, 5, 2.5, 1.25, 226, "Alt")
    add(6, 5, 3.75, 6.25, 44)
    add(10, 5, 10, 1.25, 230, "Alt")
    add(11, 5, 11.25, 1.25, 0)
    add(12, 5, 12.5, 1.25, 101)
    add(13, 5, 13.75, 1.25, 228, "Ctrl")

    for (c, us) in ([[70, 73, 76], [71, 74, 77], [72, 75, 78]] as [[UInt8]]).enumerated() {
      for (r, u) in us.enumerated() { add(14 + c, r + 1, 15.25 + Double(c), 1, u) }
    }
    add(15, 4, 16.25, 1, 82)
    add(14, 5, 15.25, 1, 80)
    add(15, 5, 16.25, 1, 81)
    add(16, 5, 17.25, 1, 79)
    return out
  }

  public enum KnobAction: CaseIterable, Sendable {
    case left, press, right
    public var name: String {
      switch self { case .press: "Press"; case .left: "Turn left"; case .right: "Turn right" }
    }
    public var factory: KeyValue {
      switch self { case .press: .media(0xE2); case .left: .media(0xEA); case .right: .media(0xE9) }
    }
  }

  public func slot(_ a: KnobAction) -> Int { knob[a]! }
  public func knobAction(at slot: Int) -> KnobAction? { knob.first { $0.value == slot }?.key }
  public var editableSlots: Set<Int> { Set(keys.map(\.slot)).union(knob.values) }

  public func factory(slot: Int) -> KeyValue? { bySlot[slot]?.factory ?? knobAction(at: slot)?.factory }

  private func hits(_ map: [KeyValue]) -> Int {
    editableSlots.filter { $0 < map.count && map[$0] == factory(slot: $0) }.count
  }

  /// Remapping is only offered when the board's own keymap fits this layout,
  /// and fits it better than the other generation's. Letters alone prove
  /// nothing: they sit in the same slots on both.
  public func matches(_ map: [KeyValue]) -> Bool {
    let other = Self.of(family == .yc500 ? .gen2 : .yc500)
    return hits(map) * 2 > editableSlots.count && hits(map) > other.hits(map)
  }
}
