import Foundation
import IOKit.hid

public enum Link: String, Sendable {
  case usb = "USB", receiver = "2.4 GHz", bluetooth = "Bluetooth"
}

public enum ReefError: LocalizedError, Equatable {
  case notFound, permission, noReply, asleep, unknownBoard(UInt32), io(Int32), blocked, screenBusy, needsCable, unsupported

  public var errorDescription: String? {
    switch self {
    case .notFound: "No K86 found."
    case .permission: "macOS needs your permission to talk to a Bluetooth keyboard."
    case .noReply: "The keyboard didn't answer. Try the USB cable."
    case .asleep: "The keyboard is asleep or out of range. Press a key to wake it."
    case .unknownBoard(let id): "This keyboard (model \(id)) isn't a K86, so nothing will be written to it."
    case .io(let c): String(format: "The keyboard connection failed (0x%08x). Replug it and try again.", UInt32(bitPattern: c))
    case .blocked: "That command is blocked because it can damage the keyboard."
    case .screenBusy: "The screen didn't accept the image. Replug the keyboard and try again."
    case .needsCable: "Connect the USB cable to do this."
    case .unsupported: "Your K86 version doesn't support this."
    }
  }
}

/// Moves 64-byte packets. Implementations block; callers stay on one queue.
public protocol Transport: AnyObject {
  var link: Link { get }
  func send(_ packet: [UInt8]) throws
  /// The reply to the last packet sent.
  func receive() throws -> [UInt8]
  func close()
}

public enum Finder {
  static let vendor = 0x3151

  static func property(_ d: IOHIDDevice, _ key: String) -> Int {
    IOHIDDeviceGetProperty(d, key as CFString) as? Int ?? 0
  }

  static func collections(_ d: IOHIDDevice) -> [(page: Int, usage: Int)] {
    let pairs = IOHIDDeviceGetProperty(d, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
    return pairs.map { ($0[kIOHIDDeviceUsagePageKey] ?? 0, $0[kIOHIDDeviceUsageKey] ?? 0) }
  }

  /// Candidate control channels, best first: cable, receiver, Bluetooth.
  static func candidates() -> [(device: IOHIDDevice, link: Link)] {
    let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: vendor] as CFDictionary)
    let all = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> ?? []
    var out: [(IOHIDDevice, Link)] = []
    for d in all {
      let c = collections(d)
      if c.contains(where: { $0.page == 0xFFFF && $0.usage == 2 }) {
        out.append((d, property(d, kIOHIDProductIDKey) == 0x4011 ? .receiver : .usb))
      } else if c.contains(where: { $0.page == 0xFF55 && $0.usage == 0x0202 }) {
        out.append((d, .bluetooth))
      }
    }
    let rank: [Link: Int] = [.usb: 0, .receiver: 1, .bluetooth: 2]
    return out.sorted { rank[$0.1]! < rank[$1.1]! }
  }

  /// Cheap change detector for the connection watcher.
  public static func fingerprint() -> Set<UInt64> {
    Set(candidates().map { c in
      var id: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(c.device), &id)
      return id
    })
  }

  static func open(_ c: (device: IOHIDDevice, link: Link)) throws -> Transport {
    switch c.link {
    case .usb: try FeatureTransport(c.device, link: .usb)
    case .receiver: try ReceiverTransport(c.device)
    case .bluetooth: try BluetoothTransport(c.device)
    }
  }
}

private func openDevice(_ d: IOHIDDevice) throws {
  let r = IOHIDDeviceOpen(d, 0)
  if r == kIOReturnNotPermitted { throw ReefError.permission }
  guard r == kIOReturnSuccess else { throw ReefError.io(r) }
}

/// Cable: unnumbered feature reports both ways.
class FeatureTransport: Transport {
  let device: IOHIDDevice
  let link: Link
  private var lastSend = DispatchTime(uptimeNanoseconds: 0)

  init(_ d: IOHIDDevice, link: Link) throws {
    try openDevice(d)
    device = d
    self.link = link
  }

  func rawSend(_ p: [UInt8], gap: Double = 0.012) throws {
    // Bursts faster than this stall the board's control endpoint.
    let due = lastSend.uptimeNanoseconds + UInt64(gap * 1e9), now = DispatchTime.now().uptimeNanoseconds
    if due > now { usleep(UInt32((due - now) / 1000)) }
    let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, p, p.count)
    lastSend = .now()
    guard r == kIOReturnSuccess else { throw ReefError.io(r) }
  }

  func rawReceive() throws -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: Packet.size)
    var n = CFIndex(buf.count)
    let r = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0, &buf, &n)
    guard r == kIOReturnSuccess else { throw ReefError.io(r) }
    return buf
  }

  func send(_ packet: [UInt8]) throws {
    // Pixel pages are streamed from RAM banks, so they can go much faster.
    try rawSend(packet, gap: packet[0] == Op.screenData ? 0.002 : 0.012)
  }
  func receive() throws -> [UInt8] { usleep(15_000); return try rawReceive() }
  func close() { IOHIDDeviceClose(device, 0) }
}

