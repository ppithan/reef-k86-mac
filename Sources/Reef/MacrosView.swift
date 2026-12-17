import ReefCore
import SwiftUI

struct MacrosView: View {
  @Environment(AppModel.self) private var model
  @State private var selected: Int?
  @State private var recorder = Recorder()
  @State private var deleteBlocked = false

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      list.frame(width: 260)
      if let i = selected, i < model.saved.macros.count { editor(i) } else {
        ContentUnavailableView {
          Label("No macro selected", systemImage: "record.circle")
        } description: {
          Text("A macro replays a series of key presses from one key.")
        } actions: {
          Button("New macro", action: add).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(24)
    .onAppear { if selected == nil, !model.saved.macros.isEmpty { selected = 0 } }
    .onDisappear { recorder.stop() }
    .alert("Can\u{2019}t delete this macro yet", isPresented: $deleteBlocked) {} message: {
      Text("A key uses this macro or one below it in the list. Change that key on the Keys tab first.")
    }
  }

  private var list: some View {
    Card(title: "Macros") {
      ScrollView {
        VStack(spacing: 4) {
          ForEach(Array(model.saved.macros.enumerated()), id: \.element.id) { i, m in
            Button { recorder.stop(); selected = i } label: {
              HStack {
                Text(m.name).lineLimit(1)
                Spacer()
                Text("\(m.events.count)").foregroundStyle(selected == i ? .white.opacity(0.8) : .secondary).monospacedDigit()
              }
              .padding(.horizontal, 10).frame(minHeight: 32)
              .background(selected == i ? Color.accentColor : .clear, in: .rect(cornerRadius: 8, style: .continuous))
              .foregroundStyle(selected == i ? .white : .primary).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(selected == i ? .isSelected : [])
          }
        }
      }
      HStack {
        Button("New macro", systemImage: "plus", action: add).disabled(model.saved.macros.count >= Board.macroSlots)
        Spacer()
        Button("Delete macro", systemImage: "trash", action: remove).labelStyle(.iconOnly).disabled(selected == nil || !model.matrixKnown)
      }
    }
  }

  private func add() {
    recorder.stop()
    guard model.saved.macros.count < Board.macroSlots else { return }
    model.saved.macros.append(Macro(name: "Macro \(model.saved.macros.count + 1)"))
    selected = model.saved.macros.count - 1
  }

  /// Keys refer to macros by position, so one can only go while it and every
  /// macro after it are unassigned.
  private func remove() {
    guard let i = selected else { return }
    recorder.stop()
    guard !(i..<model.saved.macros.count).contains(where: model.macroUsed) else { deleteBlocked = true; return }
    let gone = model.saved.macros.remove(at: i)
    for j in i..<model.saved.macros.count { model.storeMacro(j) }
    selected = model.saved.macros.isEmpty ? nil : min(i, model.saved.macros.count - 1)
    model.undoable("“\(gone.name)” deleted") {
      guard model.saved.macros.count < Board.macroSlots else { return }
      // Back in its place, or at the end if keys now use the macros after it.
      let n = model.saved.macros.count
      let at = i > n || (i..<n).contains(where: model.macroUsed) ? n : i
      model.saved.macros.insert(gone, at: at)
      for j in at...n { model.storeMacro(j) }
      selected = at
    }
  }

  /// Changes a macro's steps in a way the user can take back.
  private func replace(_ id: UUID, _ note: String, with old: [MacroEvent]) {
    guard !old.isEmpty else { return }
    model.undoable(note) {
      if let k = model.saved.macros.firstIndex(where: { $0.id == id }) { model.saved.macros[k].events = old }
    }
  }

  private func editor(_ i: Int) -> some View {
    @Bindable var model = model
    let m = $model.saved.macros[i]
    return Card {
      HStack {
        TextField("Name", text: m.name).textFieldStyle(.plain).font(.title2.weight(.semibold))
        Button(recorder.on ? "Stop" : "Record", systemImage: recorder.on ? "stop.fill" : "record.circle") {
          if recorder.on { recorder.stop() } else {
            let id = m.wrappedValue.id, old = m.wrappedValue.events
            recorder.start { e in
              guard let k = model.saved.macros.firstIndex(where: { $0.id == id }) else { return }
              model.saved.macros[k].events = e
            } ended: { replace(id, "Recording replaced the old steps", with: old) }
          }
        }
        .buttonStyle(.borderedProminent).tint(recorder.on ? .red : .accentColor)
        Button("Save to keyboard") { model.saveMacro(i) }
          .disabled(recorder.on || m.wrappedValue.events.isEmpty || !m.wrappedValue.fits)
      }
      if model.unsavedMacros.contains(m.wrappedValue.id), !recorder.on {
        Label("Not saved to the keyboard yet", systemImage: "circle.dotted").font(.callout).foregroundStyle(.secondary)
      }
      // One row when it fits, two at the smallest window size.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { playback(m); Spacer(); stepTools(m) }
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 16) { playback(m) }
          HStack(spacing: 10) { stepTools(m) }
        }
      }
      if recorder.on {
        Label("Type now. Every press, release and pause is captured.", systemImage: "waveform").foregroundStyle(.red)
      }
      ProgressView(value: min(Double(m.wrappedValue.byteCount), Double(Macro.byteLimit)), total: Double(Macro.byteLimit)) {
        if m.wrappedValue.fits { Text("Keyboard memory used").font(.callout).foregroundStyle(.secondary) } else {
          Label { Text("Too long for the keyboard. Remove some steps.") } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
          .font(.callout)
        }
      }
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(m.events) { $e in
            HStack(spacing: 12) {
              Image(systemName: e.pressed ? "arrow.down" : "arrow.up").foregroundStyle(e.pressed ? Color.accentColor : .secondary).frame(width: 18)
              Text(e.label).fontWeight(.medium)
              Text(e.pressed ? "down" : "up").foregroundStyle(.secondary)
              Spacer()
              TextField("Delay", value: $e.delay, format: .number).frame(width: 64).multilineTextAlignment(.trailing)
                .onChange(of: e.delay) { e.delay = min(max(e.delay, 0), 60_000) }
              Text("ms").foregroundStyle(.secondary)
              Button("Remove step", systemImage: "xmark") { m.wrappedValue.events.removeAll { $0.id == e.id } }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 7))
          }
        }
      }
      .frame(maxHeight: .infinity)
      .overlay {
        if m.wrappedValue.events.isEmpty, !recorder.on {
          Text("Choose Record and type, or add a mouse click.").foregroundStyle(.secondary)
        }
      }
    }
    .id(m.wrappedValue.id)
    .onChange(of: m.wrappedValue) { a, b in
      if a.id == b.id, a.events != b.events || a.mode != b.mode || a.repeats != b.repeats { model.unsavedMacros.insert(b.id) }
    }
  }

  @ViewBuilder private func playback(_ m: Binding<Macro>) -> some View {
    Picker("Playback", selection: m.mode) { ForEach(MacroMode.allCases) { Text($0.name).tag($0) } }.fixedSize()
    if m.wrappedValue.mode == .count {
      Stepper("\(m.wrappedValue.repeats)×", value: m.repeats, in: 1...999).monospacedDigit().fixedSize()
    }
  }

  @ViewBuilder private func stepTools(_ m: Binding<Macro>) -> some View {
    Menu("Set all delays") {
      ForEach([5, 10, 20, 50, 100], id: \.self) { d in
        Button("\(d) ms") { for k in m.wrappedValue.events.indices { m.wrappedValue.events[k].delay = d } }
      }
    }
    .fixedSize().disabled(m.wrappedValue.events.isEmpty || recorder.on)
    Menu("Add click") {
      ForEach(Array(["Left", "Right", "Middle"].enumerated()), id: \.offset) { n, name in
        Button(name) {
          let c = 0xF0 + UInt8(n)
          m.wrappedValue.events += [.init(code: c, pressed: true, delay: 30), .init(code: c, pressed: false, delay: 30)]
        }
      }
    }
    .fixedSize().disabled(recorder.on)
    Button("Clear") {
      let old = m.wrappedValue.events
      m.wrappedValue.events = []
      replace(m.wrappedValue.id, "Steps cleared", with: old)
    }
    .fixedSize().disabled(m.wrappedValue.events.isEmpty || recorder.on)
  }
}

