import AppKit
import Observation
import ReefCore
import SwiftUI

enum Tab: String, CaseIterable, Identifiable {
  case lighting = "Lighting", keys = "Keys", macros = "Macros", screen = "Screen", settings = "Settings"
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .lighting: "lightbulb.max"
    case .keys: "keyboard"
    case .macros: "record.circle"
    case .screen: "photo.tv"
    case .settings: "slider.horizontal.3"
    }
  }
}

/// What gets saved on disk and what export/import moves around.
struct Saved: Codable, Equatable {
  var macros: [Macro] = []
  var paint: [RGB] = .init(repeating: RGB(0, 190, 255), count: 128)
  var syncClock = true
}

struct SettingsFile: Codable {
  var version = 1
  var light: Light
  var side: SideLight
  var base: [[KeyValue]]
  var fn: [[KeyValue]]
  var macros: [Macro]
  var paint: [RGB]
}

@MainActor @Observable
final class AppModel {
  static let shared = AppModel()
  enum Status: Equatable { case searching, permission, connected, failed(String) }

  var tab: Tab = .lighting
  var selectedSlot: Int?
  var status: Status = .searching
  var demo = false
  var info: Snapshot?
  var light = Light()
  var side = SideLight()
  var options: Options?
  var debounce = 5
  var sleep = SleepTimes()
  var profile = 0
  var base: [[KeyValue]] = []
  var fn: [[KeyValue]] = []
  var matrixKnown = false
  var saved = Saved() { didSet { if saved != oldValue { persist() } } }
  var message: Message?
  var upload: Double?
  var restoring: Double?

  /// What the window shows while it waits: connecting, or resetting.
  var busy: String?
  /// Artwork lives here so it survives a visit to another tab.
  let art = Artwork()
  /// Macros changed since they last reached the keyboard, this session.
  var unsavedMacros: Set<UUID> = []
  /// The painting last sent. The board can't report it back.
  private var sentPaint: Painting?
  struct Painting: Equatable { var colors: [RGB]; var brightness: Int }
  var paintSaved: Bool { sentPaint == Painting(colors: saved.paint, brightness: light.brightness) }

  struct Message: Equatable { var text: String; var bad: Bool; var undo = false }
  @ObservationIgnored private var undoAction: (() -> Void)?

  var connected: Bool { status == .connected }
  var layout: KeyLayout { .of(info?.board.family ?? .yc500) }

  @ObservationIgnored private let queue = DispatchQueue(label: "reef.keyboard", qos: .userInitiated)
  @ObservationIgnored private nonisolated(unsafe) var keyboard: Keyboard?  // only touched on `queue`
  @ObservationIgnored private var seen: Set<UInt64> = []
  @ObservationIgnored private var watcher: Timer?
  @ObservationIgnored private var pending: [(key: String, job: @Sendable (Keyboard) throws -> Void)] = []
  /// Off until the library is loaded, so launching never rewrites it.
  @ObservationIgnored var persists = false
  @ObservationIgnored private var draining = false
  /// Goes up with every connect, so late results from an older one are dropped.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var hadPermission = false
  @ObservationIgnored private var failures = 0
  @ObservationIgnored private var retryAt = Date.distantFuture
  // Last values the board reported or was sent, so echoes never cause writes.
  @ObservationIgnored private var boardLight: Light? {
    didSet {
      if let l = boardLight, !l.effect.isLive { beforeLive = l }
      updateLive()
    }
  }
  /// What to leave on the keys when Reef quits during a live effect.
  @ObservationIgnored private var beforeLive: Light?
  let live = LiveLights()
  @ObservationIgnored private var boardSide: SideLight?
  @ObservationIgnored private var messageTask: Task<Void, Never>?

  init() {
    if let s = Self.library() { saved = s }
    persists = true
    live.send = { [weak self] p, done in
      guard let self else { return done(false) }
      self.queue.async {
        let ok = (try? self.keyboard?.stream(p)) ?? false
        // A silent board would fail 30 times a second; give it a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + (ok ? 0 : 0.25)) { MainActor.assumeIsolated { done(ok) } }
      }
    }
  }

  private func updateLive() { live.run(connected ? boardLight?.effect : nil, link: info?.link ?? .bluetooth) }

