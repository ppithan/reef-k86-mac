import Foundation
import ReefCore

// Protocol checks. Run with `swift run reefcheck`.
// `swift run reefcheck device` asks a connected K86 who it is, without writing.

if let i = CommandLine.arguments.firstIndex(of: "device-save"), i + 1 < CommandLine.arguments.count {
  do { try deviceSave(CommandLine.arguments[i + 1]) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "device-test"), i + 1 < CommandLine.arguments.count {
  do { try deviceTest(CommandLine.arguments[i + 1]) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "device-compare"), i + 1 < CommandLine.arguments.count {
  do { try deviceCompare(CommandLine.arguments[i + 1]) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if CommandLine.arguments.contains("device-colour") {
  do { try deviceColour() } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "device-key"), i + 1 < CommandLine.arguments.count, let n = Int(CommandLine.arguments[i + 1]), (0..<128).contains(n) {
  do { try deviceKey(n) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "device-macro"), i + 1 < CommandLine.arguments.count, let n = Int(CommandLine.arguments[i + 1]), (0..<Board.macroSlots).contains(n) {
  do { try deviceMacro(n, restoring: CommandLine.arguments.dropFirst(i + 2).first) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if CommandLine.arguments.contains("device-live") {
  do { try deviceLive() } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if CommandLine.arguments.contains("device-raw") {
  do { try deviceRaw() } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}
if CommandLine.arguments.contains("device") {
  do {
    let k = try Keyboard.connect()
    print("K86 model \(k.board.id), \(k.board.family), firmware \(k.firmware), over \(k.link.rawValue)")
    let s = try k.snapshot()
    print("profile \(s.profile + 1), light \(s.light?.effect.name ?? "?"), debounce \(s.debounce ?? -1) ms")
    print("key matrix recognised:", KeyLayout.of(k.board.family).matches(try k.keymap(profile: s.profile, fn: false)))
  } catch { print("✗ \(error.localizedDescription)"); exit(1) }
  exit(0)
}

var failures = 0, checks = 0
func check(_ what: String, _ ok: Bool) {
  checks += 1
  if !ok { failures += 1; print("✗ \(what)") }
}
func hex(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }

// Published example: identify is 8F with checksum 70.
check("identify packet", Array(Packet.make([0x8F]).prefix(8)) == hex("8f 00 00 00 00 00 00 70"))

var l = Light()
l.effect = .wave; l.speed = 4; l.brightness = 4; l.direction = 1; l.color = RGB(255, 0, 0)
check("light, first generation", Array(Packet.light(l, family: .yc500).prefix(9)) == hex("07 04 01 04 17 ff 00 00 d9"))
check("light, second generation", Packet.light(l, family: .gen2)[2] == 0)
l.color = .white
check("white is nudged", Array(Packet.light(l, family: .yc500)[5...7]) == [250, 250, 250])

l.effect = .music; l.direction = 2; l.rainbow = true
check("music, rainbow", Packet.light(l, family: .yc500)[1] == 22 && Packet.light(l, family: .yc500)[4] == 0x20)
l.rainbow = false
check("music, one colour", Packet.light(l, family: .yc500)[4] == 0x24)
check("music reads back", Light(reply: [0x87] + Packet.light(l, family: .yc500).dropFirst(), family: .yc500) == l)
l.effect = .screen
check("screen colour mode", Packet.light(l, family: .yc500)[1] == 21 && Packet.light(l, family: .yc500)[4] == 0)
let bands = (0..<16).map { UInt8($0 % 8) }  // 6 and 7 are out of range and must be capped
check("music levels, wireless", Array(Packet.music(bands, link: .bluetooth).prefix(10)) == hex("0d 10 32 54 55 10 32 54 55 00"))
check("music levels, cable", Array(Packet.music(bands, link: .usb)[7..<16]) == hex("f2 00 01 02 03 04 05 05 05"))
check("screen colour frame", Array(Packet.screenColour(RGB(255, 1, 2)).prefix(8)) == hex("0e ff 01 02 00 00 00 ef"))

check("combo encoding matches factory keymaps", KeyValue.combo([0xE0, 0xE3], 0x14)?.bytes == hex("00 e0 e3 14"))
check("three modifiers are refused", KeyValue.combo([0xE0, 0xE1, 0xE3], 4) == nil)
check("combo label", KeyValue.combo([0xE3], 6)!.label == "⌘ C")

for f in [Family.yc500, .gen2] {
let keys = KeyLayout.of(f).keys
check("\(f) 87 keys", keys.count == 87)
check("\(f) slots are unique, knob included", KeyLayout.of(f).editableSlots.count == 90)
check("\(f) no keys overlap", keys.allSatisfy { a in
  keys.allSatisfy { b in a.slot == b.slot || a.y != b.y || a.x + a.w <= b.x + 1e-9 || b.x + b.w <= a.x + 1e-9 }
})
}
let real = hex(realK86.replacingOccurrences(of: "\n", with: "").chunkedPairs).chunked(4).map(KeyValue.init)
check("real 1168 keymap fits slot for slot", KeyLayout.of(.yc500).editableSlots.allSatisfy { real[$0] == KeyLayout.of(.yc500).factory(slot: $0) })
check("real 1168 keymap refused by the other layout", !KeyLayout.of(.gen2).matches(real))

var m = Macro(name: "t")
m.repeats = 3
m.events = [.init(code: 4, pressed: true, delay: 50), .init(code: 4, pressed: false, delay: 0),
  .init(code: 0xF0, pressed: true, delay: 900), .init(code: 0xF0, pressed: false, delay: 127)]
check("macro bytes", Array(m.blob!.prefix(14)) == hex("03 00 04 b2 04 00 00 00 f0 80 84 03 f0 7f"))
let back = Macro.decode(m.blob!)
check("macro round trip", back.repeats == 3 && back.events.map { [Int($0.code), $0.pressed ? 1 : 0, $0.delay] }
  == m.events.map { [Int($0.code), $0.pressed ? 1 : 0, $0.delay] })
m.events = Array(repeating: .init(code: 4, pressed: true, delay: 500), count: 63)
check("oversized macro is refused", m.blob == nil)

// Two pixels wide, two tall: order must be down each column, high byte first.
let px: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
check("screen pixel order", Packet.rgb565(rgba: px, width: 2, height: 2) == hex("f8 00 00 1f 07 e0 ff ff"))

for f in [Family.yc500, .gen2] {
  let sim = SimulatedK86(family: f)
  do {
    let k = try Keyboard(sim)
    check("\(f) identified", k.board.family == f && k.firmware == (f == .yc500 ? "113" : "115"))
    let before = try k.snapshot()
    check("\(f) defaults", before.debounce == 5 && before.sleep?.deepWireless == 1680 && before.profile == 0)
    check("\(f) options only where documented", (before.options != nil) == (f == .yc500))

    var light = Light(); light.effect = .snake; light.speed = 3; light.direction = 1; light.color = RGB(10, 20, 30)
    try k.set(light)
    var side = SideLight(); side.effect = .breathing; side.speed = 1
    try k.set(side)
    try k.setDebounce(8)
    var sl = SleepTimes(); sl.bluetooth = 300
    try k.set(sl)
    try k.setProfile(2)
    let after = try k.snapshot()
    check("\(f) light sticks", after.light == light)
    check("\(f) side light sticks", after.side == side)
    check("\(f) debounce, sleep, profile stick", after.debounce == 8 && after.sleep == sl && after.profile == 2)

    check("\(f) matrix recognised", KeyLayout.of(f).matches(try k.keymap(profile: 0, fn: false)))
    check("\(f) other generation's layout refused", !KeyLayout.of(f == .gen2 ? .yc500 : .gen2).matches(try k.keymap(profile: 0, fn: false)))
    let right = f == .yc500 ? 95 : 101
    check("\(f) key write", try k.setKey(profile: 1, slot: right, fn: false, .media(0xCD)))
    check("\(f) key lands in its profile", try k.keymap(profile: 1, fn: false)[right] == .media(0xCD))
    check("\(f) other profile untouched", try k.keymap(profile: 0, fn: false)[right] == .key(79))
    check("\(f) Fn key write", try k.setKey(profile: 0, slot: 0, fn: true, .special(9)))
    check("\(f) Fn layer separate", try k.keymap(profile: 0, fn: false)[0] == .key(41))
    sim.dropsPages = true
    check("\(f) failed write is noticed", try !k.setKey(profile: 0, slot: 3, fn: false, .key(5)))

    var mac = Macro(name: "x"); mac.repeats = 2
    mac.events = (0..<60).map { .init(code: 4, pressed: $0 % 2 == 0, delay: 20) }
    try k.setMacro(slot: 7, mac)
    let read = try k.macro(slot: 7)
    check("\(f) multi-page macro", read.repeats == 2 && read.events.count == 60)
    mac.events = Array(mac.events.prefix(2))
    try k.setMacro(slot: 7, mac)
    check("\(f) shorter macro leaves nothing behind", try k.macroBytes(slot: 7) == mac.blob!)
    try k.eraseMacro(slot: 7)
    check("\(f) erased macro is gone", try k.macroBytes(slot: 7).allSatisfy { $0 == 0 })

    var colors = [RGB](repeating: .black, count: 128); colors[100] = RGB(1, 2, 3)
    try k.setPerKey(colors, brightness: 4)
    check("\(f) per-key colour", Array(sim.picture[300..<303]) == [1, 2, 3])

    let frame = [UInt8](repeating: 0xAB, count: Board.screenWidth * Board.screenHeight * 2)
    try k.show([.init(pixels: frame, delay: 0)], slot: 3) { _ in }
    check("\(f) screen upload is complete", sim.screen[3] == frame)
    let hello = sim.log.last { $0[0] == Op.screenAnnounce }!
    check("\(f) screen length and box", hello[4] == 0x20 && hello[5] == 0xFD && hello[10] == 240 && hello[11] == 135)

    let when = DateComponents(calendar: .init(identifier: .gregorian), year: 2026, month: 12, day: 17, hour: 9, minute: 5, second: 1).date!
    try k.setClock(when)
    check("\(f) clock", sim.clock == [0x07, 0xEA, 12, 17, 9, 5, 1])

    check("\(f) every packet well formed", sim.rejected == 0)
    check("\(f) nothing dangerous sent", sim.log.allSatisfy { !Op.forbidden.contains($0[0]) })
  } catch { check("\(f): \(error)", false) }
}

let bt = try Keyboard(SimulatedK86(link: .bluetooth))
do { try bt.show([.init(pixels: [0, 0], delay: 0)], slot: 0) { _ in }; check("screen needs cable", false) }
catch { check("screen needs cable", error as? ReefError == .needsCable) }

check("capped white reads as white", Light(reply: hex("87 01 03 04 07 b4 b4 b4"), family: .yc500)?.color == .white)
check("per-key mode is not read as red", Light(reply: hex("87 0d 03 04 00 00 c8 c8"), family: .yc500)?.color == Light().color)
check("factory Fn keys have names", ["0e 00 01 00", "0d 02 01 00", "13 03 00 00"].allSatisfy { KeyValue(hex($0)).label != "Custom" })
var tail = Macro(name: "tail"); tail.events = (0..<27).map { .init(code: 4, pressed: $0 % 2 == 0, delay: 20) }
check("whole macro slot is always sent", Packet.macro(slot: 0, blob: tail.blob!, family: .yc500).count == 5)
check("wireless write to another profile", try bt.setKey(profile: 2, slot: 90, fn: false, .key(104)))
check("wireless write moved the profile", try bt.activeProfile() == 2)
check("wireless Fn write", try bt.setKey(profile: 1, slot: 90, fn: true, .key(104)))
check("wireless Fn layer is shared", try (0..<3).allSatisfy { try bt.fnKeymap(profile: $0)[90] == .key(104) })

print(failures == 0 ? "✓ \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
