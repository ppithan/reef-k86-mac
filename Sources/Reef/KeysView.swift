import ReefCore
import SwiftUI

struct KeysView: View {
  @Environment(AppModel.self) private var model
  @State private var fn = false
  @State private var section: Section = .key

  enum Section: String, CaseIterable, Identifiable {
    case key = "Key", shortcut = "Shortcut", media = "Media", mouse = "Mouse", macro = "Macro", keyboard = "Keyboard"
    var id: String { rawValue }
  }

  var body: some View {
    @Bindable var model = model
    ScrollView {
      VStack(spacing: 20) {
        HStack {
          Picker("Layer", selection: $fn) {
            Text("Normal").tag(false)
            Text("While holding Fn").tag(true)
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
          Spacer()
          Text(fn && model.info?.sharesFn == true ? "The Fn layer is the same in every profile" : "Highlighted keys have been changed").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 900)

        KeyboardView(mode: .keys(fn: fn), selection: $model.selectedSlot).frame(maxWidth: 900)

        if !model.matrixKnown {
          Card {
            if model.base.isEmpty {
              HStack { ProgressView().controlSize(.small); Text("Reading keys from the keyboard…") }
            } else {
              Text("This keyboard reports a key arrangement Reef doesn't recognise, so remapping is off to keep it safe.")
            }
          }
        } else if let slot = model.selectedSlot {
          editor(slot)
        } else {
          Card { Text("Select a key or the knob to change what it does.").foregroundStyle(.secondary) }.frame(maxWidth: 900)
        }
      }
      .padding(24)
    }
  }

  private func editor(_ slot: Int) -> some View {
    let current = model.value(slot, fn: fn)
    let knob = model.layout.knobAction(at: slot)
    return Card {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(knob.map { "Knob: \($0.name.lowercased())" } ?? "\(model.layout.bySlot[slot]?.legend ?? "") key").font(.headline)
          Text(fn && current == .none ? "Same as without Fn" : model.label(current)).foregroundStyle(.secondary)
        }
        if knob != nil {
          Picker("Knob action", selection: Binding(get: { slot }, set: { model.selectedSlot = $0 })) {
            ForEach(KeyLayout.KnobAction.allCases, id: \.self) { Text($0.name).tag(model.layout.slot($0)) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        Spacer()
        if !fn { Button("Disable") { model.assign(.none, to: slot, fn: false) }.disabled(current == .none) }
        Button("Reset") { model.resetKey(slot, fn: fn) }.disabled(!model.isRemapped(slot, fn: fn))
      }
      Divider()
      Picker("Assign", selection: $section) {
        ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden()
      choices(slot, current)
    }
    .frame(maxWidth: 900)
  }

  @ViewBuilder private func choices(_ slot: Int, _ current: KeyValue) -> some View {
    let set: (KeyValue) -> Void = { model.assign($0, to: slot, fn: fn) }
    switch section {
    case .key:
      let usages: [UInt8] = Array(4...39) + [45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56, 40, 41, 42, 43, 44, 57]
        + Array(58...69) + Array(104...115) + Array(70...82) + [101] + Array(0xE0...0xE7)
      ChoiceGrid(items: usages.map { .init(name: Usage.name($0), value: .key($0)) }, current: current, minimum: 54, pick: set)
    case .shortcut:
      // A new identity per key, so a recording never lands on the wrong one.
      ShortcutRecorder(pick: set).id("\(slot)-\(fn)")
      ChoiceGrid(title: Catalog.macShortcuts.name, items: Catalog.macShortcuts.items, current: current, pick: set)
    case .media: groups(Catalog.mediaGroups, current, set)
    case .mouse: groups(Catalog.mouseGroups, current, set)
    case .keyboard: groups(Catalog.keyboardGroups, current, set)
    case .macro:
      if model.saved.macros.isEmpty {
        HStack {
          Text("No macros yet.").foregroundStyle(.secondary)
          Button("Record one") { model.tab = .macros }
        }
      } else {
        ChoiceGrid(
          items: model.saved.macros.enumerated().map { .init(name: $1.name, value: .macro($0, mode: $1.mode)) },
          current: current, pick: set)
      }
    }
  }

  private func groups(_ g: [Catalog.Group], _ current: KeyValue, _ pick: @escaping (KeyValue) -> Void) -> some View {
    ForEach(g, id: \.name) { ChoiceGrid(title: $0.name, items: $0.items, current: current, pick: pick) }
  }
}

private struct ChoiceGrid: View {
  var title: String?
  var items: [Catalog.Item]
  var current: KeyValue
  var minimum = 130.0
  var pick: (KeyValue) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let title { Text(title).font(.subheadline).foregroundStyle(.secondary) }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 6)], spacing: 6) {
        ForEach(items, id: \.self) { i in
          let on = i.value == current
          Button { pick(i.value) } label: {
            Text(i.name).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6)
              .frame(maxWidth: .infinity, minHeight: 30)
              .background(on ? Color.accentColor : .primary.opacity(0.06), in: .rect(cornerRadius: 7, style: .continuous))
              .foregroundStyle(on ? .white : .primary).contentShape(.rect)
          }
          .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }
      }
    }
  }
}

/// Press a shortcut to capture it. The board stores at most two modifiers.
private struct ShortcutRecorder: View {
  var pick: (KeyValue) -> Void
  @State private var listening = false
  @State private var note: String?
  @State private var monitor: Any?

  var body: some View {
    HStack {
      Button(listening ? "Press a shortcut…" : "Record a shortcut") { listening ? stop() : start() }
        .buttonStyle(.borderedProminent)
      if let note {
        Label { Text(note) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
      } else if listening { Text("Esc cancels").foregroundStyle(.secondary) }
    }
    .onDisappear(perform: stop)
  }

  private func start() {
    note = nil
    listening = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      let f = e.modifierFlags
      let mods: [UInt8] = [(NSEvent.ModifierFlags.control, 0xE0 as UInt8), (.shift, 0xE1), (.option, 0xE2), (.command, 0xE3)]
        .filter { f.contains($0.0) }.map(\.1)
      if e.keyCode == 53, mods.isEmpty { stop(); return nil }
      if let u = Usage.fromMac[e.keyCode], let v = KeyValue.combo(mods, u) { pick(v) } else {
        note = mods.count > 2 ? "The keyboard can hold two modifiers. Use a macro for more." : "That key can't be assigned."
      }
      stop()
      return nil
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    listening = false
  }
}