  /// Live effects go dark without Reef, so quitting puts the last ordinary
  /// one back first.
  func parkLights(_ done: @escaping @MainActor () -> Void) {
    guard connected, let b = boardLight, b.effect.isLive else { return done() }
    var l = beforeLive ?? b
    if l.effect.isLive { (l.effect, l.direction, l.rainbow) = (.solid, 0, false) }
    let back = l
    boardLight = back  // also stops the stream
    var finished = false
    let end: @MainActor () -> Void = { if !finished { finished = true; done() } }
    queue.async { [self] in
      try? keyboard?.set(back)
      Task { @MainActor in end() }
    }
    Task { try? await Task.sleep(for: .seconds(3)); end() }
  }

  // MARK: -

  // MARK: Connection

  func start() {
    guard watcher == nil else { return }
    seen = Finder.fingerprint()
    hadPermission = Permission.granted
    connect()
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    watcher = .scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
  }

  private func poll() {
    guard !demo, upload == nil, restoring == nil else { return }
    let now = Finder.fingerprint()
    let allowed = Permission.granted
    var retry = false
    if case .failed = status { retry = Date() > retryAt }
    if now != seen || allowed != hadPermission || retry {
      seen = now
      hadPermission = allowed
      connect()
    }
  }

  /// Picks up a profile or lock changed on the keyboard itself.
  private func refresh() {
    guard connected, upload == nil, restoring == nil else { return }
    enqueue("refresh") { [self] k in
      let p = try k.activeProfile(), o = try k.options()
      Task { @MainActor in
        guard self.pending.isEmpty else { return }
        if p < Board.profileCount { self.profile = p }
        self.options = o
      }
    }
  }

  /// macOS applies a new Input Monitoring grant to fresh processes only.
  func relaunch() {
    // Lights first: two copies must never talk to the keyboard at once.
    parkLights {
      let c = NSWorkspace.OpenConfiguration()
      c.createsNewApplicationInstance = true
      NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { app, _ in
        if app != nil { Task { @MainActor in NSApp.terminate(nil) } }
      }
    }
  }

  func connect() {
    // Leaving the demo drops whatever was tried there. Loaded while `demo` is
    // still set, so this can't write.
    if demo, persists { saved = Self.library() ?? Saved() }
    if demo { unsavedMacros = [] }
    demo = false
    open { try Keyboard.connect() }
  }

  func startDemo() {
    demo = true
    open { try Keyboard(SimulatedK86()) }
  }

  private func open(_ make: @escaping @Sendable () throws -> Keyboard) {
    generation += 1
    let g = generation
    status = .searching
    live.run(nil, link: .bluetooth)
    busy = "Connecting…"
    pending = []
    // An undo from one library must not land in another.
    (undoAction, message) = (nil, nil)
    // Nothing from the last keyboard may be edited, exported or restored.
    (base, fn, matrixKnown) = ([], [], false)
    (upload, restoring) = (nil, nil)
    queue.async { [self] in
      keyboard?.close()
      keyboard = nil
      do {
        let k = try make()
        keyboard = k
        let snap = try k.snapshot()
        Task { @MainActor in if g == self.generation { self.adopt(snap) } }
        let maps = try Self.readMaps(k)
        Task { @MainActor in if g == self.generation { self.adopt(maps.0, maps.1) } }
        // Pages carry no page number, so the copy kept for good must read the
        // same twice. Edits wait behind this on the queue.
        let url = Self.file(Self.originalsFile(snap))
        let layout = KeyLayout.of(snap.board.family)
        if !(k.isSimulated), !FileManager.default.fileExists(atPath: url.path), maps.0.allSatisfy(layout.matches),
          let again = try? Self.readMaps(k), again == maps {
          try? JSONEncoder().encode([maps.0, maps.1]).write(to: url, options: .atomic)
        }
      } catch {
        let e = error
        Task { @MainActor in
          guard g == self.generation else { return }
          self.busy = nil
          self.failures += 1
          self.retryAt = Date().addingTimeInterval(min(60, 4 * pow(2, Double(self.failures))))
          switch e as? ReefError {
          case .notFound: self.status = .searching
          case .permission: self.status = .permission
          default: self.status = .failed(e.localizedDescription)
          }
        }
      }
    }
  }

