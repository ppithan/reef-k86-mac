import Foundation
import ReefCore

struct Backup: Codable {
  var board: UInt32
  var raw: Keyboard.Raw
  var base, fn: [[KeyValue]]
  var macros: [[UInt8]]
}

func readAll(_ k: Keyboard) throws -> Backup {
  Backup(
    board: k.board.id, raw: try k.raw(),
    base: try (0..<Board.profileCount).map { try k.keymap(profile: $0, fn: false) },
    fn: try (0..<Board.profileCount).map { try k.keymap(profile: $0, fn: true) },
    macros: try (0..<Board.macroSlots).map { try k.macroBytes(slot: $0) })
}

/// Same light as seen on the keys: the stored colour only counts when the
/// flags select a custom colour (7) instead of a preset or rainbow.
func sameLight(_ a: [UInt8], _ b: [UInt8]) -> Bool {
  a[0...4] == b[0...4] && (a[4] & 15 != 7 || a[5...7] == b[5...7])
}

func sameSettings(_ a: Keyboard.Raw, _ b: Keyboard.Raw) -> Bool {
  sameLight(a.light, b.light) && sameLight(a.side, b.side) && a.options == b.options
    && a.debounce == b.debounce && a.sleep == b.sleep && a.profile == b.profile
}

func same(_ a: Backup, _ b: Backup) -> [String] {
  var d: [String] = []
  if !sameLight(a.raw.light, b.raw.light) { d.append("light") }
  if !sameLight(a.raw.side, b.raw.side) { d.append("side lights") }
  if a.raw.options != b.raw.options { d.append("options") }
  if a.raw.debounce != b.raw.debounce { d.append("debounce") }
  if a.raw.sleep != b.raw.sleep { d.append("sleep") }
  if a.raw.profile != b.raw.profile { d.append("profile") }
  for p in 0..<Board.profileCount {
    for s in 0..<a.base[p].count where a.base[p][s] != b.base[p][s] { d.append("key p\(p + 1) slot \(s): \(a.base[p][s].bytes) vs \(b.base[p][s].bytes)") }
    for s in 0..<a.fn[p].count where a.fn[p][s] != b.fn[p][s] { d.append("fn p\(p + 1) slot \(s): \(a.fn[p][s].bytes) vs \(b.fn[p][s].bytes)") }
  }
  for m in a.macros.indices where a.macros[m] != b.macros[m] { d.append("macro \(m + 1)") }
  return d
}

func hexline(_ b: [UInt8], _ n: Int = 16) -> String { b.prefix(n).map { String(format: "%02x", $0) }.joined(separator: " ") }

/// `reefcheck device-save <file>`: reads everything twice and saves it.
func deviceSave(_ path: String) throws {
  let k = try Keyboard.connect()
  let t = Date()
  let a = try readAll(k)
  print(String(format: "full read: %.1f s", Date().timeIntervalSince(t)))
  let diff = same(a, try readAll(k))
  print(diff.isEmpty ? "two reads agree" : "READS DISAGREE: \(diff)")
  print("light   ", hexline(a.raw.light)); print("side    ", hexline(a.raw.side))
  print("options ", hexline(a.raw.options)); print("debounce", hexline(a.raw.debounce))
  print("sleep   ", hexline(a.raw.sleep)); print("profile ", hexline(a.raw.profile))
  let layout = KeyLayout.of(k.board.family)
  for p in 0..<Board.profileCount {
    let changed = layout.keys.filter { a.base[p][$0.slot] != $0.factory }
    print("profile \(p + 1): \(changed.count) keys differ from factory", changed.map { "\($0.legend)=\(a.base[p][$0.slot].label)" })
    print("  knob:", KeyLayout.KnobAction.allCases.map { a.base[p][layout.slot($0)].label })
  }
  for m in a.macros.indices where Set(a.macros[m]).count > 1 { print("macro slot \(m) in use:", hexline(a.macros[m])) }
  print("slot 49:", hexline(a.macros[49]))
  guard diff.isEmpty else { exit(1) }
  try JSONEncoder().encode(a).write(to: URL(fileURLWithPath: path))
  print("saved \(path)")
}

