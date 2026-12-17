import Foundation

public struct Snapshot: Sendable {
  public var board: Board
  public var link: Link
  public var firmware: String
  public var profile = 0
  public var light: Light?
  public var side: SideLight?
  public var options: Options?
  public var debounce: Int?
  public var sleep: SleepTimes?
  public var sharesFn = false
}

/// One open keyboard. Every method blocks, so call them from a single
/// background queue.
public final class Keyboard {
  public let board: Board
  public let firmware: String
  private let transport: Transport
  private var nextWrite = Date.distantPast
  private var lastStream = Date.distantPast
  private var nextPaint = Date.distantPast
  public var link: Link { transport.link }
  public var isSimulated: Bool { transport is SimulatedK86 }

  /// Opens the best available connection and proves it is a K86 before
  /// anything can be written.
  public static func connect() throws -> Keyboard {
    let found = Finder.candidates()
    guard !found.isEmpty else { throw ReefError.notFound }
    var errors: [Error] = []
    for c in found {
      do { return try Keyboard(Finder.open(c)) } catch { errors.append(error) }
    }
    // A missing permission is the one thing the user can fix, so it wins over
    // "asleep" from a receiver that is merely plugged in.
    throw errors.first { $0 as? ReefError == .permission } ?? errors[0]
  }

  public init(_ t: Transport) throws {
    transport = t
    do {
      let r = try Self.ask(t, Packet.make([Op.identify]))
      let id = (0..<4).reduce(UInt32(0)) { $0 | UInt32(r[1 + $1]) << (8 * $1) }
      guard let b = Board.known[id] else { throw ReefError.unknownBoard(id) }
      board = b
      var v = Int(r[8]) << 8 | Int(r[7])
      if b.family == .yc500 {
        let q = try Self.ask(t, Packet.make([Op.revision]))
        v = Int(q[2]) << 8 | Int(q[1])
      }
      firmware = String(v, radix: 16)
    } catch {
      t.close()
      throw error
    }
  }

  public func close() { transport.close() }

  // MARK: Plumbing

  /// Replies echo the opcode. A slow board answers with the previous reply,
  /// so a mismatch is retried instead of believed.
  private static func ask(_ t: Transport, _ p: [UInt8]) throws -> [UInt8] {
    for attempt in 0..<4 {
      if attempt > 0 { usleep(40_000) }
      if let r = try reply(t, p), r[0] == p[0] { return r }
    }
    throw ReefError.noReply
  }

  /// nil when the board stays silent, which it does for a moment after some
  /// writes. The pause lets a late answer pass, so it can't be mistaken for
  /// the answer to the next question.
  private static func reply(_ t: Transport, _ p: [UInt8]) throws -> [UInt8]? {
    try t.send(p)
    do { return try t.receive() } catch ReefError.noReply {
      usleep(400_000)
      return nil
    }
  }

  /// Sends one frame of a live effect. These stay in the board's memory, so
  /// they need no settling time; a frame that would interrupt a real write is
  /// dropped, since the next one replaces it anyway.
  @discardableResult public func stream(_ p: [UInt8]) throws -> Bool {
    guard p[0] == Op.streamMusic || p[0] == Op.streamColour else { throw ReefError.blocked }
    guard nextWrite.timeIntervalSinceNow <= 0 else { return false }
    try transport.send(p)
    lastStream = Date()
    return true
  }

  /// Lets any answer to a streamed frame pass before a question is asked.
  private func quiet() {
    let t = lastStream.addingTimeInterval(0.15).timeIntervalSinceNow
    if t > 0 { Thread.sleep(forTimeInterval: t) }
  }

  private func ask(_ header: [UInt8]) throws -> [UInt8] { quiet(); return try Self.ask(transport, Packet.make(header)) }

  /// Settings live in flash; back-to-back writes can hang the board.
  private func write(_ p: [UInt8], settle: Double) throws {
    guard !Op.forbidden.contains(p[0]) else { throw ReefError.blocked }
    let wait = nextWrite.timeIntervalSinceNow
    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    try transport.send(p)
    nextWrite = Date().addingTimeInterval(settle)
  }

  // MARK: Reading

  public func snapshot() throws -> Snapshot {
    let f = board.family
    var s = Snapshot(board: board, link: link, firmware: firmware)
    s.sharesFn = sharesFn
    s.profile = min(Int(try ask([f.getProfile])[1]), Board.profileCount - 1)
    s.light = Light(reply: try ask([Op.getLight]), family: f)
    s.side = SideLight(reply: try ask([Op.getSide]))
    if f == .yc500 { s.options = Options(reply: try ask([0x86])) }
    let d = try ask([f.getDebounce])
    s.debounce = Int(d[f == .yc500 ? 2 : 1])
    s.sleep = SleepTimes(reply: try ask([f.getSleep]), family: f)
    return s
  }