  private nonisolated static func readMaps(_ k: Keyboard) throws -> ([[KeyValue]], [[KeyValue]]) {
    let p = 0..<Board.profileCount
    return (try p.map { try k.keymap(profile: $0, fn: false) }, try p.map { try k.fnKeymap(profile: $0) })
  }

  private func adopt(_ s: Snapshot) {
    info = s
    light = s.light ?? light
    side = s.side ?? side
    options = s.options
    debounce = s.debounce.map { min(max($0, 1), 10) } ?? debounce
    sleep = s.sleep ?? sleep
    profile = s.profile
    status = .connected
    (boardLight, boardSide) = (s.light, s.side)
    busy = nil
    sentPaint = light.effect == .perKey ? Painting(colors: saved.paint, brightness: light.brightness) : nil
    if saved.syncClock { enqueue("clock") { try $0.setClock() } }
  }

  private func adopt(_ b: [[KeyValue]], _ f: [[KeyValue]]) {
    failures = 0
    (base, fn) = (b, f)
    matrixKnown = b.allSatisfy { $0.count == 128 } && b.contains { layout.matches($0) }
  }

  // MARK: Writes

  /// Queues a write. A newer write with the same key replaces one still
  /// waiting, so a slider drag ends as one or two packets. It goes to the back:
  /// whatever the user did last must also reach the keyboard last.
  func enqueue(_ key: String, _ job: @escaping @Sendable (Keyboard) throws -> Void) {
    pending.removeAll { $0.key == key }
    pending.append((key, job))
    drain()
  }

  private func waiting(_ key: String) -> Bool { pending.contains { $0.key.hasPrefix(key) } }

  /// Queues a setting. If the board refuses it, the window goes back to what
  /// the board holds, unless a newer choice is on its way.
  private func enqueueSetting(_ key: String, _ job: @escaping @Sendable (Keyboard) throws -> Void) {
    enqueue(key) { [self] k in
      do { try job(k) } catch {
        if let s = try? k.snapshot() {
          Task { @MainActor in
            if !self.waiting("profile") { self.profile = s.profile }
            if !self.waiting("option-") { self.options = s.options }
            if !self.waiting("debounce"), let d = s.debounce { self.debounce = min(max(d, 1), 10) }
            if !self.waiting("sleep"), let t = s.sleep { self.sleep = t }
          }
        }
        throw error
      }
    }
  }

  private func drain() {
    guard !draining, !pending.isEmpty else { return }
    draining = true
    let next = pending.removeFirst()
    queue.async { [self] in
      var failure: Error?
      if let k = keyboard { do { try next.job(k) } catch { failure = error } }
      let f = failure
      Task { @MainActor in
        if let f { self.say(f.localizedDescription, bad: true) }
        self.draining = false
        self.drain()
      }
    }
  }

  /// Reports something just thrown away, with a button to get it back.
  func undoable(_ text: String, _ undo: @escaping () -> Void) {
    say(text)
    undoAction = undo
    message?.undo = true
    messageTask?.cancel()
    messageTask = Task {
      try? await Task.sleep(for: .seconds(10))
      if !Task.isCancelled { (message, undoAction) = (nil, nil) }
    }
  }

  func undo() {
    let u = undoAction
    (message, undoAction) = (nil, nil)
    messageTask?.cancel()
    u?()
  }

  func say(_ text: String, bad: Bool = false) {
    message = Message(text: text, bad: bad)
    undoAction = nil
    AccessibilityNotification.Announcement(text).post()
    messageTask?.cancel()
    messageTask = Task {
      try? await Task.sleep(for: .seconds(bad ? 6 : 2.5))
      if !Task.isCancelled { message = nil }
    }
  }

  // MARK: Lighting

  func applyLight() {
    // Painting is stored in the board separately; that has its own button.
    guard light.effect != .perKey, light != boardLight else { return }
    // Without access the keys would only go dark; the Lighting tab asks first.
    if light.effect == .screen, !ScreenAverage.allowed { return }
    let l = light
    boardLight = l
    sentPaint = nil  // the painting is no longer what the board shows
    unmuteLights()
    enqueue("light") { [self] k in
      do { try k.set(l) } catch { Task { @MainActor in self.boardLight = nil }; throw error }
    }
  }