/// Captures typing while the Reef window is focused, and only while recording.
@MainActor @Observable
final class Recorder {
  private(set) var on = false
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var events: [MacroEvent] = []
  @ObservationIgnored private var last: TimeInterval = 0
  @ObservationIgnored private var held: Set<UInt8> = []
  @ObservationIgnored private var update: ([MacroEvent]) -> Void = { _ in }
  @ObservationIgnored private var ended: () -> Void = {}

  func start(_ update: @escaping ([MacroEvent]) -> Void, ended: @escaping () -> Void) {
    stop()
    (on, events, last, held) = (true, [], 0, [])
    self.update = update
    self.ended = ended
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
      guard let self, let u = Usage.fromMac[e.keyCode] else { return e }
      if e.type == .keyDown, e.isARepeat { return nil }
      let down = e.type == .flagsChanged ? !self.held.contains(u) : e.type == .keyDown
      // A release with no press belongs to whatever happened before recording.
      guard down || self.held.contains(u) else { return nil }
      if down { self.held.insert(u) } else { self.held.remove(u) }
      if !self.events.isEmpty { self.events[self.events.count - 1].delay = Int(((e.timestamp - self.last) * 1000).rounded()) }
      self.events.append(.init(code: u, pressed: down, delay: 10))
      self.last = e.timestamp
      self.update(self.events)
      return nil
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if on, !held.isEmpty {
      // Never leave a key down at the end: the board would hold it forever.
      events += held.map { .init(code: $0, pressed: false, delay: 10) }
      update(events)
    }
    held = []
    if on {
      on = false
      if !events.isEmpty { ended() }
    }
  }
}
