import ReefCore
import SwiftUI

struct LightingView: View {
  @Environment(AppModel.self) private var model
  @State private var brush = RGB(255, 40, 150)
  @State private var erasing = false
  @State private var none: Int?

  private var painting: Bool { model.light.effect == .perKey }

  var body: some View {
    @Bindable var model = model
    ScrollView {
      VStack(spacing: 20) {
        KeyboardView(mode: painting ? .paint : .light, selection: $none) { slot in
          let c = erasing ? RGB.black : brush
          if model.saved.paint[slot] != c { model.saved.paint[slot] = c }
        }
        .frame(maxWidth: 900)
        .padding(.top, 8)

        HStack(alignment: .top, spacing: 16) {
          Card(title: "Effect") { effects }
          VStack(spacing: 16) {
            if painting { paintCard } else { tuneCard }
            sideCard
          }
          .frame(width: 360)
        }
        .frame(maxWidth: 1100)
      }
      .padding(24)
      .frame(maxWidth: .infinity)
    }
  }

  private var effects: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
      ForEach(Effect.allCases) { e in
        let on = model.light.effect == e
        Button {
          model.light.effect = e
          model.light.direction = 0
          model.applyLight()
        } label: {
          Text(e.name).fontWeight(on ? .semibold : .regular)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(on ? Color.accentColor : .primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
            .foregroundStyle(on ? .white : .primary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }

  private var tuneCard: some View {
    @Bindable var model = model
    return Card(title: model.light.effect.name) {
      if model.light.effect.isLive { liveNote }
      if model.light.effect.hasColor {
        SwitchRow("Rainbow colours", isOn: $model.light.rainbow)
          .onChange(of: model.light.rainbow) { model.applyLight() }
        Swatches(color: $model.light.color) { model.light.rainbow = false; model.applyLight() }
          .opacity(model.light.rainbow ? 0.4 : 1)
      }
      LevelSlider(title: "Brightness", value: $model.light.brightness, range: 0...4, text: { $0 == 0 ? "Off" : "\($0 * 25)%" }) { model.applyLight() }
      if model.light.effect.hasSpeed {
        LevelSlider(title: "Speed", value: $model.light.speed, range: 0...4, text: { "\($0 + 1) of 5" }) { model.applyLight() }
      }
      if !model.light.effect.directions.isEmpty {
        let name = model.light.effect == .music ? "Style" : "Direction"
        Row(name) {
          Picker(name, selection: $model.light.direction) {
            ForEach(Array(model.light.effect.directions.enumerated()), id: \.offset) { Text($1).tag($0) }
          }
        }
        .onChange(of: model.light.direction) { model.applyLight() }
      }
    }
  }

  @ViewBuilder private var liveNote: some View {
    let music = model.light.effect == .music
    let state = !music && !ScreenAverage.allowed ? .needsScreen : model.live.state
    switch state {
    case .off, .running:
      Text(music ? "The keys follow whatever this Mac is playing." : "The keys take on the colour of your main display.")
        .foregroundStyle(.secondary)
      Text("Reef needs to stay open. Nothing is recorded.").font(.callout).foregroundStyle(.secondary)
    case .quiet:
      Text("No sound is reaching Reef. Play something. If the keys still don't react, allow Reef under System Audio Recording.")
      Button("Open privacy settings", action: openPrivacy)
    case .needsScreen, .failed:
      if case .failed(let why) = state { Text(why) } else {
        Text("macOS needs your permission for this. Reef shrinks the screen to one average colour and keeps nothing.")
      }
      HStack {
        Button("Allow access") { if music || !CGRequestScreenCaptureAccess() { openPrivacy() } }.buttonStyle(.borderedProminent)
        Button("Relaunch Reef") { model.relaunch() }
      }
      Text("Turn Reef on in the list, relaunch it, then choose this effect again.").font(.callout).foregroundStyle(.secondary)
    }
  }

  private func openPrivacy() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
  }

  private var paintCard: some View {
    @Bindable var model = model
    return Card(title: "Paint keys") {
      Text("Click or drag across the keyboard above.").foregroundStyle(.secondary)
      Swatches(color: $brush) { erasing = false }
      SwitchRow("Eraser", isOn: $erasing)
      LevelSlider(title: "Brightness", value: $model.light.brightness, range: 0...4, text: { $0 == 0 ? "Off" : "\($0 * 25)%" }) {}
      HStack {
        Button("Fill all") { 
          let old = model.saved.paint
          model.saved.paint = .init(repeating: erasing ? .black : brush, count: 128)
          model.undoable("All keys filled") { model.saved.paint = old }
        }
        Spacer()
        Button("Save to keyboard") { model.applyPaint() }.buttonStyle(.borderedProminent)
      }
      if !model.paintSaved {
        Label("Not saved to the keyboard yet", systemImage: "circle.dotted").font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private var sideCard: some View {
    @Bindable var model = model
    return Card(title: "Side lights") {
      Row("Effect") {
        Picker("Side light effect", selection: $model.side.effect) {
          ForEach(SideEffect.allCases) { Text($0.name).tag($0) }
        }
      }
      .onChange(of: model.side.effect) { model.applySide() }
      if model.side.effect != .off {
        if model.side.effect != .spectrum {
          SwitchRow("Rainbow colours", isOn: $model.side.rainbow)
            .onChange(of: model.side.rainbow) { model.applySide() }
          Swatches(color: $model.side.color) { model.side.rainbow = false; model.applySide() }
            .opacity(model.side.rainbow ? 0.4 : 1)
        }
        LevelSlider(title: "Brightness", value: $model.side.brightness, range: 0...4, text: { $0 == 0 ? "Off" : "\($0 * 25)%" }) { model.applySide() }
        if model.side.effect != .solid {
          LevelSlider(title: "Speed", value: $model.side.speed, range: 0...3, text: { "\($0 + 1) of 4" }) { model.applySide() }
        }
      }
    }
  }
}