  func applySide() {
    guard side != boardSide else { return }
    let s = side
    boardSide = s
    enqueue("side") { [self] k in
      do { try k.set(s) } catch { Task { @MainActor in self.boardSide = nil }; throw error }
    }
  }

  /// The "lights off" bit hides every effect, so choosing one clears it.
  private func unmuteLights() {
    if options?.lightsOff == true { setOption(\.lightsOff, false) }
  }

  func applyPaint() {
    let c = saved.paint, b = light.brightness
    boardLight = nil
    sentPaint = nil
    unmuteLights()
    enqueue("paint") { [self] k in
      try k.setPerKey(c, brightness: b)
      Task { @MainActor in
        if self.boardLight == nil { self.sentPaint = Painting(colors: c, brightness: b) }
        self.say("Colours saved to keyboard")
      }
    }
  }

  func setOption(_ path: WritableKeyPath<Options, Bool>, _ on: Bool) {
    options?[keyPath: path] = on
    enqueueSetting("option-\(path.hashValue)") { [self] k in
      let o = try k.changeOptions { $0[keyPath: path] = on }
      Task { @MainActor in if !self.waiting("option-") { self.options = o } }
    }
  }
  func applyDebounce() { let d = debounce; enqueueSetting("debounce") { try $0.setDebounce(d) } }
  func applySleep() { let s = sleep; enqueueSetting("sleep") { try $0.set(s) } }
  func selectProfile(_ p: Int) {
    profile = p
    enqueueSetting("profile") { try $0.setProfile(p) }
  }

  // MARK: Keys

  func value(_ slot: Int, fn isFn: Bool) -> KeyValue {
    let m = isFn ? fn : base
    guard profile < m.count, slot < m[profile].count else { return .none }
    return m[profile][slot]
  }

  /// What a key does, with macros called by the names the user gave them.
  func label(_ v: KeyValue) -> String {
    if let m = v.macroSlot, m < saved.macros.count { return saved.macros[m].name }
    return v.label
  }

  func isRemapped(_ slot: Int, fn isFn: Bool) -> Bool {
    let v = value(slot, fn: isFn)
    return isFn ? v != .none : !base.isEmpty && v != layout.factory(slot: slot)
  }

  /// Shows the new key at once and puts the old one back if the board refuses.
  func assign(_ v: KeyValue, to slot: Int, fn isFn: Bool) {
    guard matrixKnown, v != value(slot, fn: isFn) else { return }
    if let m = v.macroSlot, m < saved.macros.count {
      guard saved.macros[m].fits else { return say("“\(saved.macros[m].name)” is too long for the keyboard.", bad: true) }
      storeMacro(m)
    }
    write(v, slot, profile, isFn)
  }

  private func write(_ v: KeyValue, _ slot: Int, _ p: Int, _ isFn: Bool) {
    let old = (isFn ? fn : base)[p][slot]
    store(v, slot, p, isFn)
    let key = keyJob(slot, p, isFn)
    enqueue(key) { [self] k in
      let result = Result { try k.setKey(profile: p, slot: slot, fn: isFn, v) }
      if (try? result.get()) != true {
        // `old` may itself never have reached the board, or `v` may have.
        let now = Self.read(k, slot, p, isFn) ?? old
        Task { @MainActor in
          guard !self.waiting(key) else { return }
          self.store(now, slot, p, isFn)
          if now != v { self.say("The keyboard kept the old key. Try again, or use the USB cable.", bad: true) }
        }
      }
    }
  }

  /// Ends in a dash so no name is the start of another.
  private func keyJob(_ slot: Int, _ p: Int, _ isFn: Bool) -> String {
    "key-\(isFn && info?.sharesFn == true ? 0 : p)-\(slot)-\(isFn)-"
  }

  private nonisolated static func read(_ k: Keyboard, _ slot: Int, _ p: Int, _ isFn: Bool) -> KeyValue? {
    (try? isFn ? k.fnKeymap(profile: p) : k.keymap(profile: p, fn: false))?[slot]
  }

  private func store(_ v: KeyValue, _ slot: Int, _ p: Int, _ isFn: Bool) {
    guard p < base.count, p < fn.count else { return }  // reconnecting
    if isFn {
      for q in fn.indices where q == p || info?.sharesFn == true { fn[q][slot] = v }
    } else { base[p][slot] = v }
  }

