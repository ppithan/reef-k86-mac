import ReefCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var confirmReset = false
  @State private var confirmKeys = false
  @State private var atLogin = SMAppService.mainApp.status == .enabled

  var body: some View {
    @Bindable var model = model
    ScrollView {
      HStack(alignment: .top, spacing: 16) {
        VStack(spacing: 16) {
          Card(title: "Typing") {
            LevelSlider(title: "Debounce", value: $model.debounce, range: 1...10, text: { "\($0) ms" }) { model.applyDebounce() }
            Text("Lower responds faster. Raise it if keys type twice.").font(.callout).foregroundStyle(.secondary)
            if model.options != nil {
              Divider()
              option("Swap WASD and arrow keys", \.wasdSwap)
              option("Lock the Windows / Command key", \.winLock)
            }
          }
          Card(title: "Sleep") {
            sleepPicker("Bluetooth: sleep after", \.bluetooth, Self.naps)
            sleepPicker("Bluetooth: deep sleep after", \.deepBluetooth, Self.deep)
            sleepPicker("2.4 GHz: sleep after", \.wireless, Self.naps)
            sleepPicker("2.4 GHz: deep sleep after", \.deepWireless, Self.deep)
          }
          if model.options != nil {
            Card(title: "Power") {
              option("Power saving", \.powerSave)
              option("Turn off key lights", \.lightsOff)
              option("Turn off side lights", \.sideOff)
            }
          }
        }
        VStack(spacing: 16) {
          Card(title: "This keyboard") {
            row("Model", "\(model.info?.board.name ?? "") (\(model.info?.board.id ?? 0))")
            row("Firmware", model.info?.firmware ?? "")
            row("Connection", model.demo ? "Demo" : model.info?.link.rawValue ?? "")
            if let o = model.options { row("Back switch", o.macMode ? "Mac" : "Windows") }
          }
          Card(title: "Reef") {
            SwitchRow("Open at login", isOn: $atLogin)
              .onChange(of: atLogin) { _, on in
                do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch {
                  atLogin = SMAppService.mainApp.status == .enabled
                  model.say("macOS didn't allow that. Move Reef to Applications first.", bad: true)
                }
              }
            SwitchRow("Set the keyboard's clock on connect", isOn: $model.saved.syncClock)
          }
          Card(title: "Backup and reset") {
            if let r = model.restoring {
              ProgressView(value: r) { Text("Writing keys… \(Int(r * 100))%").monospacedDigit() }
            }
            HStack {
              Button("Export settings…") { model.export() }
              Button("Import settings…") { model.importBundle() }
            }
            .disabled(!model.matrixKnown || model.restoring != nil)
            Button("Restore original keys…") { confirmKeys = true }.disabled(model.demo || !model.matrixKnown || model.restoring != nil)
            Button("Factory reset…", role: .destructive) { confirmReset = true }
          }
        }
      }
      .frame(maxWidth: 1100)
      .padding(24)
      .frame(maxWidth: .infinity)
    }
    .confirmationDialog("Restore original keys?", isPresented: $confirmKeys) {
      Button("Restore keys") { model.restoreOriginalKeys() }
    } message: { Text("All three profiles go back to the keys saved the first time Reef connected.") }
    .confirmationDialog("Reset the keyboard to factory settings?", isPresented: $confirmReset) {
      Button("Factory reset", role: .destructive) { model.factoryReset() }
    } message: { Text("This erases key changes, macros and lighting stored on the keyboard. It can't be undone.") }
  }

  private static let naps = [(60, "1 min"), (120, "2 min"), (300, "5 min"), (600, "10 min"), (1800, "30 min")]
  private static let deep = [(600, "10 min"), (1200, "20 min"), (1680, "28 min"), (3600, "1 hour"), (7200, "2 hours")]

  private func sleepPicker(_ title: String, _ path: WritableKeyPath<SleepTimes, Int>, _ choices: [(Int, String)]) -> some View {
    let now = model.sleep[keyPath: path]
    let all = choices.contains { $0.0 == now } ? choices : [(now, now % 60 == 0 ? "\(now / 60) min" : "\(now) s")] + choices
    return Row(title) {
      Picker(title, selection: Binding(get: { now }, set: { model.sleep[keyPath: path] = $0; model.applySleep() })) {
        ForEach(all, id: \.0) { Text($0.1).tag($0.0) }
      }
    }
  }

  private func option(_ title: String, _ path: WritableKeyPath<Options, Bool>) -> some View {
    SwitchRow(title, isOn: Binding(
      get: { model.options?[keyPath: path] ?? false },
      set: { model.setOption(path, $0) }))
  }

  private func row(_ k: String, _ v: String) -> some View {
    HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).textSelection(.enabled) }
  }
}