/// `reefcheck device-test <backup>`: changes one thing at a time, reads it
/// back, restores the original bytes, and stops at the first surprise.
func deviceTest(_ path: String) throws {
  let was = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
  let k = try Keyboard.connect()
  let layout = KeyLayout.of(k.board.family)
  if try k.activeProfile() != Int(was.raw.profile[1]) { try k.setProfile(Int(was.raw.profile[1])); usleep(1_500_000) }
  guard was.board == k.board.id, sameSettings(try k.raw(), was.raw), layout.matches(was.base[0]) else {
    print("✗ the keyboard no longer matches the backup; nothing was written"); exit(1)
  }
  func settle() { usleep(1_100_000) }
  func step(_ name: String, change: () throws -> Void, took: () throws -> Bool, restore: () throws -> Void, back: () throws -> Bool) throws {
    try change(); settle()
    let a = Result { try took() }
    try restore(); settle()
    let b = try back()
    let ok = (try? a.get()) == true
    print("\(ok && b ? "✓" : "✗") \(name): change \(ok ? "took" : "DID NOT TAKE"), original \(b ? "restored" : "NOT RESTORED")")
    if !ok || !b { exit(1) }
  }
  var l = Light(reply: was.raw.light, family: k.board.family)!
  l.effect = .solid; l.brightness = 2; l.color = RGB(0, 120, 255)
  let wantLight = Array(Packet.light(l, family: k.board.family)[1...7])
  try step("lighting", change: { try k.set(l) }, took: { Array(try k.raw().light[1...7]) == wantLight },
    restore: { try k.restoreLight(was.raw.light) }, back: { sameLight(try k.raw().light, was.raw.light) })

  var s = SideLight(reply: was.raw.side)!
  s.effect = .solid; s.brightness = 2; s.rainbow = false; s.color = RGB(0, 120, 255)
  let wantSide = Array(Packet.side(s)[1...7])
  try step("side lights", change: { try k.set(s) }, took: { Array(try k.raw().side[1...7]) == wantSide },
    restore: { try k.restoreSide(was.raw.side) }, back: { sameLight(try k.raw().side, was.raw.side) })

  let before = try k.snapshot()
  try step("debounce", change: { try k.setDebounce(5) }, took: { try k.snapshot().debounce == 5 },
    restore: { try k.setDebounce(before.debounce!) }, back: { try k.raw().debounce == was.raw.debounce })
  var nap = before.sleep!; nap.bluetooth = 300
  try step("sleep times", change: { try k.set(nap) }, took: { try k.snapshot().sleep == nap },
    restore: { try k.set(before.sleep!) }, back: { try k.raw().sleep == was.raw.sleep })
  var o = before.options!; o.sideOff.toggle()
  try step("options (side lights off)", change: { try k.set(o) }, took: { try k.snapshot().options == o },
    restore: { try k.set(before.options!) }, back: { try k.raw().options == was.raw.options })
  let other = (before.profile + 1) % Board.profileCount
  try step("switch profile", change: { try k.setProfile(other) }, took: { try k.snapshot().profile == other },
    restore: { try k.setProfile(before.profile) }, back: { try k.raw().profile == was.raw.profile })

  // Scroll Lock does nothing on a Mac, so it is the safest key to borrow.
  let scroll = layout.keys.first { $0.factory == .key(71) }!.slot
  func key(_ name: String, _ p: Int, _ slot: Int, fn: Bool, _ v: KeyValue) throws {
    let old = (fn ? was.fn : was.base)[p][slot]
    try step(name, change: { _ = try k.setKey(profile: p, slot: slot, fn: fn, v) },
      took: { try (fn ? k.fnKeymap(profile: p) : k.keymap(profile: p, fn: false))[slot] == v },
      restore: { _ = try k.setKey(profile: p, slot: slot, fn: fn, old) },
      back: { try (0..<Board.profileCount).allSatisfy { try k.keymap(profile: $0, fn: fn) == (fn ? was.fn : was.base)[$0] } })
  }
  try key("key remap, active profile", before.profile, scroll, fn: false, .key(104))
  try key("shortcut on a key", before.profile, scroll, fn: false, .combo([0xE0, 0xE3], 0x14)!)
  try key("Fn layer remap", before.profile, scroll, fn: true, .key(104))
  try key("knob press", before.profile, layout.slot(.press), fn: false, .media(0xCD))
  try key("key remap, another profile", other, scroll, fn: false, .key(104))
  try k.setProfile(before.profile); settle()

  for (name, n) in [("short macro", 6), ("long macro", 60)] {
    var m = Macro(name: "test"); m.events = (0..<n).map { .init(code: 4, pressed: $0 % 2 == 0, delay: 20) }
    try step(name, change: { try k.setMacro(slot: 49, m) }, took: { try k.macroBytes(slot: 49) == m.blob! },
      restore: { try k.restoreMacro(slot: 49, was.macros[49]) }, back: { try k.macroBytes(slot: 49) == was.macros[49] })
  }
  var long = Macro(name: "long"), short = Macro(name: "short")
  long.events = (0..<120).map { .init(code: 4, pressed: $0 % 2 == 0, delay: 20) }
  short.events = Array(long.events.prefix(2))
  try step("short macro over a long one leaves nothing", change: { try k.setMacro(slot: 49, long); try k.setMacro(slot: 49, short) },
    took: { try k.macroBytes(slot: 49) == short.blob! },
    restore: { try k.restoreMacro(slot: 49, was.macros[49]) }, back: { try k.macroBytes(slot: 49) == was.macros[49] })
  try step("erased macro is gone", change: { try k.setMacro(slot: 49, long); try k.eraseMacro(slot: 49) },
    took: { try k.macroBytes(slot: 49).allSatisfy { $0 == 0 } },
    restore: { try k.restoreMacro(slot: 49, was.macros[49]) }, back: { try k.macroBytes(slot: 49) == was.macros[49] })
  let diff = same(was, try readAll(k))
  print(diff.isEmpty ? "✓ full read-back is equivalent to the backup" : "✗ differs from the backup: \(diff)")
  exit(diff.isEmpty ? 0 : 1)
}