  func resetKey(_ slot: Int, fn isFn: Bool) {
    if !isFn, let f = layout.factory(slot: slot) { return assign(f, to: slot, fn: false) }
    guard let o = originals(), profile < o[1].count, slot < o[1][profile].count else { return assign(.none, to: slot, fn: true) }
    assign(o[1][profile][slot], to: slot, fn: true)
  }

  /// The Fn layers read differently without a cable, so each keeps its own copy.
  private nonisolated static func originalsFile(_ s: Snapshot) -> String {
    "original-\(s.board.id)\(s.sharesFn ? "-wireless" : "").json"
  }

  private func originals() -> [[[KeyValue]]]? {
    guard let info, !demo, let d = try? Data(contentsOf: Self.file(Self.originalsFile(info))) else { return nil }
    let o = try? JSONDecoder().decode([[[KeyValue]]].self, from: d)
    guard let o, o.count == 2, o.allSatisfy({ $0.count == Board.profileCount && $0.allSatisfy { $0.count == 128 && $0.allSatisfy { $0.bytes.count == 4 } } })
    else { return nil }
    return o
  }

  func storeMacro(_ i: Int, announce: Bool = false) {
    let m = saved.macros[i]
    guard m.fits else { return say("“\(m.name)” is too long for the keyboard.", bad: true) }
    enqueue("macro-\(i)") { [self] k in
      try k.setMacro(slot: i, m)
      Task { @MainActor in
        if self.saved.macros.first(where: { $0.id == m.id }) == m { self.unsavedMacros.remove(m.id) }
        if announce { self.say("Macro saved to keyboard") }
      }
    }
  }

  /// Makes these keyboard slots match the list, erasing any it no longer fills.
  func syncMacros(_ slots: Range<Int>) {
    for i in slots {
      if i < saved.macros.count, saved.macros[i].fits { storeMacro(i) } else { enqueue("macro-\(i)") { try $0.eraseMacro(slot: i) } }
    }
  }

  /// Saves a macro, and updates keys that use it: the playback mode is stored
  /// with the key, not with the macro.
  func saveMacro(_ i: Int) {
    let m = saved.macros[i]
    guard m.fits else { return storeMacro(i) }
    storeMacro(i, announce: true)
    let want = KeyValue.macro(i, mode: m.mode)
    var moved = false
    for p in base.indices {
      for s in base[p].indices where base[p][s].macroSlot == i && base[p][s] != want { write(want, s, p, false); moved = moved || p != profile }
      if p == 0 || info?.sharesFn != true {
        for s in fn[p].indices where fn[p][s].macroSlot == i && fn[p][s] != want { write(want, s, p, true); moved = moved || p != profile }
      }
    }
    if moved { selectProfile(profile) }
  }

  /// Keys bound to a macro, so deleting one never leaves a key misfiring.
  func macroUsed(_ i: Int) -> Bool { (base + fn).contains { $0.contains { $0.macroSlot == i } } }

  // MARK: Screen

  func show(_ frames: [Keyboard.Frame], slot: Int) {
    upload = 0
    enqueue("screen") { [self] k in
      defer { Task { @MainActor in self.upload = nil } }
      try k.show(frames, slot: slot) { p in Task { @MainActor in if self.upload != nil { self.upload = p } } }
      Task { @MainActor in self.say("Saved to screen slot \(slot + 1)") }
    }
  }

  func syncClock() {
    enqueue("clock") { [self] k in
      try k.setClock()
      Task { @MainActor in self.say("Keyboard clock set") }
    }
  }

  // MARK: Backup

  func export() {
    guard base.count == Board.profileCount else { return }
    let p = NSSavePanel()
    p.nameFieldStringValue = "K86 settings.reef.json"
    guard p.runModal() == .OK, let url = p.url else { return }
    let b = SettingsFile(light: light, side: side, base: base, fn: fn, macros: saved.macros, paint: saved.paint)
    do { try JSONEncoder().encode(b).write(to: url, options: .atomic); say("Settings exported") }
    catch { say("Couldn't save the file: \(error.localizedDescription)", bad: true) }
  }