  private func page(_ p: [UInt8]) throws -> [UInt8] {
    quiet()
    for _ in 0..<4 { if let r = try Self.reply(transport, p) { return r } }
    throw ReefError.noReply
  }

  public func keymap(profile: Int, fn: Bool) throws -> [KeyValue] {
    var raw: [UInt8] = []
    for g in 0..<8 { raw += try page(Packet.readKeys(profile: profile, page: g, fn: fn, family: board.family)) }
    return raw.chunked(4).map(KeyValue.init)
  }

  /// Without a cable, first-generation boards have one Fn layer for all
  /// profiles: layer 0, or layer 1 with the back switch on Mac.
  public var sharesFn: Bool { board.family == .yc500 && link != .usb }

  private func fnLayer(profile: Int) throws -> Int {
    guard sharesFn else { return profile }
    return Options(reply: try ask([0x86]))?.macMode == true ? 1 : 0
  }

  /// The Fn layer that is in force for a profile.
  public func fnKeymap(profile: Int) throws -> [KeyValue] {
    try keymap(profile: fnLayer(profile: profile), fn: true)
  }

  public func macro(slot: Int) throws -> (repeats: Int, events: [MacroEvent]) {
    var raw: [UInt8] = []
    for g in 0..<4 { raw += try page(Packet.make([Op.getMacro, UInt8(slot), UInt8(g)])) }
    return Macro.decode(raw)
  }

  // MARK: Writing

  public func set(_ l: Light) throws { try write(Packet.light(l, family: board.family), settle: 0.6) }
  public func set(_ s: SideLight) throws { try write(Packet.side(s), settle: 0.6) }
  public func set(_ o: Options) throws {
    guard board.family == .yc500 else { throw ReefError.unsupported }
    try write(o.packet, settle: 1)
  }
  /// Changes options from what the board holds now, so a Win lock or Mac
  /// switch flipped on the keyboard itself is never undone.
  public func changeOptions(_ change: (inout Options) -> Void) throws -> Options {
    guard var o = Options(reply: try ask([0x86])) else { throw ReefError.unsupported }
    change(&o)
    try set(o)
    return o
  }
  public func options() throws -> Options? { board.family == .yc500 ? Options(reply: try ask([0x86])) : nil }
  public func setDebounce(_ ms: Int) throws { try write(Packet.debounce(ms, family: board.family), settle: 1) }
  public func set(_ s: SleepTimes) throws { try write(Packet.sleep(s, family: board.family), settle: 1) }
  public func setProfile(_ p: Int) throws { try write(Packet.make([board.family.setProfile, UInt8(p)]), settle: 1) }

  public func activeProfile() throws -> Int { Int(try ask([board.family.getProfile])[1]) }

  /// Without a cable the board only takes key writes for its active profile
  /// and silently drops the rest, so this makes `profile` active first.
  /// Callers writing other profiles switch back when they are done.
  private func activate(_ profile: Int) throws {
    guard link != .usb, try activeProfile() != profile else { return }
    try setProfile(profile)
    for _ in 0..<5 {
      usleep(1_000_000)  // it loads the profile first and ignores everything else
      if try activeProfile() == profile { return }
    }
    throw ReefError.noReply
  }

  /// Writes one key and reads it back. False means the board kept the old value.
  public func setKey(profile: Int, slot: Int, fn: Bool, _ v: KeyValue) throws -> Bool {
    if fn, sharesFn {
      // Measured on a real 1168: only index 2 is accepted, and it lands in the
      // layer in use, whichever profile is active.
      try write(Packet.writeKey(profile: 2, slot: slot, fn: true, value: v, family: board.family), settle: 0.4)
      let layer = try fnLayer(profile: profile)
      return try readsBack(Packet.readKeys(profile: layer, page: slot / 16, fn: true, family: board.family), slot, v)
    }
    try activate(profile)
    try write(Packet.writeKey(profile: profile, slot: slot, fn: fn, value: v, family: board.family), settle: 0.4)
    return try readsBack(Packet.readKeys(profile: profile, page: slot / 16, fn: fn, family: board.family), slot, v)
  }

  private func readsBack(_ q: [UInt8], _ slot: Int, _ v: KeyValue) throws -> Bool {
    for _ in 0..<4 {
      usleep(120_000)
      let r = try page(q)
      let i = (slot % 16) * 4
      if Array(r[i..<(i + 4)]) == v.bytes { return true }
    }
    return false
  }

  public func setMacro(slot: Int, _ m: Macro) throws {
    guard let blob = m.blob else { return }
    for p in Packet.macro(slot: slot, blob: blob, family: board.family) { try write(p, settle: 0.1) }
    nextWrite = Date().addingTimeInterval(1)
  }