func deviceRaw() throws {
  let r = try Keyboard.connect().raw()
  for (n, b) in [("light", r.light), ("side", r.side), ("options", r.options), ("debounce", r.debounce), ("sleep", r.sleep), ("profile", r.profile)] {
    print(n.padding(toLength: 9, withPad: " ", startingAt: 0), hexline(b, 20))
  }
}


/// `reefcheck device-compare <backup>`: reads everything, lists differences.
func deviceCompare(_ path: String) throws {
  let was = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
  let diff = same(was, try readAll(try Keyboard.connect()))
  print(diff.isEmpty ? "✓ equivalent to the backup" : "differs: \(diff)")
}

/// `reefcheck device-colour`: what the board stores for a few colours.
func deviceColour() throws {
  let k = try Keyboard.connect()
  let raw = try k.raw().light
  var l = Light(reply: raw, family: k.board.family)!
  l.effect = .solid; l.rainbow = false
  for c in [RGB(255, 0, 0), RGB(0, 255, 0), RGB(255, 255, 0), RGB(255, 255, 255), RGB(200, 200, 200), RGB(128, 128, 128), RGB(255, 128, 64), RGB(0, 120, 255)] {
    l.color = c
    try k.set(l); usleep(1_000_000)
    print("sent", c.r, c.g, c.b, " stored", try k.raw().light[5...7].map { $0 })
  }
  try k.restoreLight(raw); usleep(1_000_000)
  print("restored:", sameLight(try k.raw().light, raw))
}

/// `reefcheck device-key <slot>`: what one slot holds, base and Fn.
func deviceKey(_ slot: Int) throws {
  let k = try Keyboard.connect()
  let p = try k.activeProfile()
  let b = try k.keymap(profile: p, fn: false)[slot], f = try k.fnKeymap(profile: p)[slot]
  print("profile \(p + 1) slot \(slot): \(b.label) \(b.bytes)  Fn: \(f.label) \(f.bytes)")
}

/// `reefcheck device-macro <slot> [backup]`: shows a macro slot. With a
/// backup file, first puts that slot back to what the backup holds.
func deviceMacro(_ slot: Int, restoring path: String?) throws {
  let k = try Keyboard.connect()
  if let path {
    let b = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    guard b.board == k.board.id else { throw ReefError.unsupported }
    try k.restoreMacro(slot: slot, b.macros[slot])
    usleep(1_100_000)
    print(try k.macroBytes(slot: slot) == b.macros[slot] ? "✓ slot \(slot) matches the backup" : "✗ slot \(slot) differs from the backup")
  }
  print("slot \(slot): \(try k.macro(slot: slot).events.count) steps,", hexline(try k.macroBytes(slot: slot)))
}

/// `reefcheck device-live`: runs both live modes for a few seconds, then puts
/// the lighting back.
func deviceLive() throws {
  let k = try Keyboard.connect()
  let was = try k.raw().light
  var l = Light(reply: was, family: k.board.family)!
  l.brightness = 4; l.direction = 0; l.rainbow = true
  defer {
    try? k.restoreLight(was); usleep(1_200_000)
    print("restored:", (try? sameLight(k.raw().light, was)) ?? false)
  }
  func run(_ name: String, _ e: Effect, _ seconds: Double, _ frame: (Double) -> [UInt8]) throws {
    l.effect = e
    try k.set(l); usleep(1_000_000)
    print(name, "stored:", hexline(try k.raw().light, 8), " reads as", Light(reply: try k.raw().light, family: k.board.family)?.effect.name ?? "?")
    let start = Date(); var n = 0, worst = 0.0
    while Date().timeIntervalSince(start) < seconds {
      let t = Date()
      if try k.stream(frame(t.timeIntervalSince(start))) { n += 1 }
      worst = max(worst, Date().timeIntervalSince(t))
      usleep(33_000)
    }
    print(String(format: "  %d frames, %.0f a second, slowest send %.0f ms", n, Double(n) / seconds, worst * 1000))
    print("  settings still readable:", (try? k.activeProfile()) != nil, hexline(try k.raw().light, 8))
  }
  try run("music", .music, 8) { t in
    Packet.music((0..<16).map { UInt8((sin(t * 4 + Double($0) * 0.5) * 2.5 + 2.5).rounded()) }, link: k.link)
  }
  try run("screen colour", .screen, 9) { t in
    Packet.screenColour([RGB(255, 0, 0), RGB(0, 255, 0), RGB(0, 0, 255)][min(2, Int(t / 3))])
  }
}
