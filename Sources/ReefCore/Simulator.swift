import Foundation

/// A pretend K86 that parses packets the way the documented firmware does.
/// Used by the tests and by the app's demo mode.
public final class SimulatedK86: Transport {
  public let link: Link
  public let family: Family
  public private(set) var log: [[UInt8]] = []
  public private(set) var rejected = 0
  public var dropsPages = false

  private var reply = [UInt8](repeating: 0, count: 64)
  public private(set) var streamed: [[UInt8]] = []
  private var light: [UInt8] = [4, 2, 4, 7, 0, 190, 255]
  private var side: [UInt8] = [1, 2, 4, 7, 0, 190, 255]
  private var flags: [UInt8] = [2, 0, 0]
  private var debounce: UInt8 = 5
  private var sleepBytes: [UInt8] = [120, 0, 120, 0, 0x90, 6, 0x90, 6]
  private var profile: UInt8 = 0
  private var layers: [[UInt8]]  // three base layers, then three Fn layers
  private var macros = [[UInt8]](repeating: .init(repeating: 0, count: 256), count: Board.macroSlots)
  public private(set) var picture = [UInt8](repeating: 0, count: 448)
  public private(set) var screen: [Int: [UInt8]] = [:]
  public private(set) var clock: [UInt8] = []

  public init(family: Family = .yc500, link: Link = .usb) {
    (self.family, self.link) = (family, link)
    var base = [UInt8](repeating: 0, count: 512)
    let layout = KeyLayout.of(family)
    for k in layout.keys { base.replaceSubrange(k.slot * 4..<k.slot * 4 + 4, with: k.factory.bytes) }
    for k in KeyLayout.KnobAction.allCases { base.replaceSubrange(layout.slot(k) * 4..<layout.slot(k) * 4 + 4, with: k.factory.bytes) }
    var fn = [UInt8](repeating: 0, count: 512)
    for (usage, v) in [(UInt8(58), KeyValue.media(0x70)), (59, .media(0x6F)), (64, .media(0xB6)), (65, .media(0xCD)), (66, .media(0xB5))] {
      let slot = layout.keys.first { $0.factory == .key(usage) }!.slot
      fn.replaceSubrange(slot * 4..<slot * 4 + 4, with: v.bytes)
    }
    layers = [base, base, base, fn, fn, fn]
  }

  public func close() {}
  public func receive() throws -> [UInt8] { reply }

  private func echo(_ op: UInt8, _ b: [UInt8]) {
    reply = [op] + b + [UInt8](repeating: 0, count: 63 - b.count)
  }

  public func send(_ p: [UInt8]) throws {
    log.append(p)
    let isLight = p[0] == 0x07 || p[0] == 0x08
    let at = isLight ? 8 : 7
    guard p.count == 64, p[at] == Packet.checksum(p[0..<at]) else { rejected += 1; return }

    switch p[0] {
    case 0x8F:
      let id: UInt32 = family == .yc500 ? 1168 : 2730
      echo(p[0], [UInt8(id & 0xFF), UInt8(id >> 8), 0, 0, 0, 0, 0x15, 0x01])
      return
    case 0x80: echo(p[0], family == .yc500 ? [0x13, 0x01] : [0, 0]); return
    case 0x07: if p[3] <= 4 { light = Array(p[1...7]) }; return
    case 0x87: echo(p[0], light); return
    case 0x0D, 0x0E: streamed = streamed.suffix(63) + [p]; return
    case 0x08: if p[3] <= 4 { side = Array(p[1...7]) }; return
    case 0x88: echo(p[0], side); return
    case 0x8B: reply = Array(macros[Int(p[1])][Int(p[2]) * 64..<Int(p[2]) * 64 + 64]); return
    case 0xA5: screen[Int(p[1])] = []; echo(p[0], [1]); return
    case 0x25: screen[Int(p[1]), default: []] += p[8..<8 + Int(p[6])]; return
    case 0x28: clock = Array(p[8..<15]); return
    default: break
    }
    family == .yc500 ? first(p) : second(p)
  }

  private func put(_ layer: Int, _ slot: Int, _ p: [UInt8]) {
    // Like the real board: wireless key writes only reach the active profile.
    if !dropsPages, link == .usb || layer % 3 == Int(profile) { layers[layer].replaceSubrange(slot * 4..<slot * 4 + 4, with: p[8..<12]) }
  }
  private func get(_ layer: Int, _ page: Int) { reply = Array(layers[layer][page * 64..<page * 64 + 64]) }
  private func putMacro(_ p: [UInt8]) {
    let o = Int(p[2]) * 56
    for i in 0..<56 where o + i < 256 { macros[Int(p[1])][o + i] = p[8 + i] }
  }

  private func first(_ p: [UInt8]) {
    switch p[0] {
    case 0x05: profile = p[1]
    case 0x85: echo(p[0], [profile])
    case 0x06: flags = Array(p[2...4])
    case 0x86: echo(p[0], [0] + flags)
    case 0x11: debounce = p[2]
    case 0x91: echo(p[0], [0, debounce])
    case 0x12: sleepBytes = Array(p[8..<16])
    case 0x92: echo(p[0], sleepBytes)
    case 0x89: get(Int(p[1]), Int(p[2]))
    case 0x90: get(3 + Int(p[1]), Int(p[2]))
    case 0x13: put(Int(p[1]), Int(p[2]), p)
    case 0x15 where link != .usb:
      if p[1] == 2, !dropsPages { layers[3 + (flags[0] & 2 != 0 ? 1 : 0)].replaceSubrange(Int(p[2]) * 4..<Int(p[2]) * 4 + 4, with: p[8..<12]) }
    case 0x15: put(3 + Int(p[1]), Int(p[2]), p)
    case 0x16: putMacro(p)
    case 0x0C: for i in 0..<56 { picture[Int(p[4]) * 56 + i] = p[8 + i] }
    default: rejected += 1
    }
  }

  private func second(_ p: [UInt8]) {
    switch p[0] {
    case 0x04: profile = p[1]
    case 0x84: echo(p[0], [profile])
    case 0x06: debounce = p[1]
    case 0x86: echo(p[0], [debounce])
    case 0x11: sleepBytes = Array(p[8..<16])
    case 0x91: echo(p[0], [0, 0, 0, 0, 0, 0, 0] + sleepBytes)
    case 0x8A: get(Int(p[1]), Int(p[3]))
    case 0x90: get(3 + Int(p[2]), Int(p[4]))
    case 0x0A: put(Int(p[1]), Int(p[2]), p)
    case 0x10: put(3 + Int(p[2]), Int(p[3]), p)
    case 0x0B: putMacro(p)
    case 0x0C where p[2] == 0xFF: for i in 0..<Int(p[4]) { picture[Int(p[3]) * 56 + i] = p[8 + i] }
    default: rejected += 1
    }
  }
}
