import ReefCore
import SwiftUI

@main
struct ReefApp: App {
  @NSApplicationDelegateAdaptor private var delegate: Delegate
  @State private var model = AppModel.shared

  var body: some Scene {
    Window("Reef", id: "main") {
      RootView()
        .environment(model)
        .frame(minWidth: 940, minHeight: 680)
        .task {
          #if DEBUG
          if let folder = UserDefaults.standard.string(forKey: "render") { await renderAll(model, to: folder) }
          #endif
        }
    }
    .defaultSize(width: 1080, height: 780)
    .commands {
      CommandGroup(replacing: .newItem) {}
      CommandMenu("Keyboard") {
        ForEach(Array(Tab.allCases.enumerated()), id: \.element) { i, t in
          Button(t.rawValue) { model.tab = t }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
        }
        Divider()
        Button("Reconnect") { model.connect() }.keyboardShortcut("r")
        Button("Set Keyboard Clock") { model.syncClock() }.disabled(!model.connected)
      }
    }

    MenuBarExtra("Reef", systemImage: "keyboard") { QuickMenu().environment(model) }
  }

  final class Delegate: NSObject, NSApplicationDelegate {
    // Here rather than in the window, so the menu bar item works without one.
    func applicationDidFinishLaunching(_ n: Notification) {
      // `-demo YES` starts with a simulated keyboard.
      if UserDefaults.standard.bool(forKey: "demo") { AppModel.shared.startDemo() } else { AppModel.shared.start() }
    }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
      AppModel.shared.parkLights { app.reply(toApplicationShouldTerminate: true) }
      return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
  }
}

private struct QuickMenu: View {
  @Environment(AppModel.self) private var model
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    @Bindable var model = model
    Group {
      Picker("Effect", selection: Binding(get: { model.light.effect }, set: pick)) {
        // Per-key needs the painting tools and Screen colour needs access, so
        // each is listed only when it would work.
        ForEach(Effect.allCases.filter { $0 == model.light.effect || ($0 != .perKey && ($0 != .screen || ScreenAverage.allowed)) }) { Text($0.name).tag($0) }
      }
      Picker("Brightness", selection: $model.light.brightness) {
        ForEach(0..<5) { Text($0 == 0 ? "Off" : "\($0 * 25)%").tag($0) }
      }
      .disabled(model.light.effect == .perKey)
      Picker("Profile", selection: Binding(get: { model.profile }, set: model.selectProfile)) {
        ForEach(0..<Board.profileCount, id: \.self) { Text("Profile \($0 + 1)").tag($0) }
      }
    }
    .disabled(!model.connected)
    .onChange(of: model.light.brightness) { model.applyLight() }
    Divider()
    Button("Open Reef") { openWindow(id: "main"); NSApp.activate() }
    Button("Quit Reef") { NSApp.terminate(nil) }
  }

  private func pick(_ e: Effect) {
    guard e != model.light.effect else { return }
    (model.light.effect, model.light.direction) = (e, 0)
    model.applyLight()
  }
}