  func importBundle() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.json]
    guard p.runModal() == .OK, let url = p.url else { return }
    guard let d = try? Data(contentsOf: url), let b = try? JSONDecoder().decode(SettingsFile.self, from: d), b.version == 1,
      b.base.count == Board.profileCount, b.fn.count == Board.profileCount,
      (b.base + b.fn).allSatisfy({ $0.count == 128 && $0.allSatisfy { $0.bytes.count == 4 } }),
      b.paint.count == 128, b.macros.count <= Board.macroSlots
    else { return say("That file isn't a Reef settings export.", bad: true) }
    // The two K86 generations keep the same keys in different slots.
    guard b.base.contains(where: layout.matches) else {
      return say("That file is from a different K86 version, so its keys won't fit this one.", bad: true)
    }
    let ask = NSAlert()
    ask.messageText = "Replace this keyboard's settings?"
    ask.informativeText = "Importing replaces the keys in all three profiles, your macros, painted colours and lighting. Export your current settings first if you may want them back."
    ask.addButton(withTitle: "Replace settings")
    ask.addButton(withTitle: "Cancel")
    guard ask.runModal() == .alertFirstButtonReturn, matrixKnown else { return }
    // An undo from before the import must not land in the imported list.
    (undoAction, message) = (nil, nil)
    let slots = max(saved.macros.count, b.macros.count)
    saved.macros = b.macros
    saved.paint = b.paint
    light = b.light
    light.speed = min(max(light.speed, 0), 4)
    light.brightness = min(max(light.brightness, 0), 4)
    light.direction = max(0, min(light.direction, light.effect.directions.count - 1))
    side = b.side
    side.speed = min(max(side.speed, 0), 3)
    side.brightness = min(max(side.brightness, 0), 4)
    if light.effect == .perKey { applyPaint() } else { applyLight() }
    applySide()
    syncMacros(0..<min(slots, Board.macroSlots))
    restore(b.base, b.fn)
  }

  func restoreOriginalKeys() {
    guard let o = originals() else { return say("No saved original keys for this keyboard.", bad: true) }
    restore(o[0], o[1])
  }

  /// Writes only the keys that differ.
  private func restore(_ b: [[KeyValue]], _ f: [[KeyValue]]) {
    guard matrixKnown else { return }
    var jobs: [(Int, Int, Bool, KeyValue)] = []
    let editable = layout.editableSlots
    for p in 0..<Board.profileCount {
      for s in editable {
        if b[p][s] != base[p][s] { jobs.append((p, s, false, b[p][s])) }
        if f[p][s] != fn[p][s], p == 0 || info?.sharesFn != true { jobs.append((p, s, true, f[p][s])) }
      }
    }
    guard !jobs.isEmpty else { return say("Keys already match") }
    restoring = 0
    let all = jobs
    enqueue("restore") { [self] k in
      defer { Task { @MainActor in self.restoring = nil } }
      let home = try k.activeProfile()
      defer { if (try? k.activeProfile()) != home { try? k.setProfile(home) } }
      for (i, j) in all.enumerated() {
        let result = Result { try k.setKey(profile: j.0, slot: j.1, fn: j.2, j.3) }
        let ok = (try? result.get()) == true
        let now = ok ? j.3 : Self.read(k, j.1, j.0, j.2)
        Task { @MainActor in
          if let now, !self.waiting(self.keyJob(j.1, j.0, j.2)) { self.store(now, j.1, j.0, j.2) }
          self.restoring = Double(i + 1) / Double(all.count)
        }
        if !(try result.get()) { throw ReefError.noReply }
      }
      Task { @MainActor in self.say("\(all.count) keys restored") }
    }
  }

  func factoryReset() {
    status = .searching
    busy = "Resetting your keyboard…"
    let wasDemo = demo
    enqueue("reset") { [self] k in
      // Reconnect either way, so a failed reset can't strand the window.
      defer { Task { @MainActor in wasDemo ? self.startDemo() : self.connect() } }
      try k.factoryReset()
    }
  }

  // MARK: Disk

  nonisolated static func file(_ name: String) -> URL {
    let dir = URL.applicationSupportDirectory.appending(path: "Reef", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: name)
  }

  private static func library() -> Saved? {
    (try? Data(contentsOf: file("library.json"))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
  }

  private func persist() {
    // Macros are matched to keys by position, so demo edits must never reach
    // the library that describes the real keyboard.
    guard persists, !demo else { return }
    try? JSONEncoder().encode(saved).write(to: Self.file("library.json"), options: .atomic)
  }
}
