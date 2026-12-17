import ReefCore
import SwiftUI

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    VStack(spacing: 0) {
      if model.connected {
        switch model.tab {
        case .lighting: LightingView()
        case .keys: KeysView()
        case .macros: MacrosView()
        case .screen: ScreenView()
        case .settings: SettingsView()
        }
      } else {
        ConnectView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color("page", light: 0xF4F6F9, dark: 0x14171C))
    .toolbar {
      ToolbarItem(placement: .navigation) { StatusBadge() }
      ToolbarItem(placement: .principal) {
        Picker("Section", selection: $model.tab) {
          ForEach(Tab.allCases) { Label($0.rawValue, systemImage: $0.icon).labelStyle(.titleAndIcon).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().disabled(!model.connected)
      }
      ToolbarItem(placement: .primaryAction) {
        Picker("Profile", selection: Binding(get: { model.profile }, set: model.selectProfile)) {
          ForEach(0..<Board.profileCount, id: \.self) { Text("Profile \($0 + 1)").tag($0) }
        }
        .disabled(!model.connected)
        .help("Each profile keeps its own key assignments on the keyboard")
      }
    }
    .navigationTitle("")
    .overlay(alignment: .bottom) { toast }
    .animation(.snappy(duration: 0.2), value: model.message)
  }

  @ViewBuilder private var toast: some View {
    if let m = model.message {
      HStack(spacing: 12) {
        Label { Text(m.text) } icon: {
          Image(systemName: m.bad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(m.bad ? .orange : .primary)
        }
        if m.undo { Button("Undo") { model.undo() } }
      }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: .capsule)
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .padding(.bottom, 18)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}

private struct StatusBadge: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(model.connected ? .green : .secondary).frame(width: 8, height: 8)
      Text(text).font(.callout)
    }
    .padding(.horizontal, 8)
    .fixedSize()
  }
  private var text: String {
    guard model.connected, let i = model.info else { return "Not connected" }
    return model.demo ? "Demo K86" : "\(i.board.name), \(i.link.rawValue)"
  }
}

private struct ConnectView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if let busy = model.busy {
      VStack(spacing: 14) {
        ProgressView()
        Text(busy).font(.title2.weight(.semibold))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else { help }
  }

  private var help: some View {
    VStack(spacing: 14) {
      Image(systemName: icon).font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
      Text(title).font(.title2.weight(.semibold))
      Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
      HStack {
        if model.status == .permission {
          Button("Allow access") {
            if !Permission.request() {
              NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            }
          }
          .buttonStyle(.borderedProminent)
        }
        if model.status == .permission {
          Button("Relaunch Reef") { model.relaunch() }
        } else {
          Button("Try again") { model.connect() }
        }
        Button("Explore without a keyboard") { model.startDemo() }
      }
      .controlSize(.large).padding(.top, 6)
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var icon: String {
    switch model.status {
    case .permission: "lock.shield"
    case .failed: "exclamationmark.triangle"
    default: "cable.connector"
    }
  }
  private var title: String {
    switch model.status {
    case .permission: "Allow Reef to reach your keyboard"
    case .failed: "Couldn't connect"
    default: "Looking for your K86"
    }
  }
  private var detail: String {
    switch model.status {
    case .permission:
      "Over Bluetooth, macOS groups settings and typing together and calls it Input Monitoring. Reef ignores what you type. Turn Reef on in the list, then relaunch it. If it is already on, remove it with the minus button and allow it again. Or plug in the USB cable, which needs no permission."
    case .failed(let why): why
    default: "Plug in the USB cable and set the switch on the back to USB. Bluetooth and the 2.4 GHz receiver are detected too."
    }
  }
}

/// Shared card and layout pieces.
struct Card<Content: View>: View {
  var title: String?
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let title { Text(title).font(.headline) }
      content
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(Color("card", light: 0xFFFFFF, dark: 0x1D2128), in: .rect(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.07)))
  }
}

/// A stepped slider that writes when released, with its value in words.
struct LevelSlider: View {
  var title: String
  @Binding var value: Int
  var range: ClosedRange<Int>
  var text: (Int) -> String = { "\($0)" }
  var commit: () -> Void
  @State private var dragging = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title).accessibilityHidden(true)
        Spacer()
        Text(text(value)).accessibilityHidden(true).foregroundStyle(.secondary).monospacedDigit()
      }
      Slider(
        value: Binding(get: { Double(value) }, set: {
          let new = Int($0.rounded())
          guard new != value else { return }
          value = new
          if !dragging { commit() }  // arrow keys and VoiceOver never drag
        }),
        in: Double(range.lowerBound)...Double(range.upperBound), step: 1
      ) { Text(title) } onEditingChanged: { dragging = $0; if !$0 { commit() } }
      .labelsHidden()
      .accessibilityValue(text(value))
    }
  }
}

/// Label on the left, control on the right edge.
struct Row<Control: View>: View {
  var title: String
  @ViewBuilder var control: Control
  init(_ title: String, @ViewBuilder control: () -> Control) { (self.title, self.control) = (title, control()) }
  var body: some View {
    // The control carries the same title, so VoiceOver skips this copy.
    HStack { Text(title).accessibilityHidden(true); Spacer(minLength: 12); control.labelsHidden().fixedSize() }
  }
}

struct SwitchRow: View {
  var title: String
  @Binding var isOn: Bool
  init(_ title: String, isOn: Binding<Bool>) { (self.title, _isOn) = (title, isOn) }
  var body: some View { Row(title) { Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small) } }
}

struct Swatches: View {
  @Binding var color: RGB
  var commit: () -> Void
  static let all: [(String, RGB)] = [
    ("Red", RGB(255, 30, 30)), ("Orange", RGB(255, 120, 0)), ("Yellow", RGB(255, 210, 0)),
    ("Green", RGB(20, 230, 80)), ("Cyan", RGB(0, 190, 255)), ("Blue", RGB(40, 70, 255)),
    ("Purple", RGB(150, 40, 255)), ("Pink", RGB(255, 40, 150)), ("White", .white),
  ]
  var body: some View {
    HStack(spacing: 3) {
      ForEach(Self.all, id: \.0) { name, c in
        Button { color = c; commit() } label: {
          Circle().fill(c.color).frame(width: 20, height: 20)
            .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
            .padding(3)
            .overlay(Circle().strokeBorder(color == c ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(color == c ? .isSelected : [])
      }
      Spacer(minLength: 4)
      ColorPicker("Custom colour", selection: Binding(get: { color.color }, set: { color = RGB($0); commit() }), supportsOpacity: false)
        .labelsHidden()
    }
  }
}
