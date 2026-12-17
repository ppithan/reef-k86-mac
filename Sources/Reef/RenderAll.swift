#if DEBUG
import ReefCore
import SwiftUI

/// Development aid: `Reef -demo YES -render <folder>` saves a picture of every tab.
@MainActor
func renderAll(_ model: AppModel, to folder: String) async {
  try? await Task.sleep(for: .seconds(2))
  guard let w = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { exit(1) }
  model.persists = false
  var m = Macro(name: "Email sign-off")
  m.events = [(0xE1, true, 40), (5, true, 60), (5, false, 30), (0xE1, false, 80), (8, true, 55), (8, false, 70)]
    .map { .init(code: $0.0, pressed: $0.1, delay: $0.2) }
  model.saved.macros = [m, Macro(name: "Mute and leave")]
  for k in model.layout.keys { model.saved.paint[k.slot] = k.x < 6 ? RGB(255, 40, 150) : k.x < 12 ? RGB(150, 40, 255) : RGB(0, 190, 255) }
  model.assign(.combo([0xE3], 44)!, to: 14 * 6 + 1, fn: false)
  model.assign(.media(0xCD), to: 16 * 6 + 1, fn: false)

  func shot(_ name: String) async {
    try? await Task.sleep(for: .seconds(0.8))
    guard let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
  }
  for look in [NSAppearance.Name.darkAqua, .aqua] {
    NSApp.appearance = NSAppearance(named: look)
    let suffix = look == .aqua ? "light" : "dark"
    for t in Tab.allCases {
      model.tab = t
      model.selectedSlot = 14 * 6 + 1
      await shot("\(t.rawValue.lowercased())-\(suffix)")
    }
  }
  model.tab = .lighting
  model.light.effect = .perKey
  w.setContentSize(NSSize(width: 940, height: 680))
  await shot("paint-small")
  model.status = .permission
  await shot("permission")
  exit(0)
}
#endif