  public func setPerKey(_ colors: [RGB], brightness: Int) throws {
    // Uploads land in flash. Faster than this has hung sibling boards until
    // they were replugged, as has switching to a mode that is already on.
    let wait = nextPaint.timeIntervalSinceNow
    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    for p in Packet.perKey(colors, family: board.family) { try write(p, settle: 0.1) }
    nextWrite = Date().addingTimeInterval(2)
    nextPaint = Date().addingTimeInterval(10)
    Thread.sleep(forTimeInterval: 2)
    let now = Light(reply: try ask([Op.getLight]), family: board.family)
    if now?.effect != .perKey || now?.brightness != brightness {
      var l = Light()
      l.effect = .perKey
      l.brightness = brightness
      try set(l)
    }
  }

  public func setClock(_ d: Date = Date()) throws { try write(Packet.clock(d), settle: 0.2) }

  public func factoryReset() throws {
    try write(Packet.make([board.family.reset]), settle: 4)
    Thread.sleep(forTimeInterval: 4)
  }

  public struct Frame: Sendable {
    public let pixels: [UInt8]  // RGB565, from Packet.rgb565
    public let delay: UInt8  // 10 ms units
    public init(pixels: [UInt8], delay: UInt8) { (self.pixels, self.delay) = (pixels, delay) }
  }

  public func show(_ frames: [Frame], slot: Int, progress: (Double) -> Void) throws {
    guard link == .usb else { throw ReefError.needsCable }
    guard let first = frames.first, frames.count <= 255 else { return }
    let still = frames.count == 1
    let hello = Packet.announce(
      frame: still ? slot : 0, frames: frames.count, delay: still ? 0 : first.delay,
      byteCount: first.pixels.count, slot: slot)
    var ready = false
    for _ in 0..<10 where !ready {
      try write(hello, settle: 0)
      usleep(85_000)
      let r = try transport.receive()
      ready = r[0] == hello[0] && r[1] == 1
    }
    guard ready else { throw ReefError.screenBusy }
    usleep(100_000)
    let pages = (first.pixels.count + Packet.pageData - 1) / Packet.pageData
    for (f, frame) in frames.enumerated() {
      for g in 0..<pages {
        let a = g * Packet.pageData, b = min(a + Packet.pageData, frame.pixels.count)
        try write(
          Packet.screenPage(
            frame: still ? slot : f, frames: frames.count, delay: still ? 0 : frame.delay, page: g,
            data: frame.pixels[a..<b]), settle: 0)
        if g % 40 == 0 { progress((Double(f) + Double(g) / Double(pages)) / Double(frames.count)) }
      }
    }
    progress(1)
    nextWrite = Date().addingTimeInterval(2)
  }
}

/// Raw access for `reefcheck`, so a test can put back the exact bytes it found.
extension Keyboard {
  public struct Raw: Codable, Equatable {
    public var light, side, options, debounce, sleep, profile: [UInt8]
  }

  public func raw() throws -> Raw {
    let f = board.family
    return Raw(
      light: try ask([Op.getLight]), side: try ask([Op.getSide]),
      options: f == .yc500 ? try ask([0x86]) : [], debounce: try ask([f.getDebounce]),
      sleep: try ask([f.getSleep]), profile: try ask([f.getProfile]))
  }

  public func macroBytes(slot: Int) throws -> [UInt8] {
    try (0..<4).flatMap { try page(Packet.make([Op.getMacro, UInt8(slot), UInt8($0)])) }
  }

  /// Puts a light reply back. The firmware dims pure white (FF is stored as
  /// B4), so white goes out as 250, the value the vendor's app uses.
  public func restoreLight(_ r: [UInt8]) throws { try write(Packet.makeLight([Op.setLight] + Self.undimmed(r)), settle: 0.6) }
  public func restoreSide(_ r: [UInt8]) throws { try write(Packet.makeLight([Op.setSide] + Self.undimmed(r)), settle: 0.6) }
  private static func undimmed(_ r: [UInt8]) -> [UInt8] {
    r[5...7].allSatisfy { $0 == 255 } ? r[1...4] + [250, 250, 250] : Array(r[1...7])
  }

  /// Writes all 256 bytes, trailing zeros included, so nothing is left behind.
  public func restoreMacro(slot: Int, _ bytes: [UInt8]) throws {
    let pages = bytes.chunked(Packet.pageData)
    for (i, p) in pages.enumerated() {
      try write(Packet.make(
        [board.family.setMacro, UInt8(slot), UInt8(i), UInt8(Packet.pageData), i == pages.count - 1 ? 1 : 0], payload: p), settle: 0.1)
    }
    nextWrite = Date().addingTimeInterval(1)
  }
}