/// 2.4 GHz receiver: answers its own opcodes and relays the rest.
final class ReceiverTransport: FeatureTransport {
  private var selected = false
  private(set) var battery: Int?

  init(_ d: IOHIDDevice) throws { try super.init(d, link: .receiver) }

  private func wait(_ seconds: Double, until ready: ([UInt8]) -> Bool) throws -> Bool {
    let end = Date().addingTimeInterval(seconds)
    repeat {
      try rawSend(Packet.make([0xF7]))
      usleep(10_000)
      let s = try rawReceive()
      if s[3] != 0 { throw ReefError.asleep }
      if (1...100).contains(s[1]) { battery = Int(s[1]) }
      if ready(s) { return true }
      usleep(5_000)
    } while Date() < end
    return false
  }

  override func send(_ packet: [UInt8]) throws {
    guard try wait(0.5, until: { $0[5] == 1 }) else { selected = false; throw ReefError.noReply }
    if !selected {
      try rawSend(Packet.make([0xF6, 10]))
      usleep(10_000)
      selected = true
    }
    try rawSend(packet)
  }

  override func receive() throws -> [UInt8] {
    guard try wait(1, until: { $0[0] == 1 }) else { throw ReefError.noReply }
    try rawSend(Packet.make([0xFC]))
    usleep(10_000)
    return try rawReceive()
  }
}

/// Bluetooth: report 6, with 0x55 ahead of each command and reply.
///
/// macOS exposes the whole keyboard as one device here, so keystroke reports
/// reach this callback too. They are dropped by report id without being read.
final class BluetoothTransport: Transport {
  let link = Link.bluetooth
  private let device: IOHIDDevice
  private let inbox = Inbox()
  private let buffer: UnsafeMutablePointer<UInt8>

  final class Inbox {
    private let lock = NSCondition()
    private var reply: [UInt8]?
    func clear() { lock.lock(); reply = nil; lock.unlock() }
    func put(_ r: [UInt8]) { lock.lock(); reply = r; lock.signal(); lock.unlock() }
    func take(_ timeout: Double) -> [UInt8]? {
      lock.lock(); defer { lock.unlock() }
      let end = Date().addingTimeInterval(timeout)
      while reply == nil { if !lock.wait(until: end) { break } }
      defer { reply = nil }
      return reply
    }
  }

  init(_ d: IOHIDDevice) throws {
    try openDevice(d)
    device = d
    buffer = .allocate(capacity: 128)
    let box = Unmanaged.passRetained(inbox)
    IOHIDDeviceRegisterInputReportCallback(d, buffer, 128, { ctx, _, _, _, id, bytes, n in
      guard id == 6, let ctx else { return }
      if let p = BluetoothTransport.unframe(Array(UnsafeBufferPointer(start: bytes, count: n))) {
        Unmanaged<Inbox>.fromOpaque(ctx).takeUnretainedValue().put(p)
      }
    }, box.toOpaque())
    IOHIDDeviceSetDispatchQueue(d, DispatchQueue(label: "reef.bluetooth"))
    let buf = buffer
    IOHIDDeviceSetCancelHandler(d) {
      IOHIDDeviceClose(d, 0)
      box.release()
      buf.deallocate()
    }
    IOHIDDeviceActivate(d)
  }

  static func frame(_ packet: [UInt8]) -> [UInt8] { [6, 0x55] + packet }

  static func unframe(_ r: [UInt8]) -> [UInt8]? {
    guard r.count > 3, r[0] == 6, r[1] == 0x55 else { return nil }
    let p = Array(r[2...].prefix(Packet.size))
    return p + [UInt8](repeating: 0, count: Packet.size - p.count)
  }

  func send(_ packet: [UInt8]) throws {
    inbox.clear()
    let f = Self.frame(packet)
    let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 6, f, f.count)
    guard r == kIOReturnSuccess else { throw ReefError.io(r) }
    if packet[0] != Op.streamMusic, packet[0] != Op.streamColour { usleep(40_000) }
  }

  func receive() throws -> [UInt8] {
    guard let r = inbox.take(0.6) else { throw ReefError.noReply }
    return r
  }

  func close() { IOHIDDeviceCancel(device) }
}

/// Bluetooth access is what macOS calls Input Monitoring.
public enum Permission {
  public static var granted: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
  @discardableResult public static func request() -> Bool { IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
}
