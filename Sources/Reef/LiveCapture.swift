import Accelerate
import AppKit
import CoreAudio
import ReefCore
import ScreenCaptureKit

/// Listens to what the Mac is playing and reduces it to 16 levels. Sound is
/// held in memory for about 40 ms, then dropped; nothing is stored or sent.
final class SoundLevels: @unchecked Sendable {
  private static let size = 2048
  private var tap = AudioObjectID(kAudioObjectUnknown)
  private var device = AudioObjectID(kAudioObjectUnknown)
  private var proc: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "reef.sound", qos: .userInteractive)

  /// Starting can wait on a macOS prompt, so it never runs on the main thread.
  private let control = DispatchQueue(label: "reef.sound.control")

  private let lock = NSLock()
  private var ring = [Float](repeating: 0, count: size)
  private var head = 0

  private var meter = SpectrumMeter(size: size, rate: 48_000)

  struct Failure: Error { var code: OSStatus }
  private func check(_ s: OSStatus) throws { if s != noErr { throw Failure(code: s) } }

  func start() async throws {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      control.async { c.resume(with: Result { try self.open() }) }
    }
  }

  func stop() { control.async { self.shut() } }

  private func open() throws {
    let d = CATapDescription(monoGlobalTapButExcludeProcesses: [])
    d.name = "Reef music lighting"
    d.isPrivate = true
    d.muteBehavior = .unmuted
    do {
      try check(AudioHardwareCreateProcessTap(d, &tap))
      var f = AudioStreamBasicDescription()
      var n = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      var a = AudioObjectPropertyAddress(
        mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      try check(AudioObjectGetPropertyData(tap, &a, 0, nil, &n, &f))
      let m = SpectrumMeter(size: Self.size, rate: f.mSampleRate > 0 ? f.mSampleRate : 48_000)
      lock.withLock { meter = m }
      let about: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Reef music lighting",
        kAudioAggregateDeviceUIDKey: UUID().uuidString,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
      ]
      try check(AudioHardwareCreateAggregateDevice(about as CFDictionary, &device))
      try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, _, _, _ in self?.take(input) })
      try check(AudioDeviceStart(device, proc))
    } catch {
      shut()
      throw error
    }
  }

  private func shut() {
    if device != kAudioObjectUnknown {
      if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
      AudioHardwareDestroyAggregateDevice(device)
    }
    if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    (proc, device, tap) = (nil, AudioObjectID(kAudioObjectUnknown), AudioObjectID(kAudioObjectUnknown))
  }

  private func take(_ list: UnsafePointer<AudioBufferList>) {
    let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
    guard let first = b.first, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return }
    let step = max(1, Int(first.mNumberChannels)), n = Int(first.mDataByteSize) / 4
    lock.lock(); defer { lock.unlock() }
    for i in stride(from: 0, to: n, by: step) {
      ring[head] = p[i]
      head = (head + 1) % Self.size
    }
  }

  /// Levels now, 0...5 each, bass first. Call at a steady rate.
  func read() -> [UInt8] {
    lock.withLock { meter.levels(Array(ring[head...] + ring[..<head])) }
  }
}

/// Turns sound into 16 bands spaced the way ears hear them, scaled to the
/// loudest recent moment so quiet and loud playback both fill the keys.
struct SpectrumMeter {
  private let size: Int
  private let edges: [Int]
  private let window: [Float]
  private let dft: vDSP.DiscreteFourierTransform<Float>?
  private var ceiling: Float = -30
  private var shown = [Float](repeating: 0, count: 16)

  init(size: Int, rate: Double) {
    self.size = size
    let top = min(14_000, rate / 2)
    var e = (0...16).map { Int((50 * pow(top / 50, Double($0) / 16)) * Double(size) / rate) }
    // Low bands are narrower than one step of the transform; keep them apart.
    for i in 1...16 { e[i] = max(e[i], e[i - 1] + 1) }
    edges = e
    window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    dft = try? .init(count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
  }

  mutating func levels(_ samples: [Float]) -> [UInt8] {
    guard let dft, samples.count == size else { return .init(repeating: 0, count: 16) }
    var want = [Float](repeating: 0, count: 16)
    if vDSP.rootMeanSquare(samples) > 0.000_05 {
      let (re, im) = dft.transform(real: vDSP.multiply(samples, window), imaginary: [Float](repeating: 0, count: size))
      var db = [Float](repeating: -120, count: 16)
      for b in 0..<16 {
        var peak: Float = 0
        for k in edges[b]..<min(max(edges[b + 1], edges[b] + 1), size / 2) { peak = max(peak, re[k] * re[k] + im[k] * im[k]) }
        // Music gets quieter with pitch, so higher bands are lifted to match.
        db[b] = 10 * log10(max(peak, 1e-12) / Float(size * size / 16)) + Float(b) * 1.8
      }
      ceiling = max(db.max()!, ceiling - 0.15, -70)
      want = db.map { min(max(($0 - ceiling + 30) / 30, 0), 1) * 5 }
    }
    // Jump up with the beat, fall back gently.
    for b in 0..<16 { shown[b] = max(want[b], shown[b] - 0.45) }
    return shown.map { UInt8(min(max($0, 0), 5).rounded()) }
  }
}

/// Watches a 64×36 copy of the main display and reduces it to one colour.
final class ScreenAverage: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var target = (r: 0.0, g: 0.0, b: 0.0)
  private var shown = (r: 0.0, g: 0.0, b: 0.0)
  private var stream: SCStream?
  private var stopped = false
  var failed: (@Sendable () -> Void)?

  static var allowed: Bool { CGPreflightScreenCaptureAccess() }

  func start() async throws {
    let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let main = CGMainDisplayID()
    guard let d = all.displays.first(where: { $0.displayID == main }) ?? all.displays.first else { throw CancellationError() }
    // Reef draws the same colour on screen, which would feed back into itself.
    let own = all.applications.filter { $0.processID == getpid() }
    let c = SCStreamConfiguration()
    (c.width, c.height) = (64, 36)
    c.minimumFrameInterval = CMTime(value: 1, timescale: 20)
    c.pixelFormat = kCVPixelFormatType_32BGRA
    c.colorSpaceName = CGColorSpace.sRGB
    c.showsCursor = false
    let s = SCStream(filter: SCContentFilter(display: d, excludingApplications: own, exceptingWindows: []), configuration: c, delegate: self)
    try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "reef.screen"))
    try await s.startCapture()
    let late = lock.withLock { () -> Bool in if !stopped { stream = s }; return stopped }
    if late { try? await s.stopCapture() }
  }

  func stop() {
    let s = lock.withLock { () -> SCStream? in stopped = true; defer { stream = nil }; return stream }
    if let s { Task { try? await s.stopCapture() } }
  }

  func stream(_ s: SCStream, didStopWithError error: Error) {
    if !lock.withLock({ stopped }) { failed?() }
  }

  func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, let px = b.imageBuffer else { return }
    CVPixelBufferLockBaseAddress(px, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(px)?.assumingMemoryBound(to: UInt8.self) else { return }
    let c = Self.average(base, width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px), row: CVPixelBufferGetBytesPerRow(px))
    lock.withLock { target = c }
  }

  /// A plain mean turns every screen grey, so colourful pixels count for more.
  static func average(_ p: UnsafePointer<UInt8>, width: Int, height: Int, row: Int) -> (r: Double, g: Double, b: Double) {
    var s = (r: 0.0, g: 0.0, b: 0.0), total = 0.0
    for y in 0..<height {
      for x in 0..<width {
        let i = y * row + x * 4
        let b = Double(p[i]), g = Double(p[i + 1]), r = Double(p[i + 2])
        let w = 0.06 + (max(r, g, b) - min(r, g, b)) / 255
        s.r += r * w; s.g += g * w; s.b += b * w; total += w
      }
    }
    return total > 0 ? (s.r / total, s.g / total, s.b / total) : s
  }

  /// The colour now, eased so cuts don't flash. Call at a steady rate.
  func read() -> RGB {
    lock.withLock {
      shown.r += (target.r - shown.r) * 0.3
      shown.g += (target.g - shown.g) * 0.3
      shown.b += (target.b - shown.b) * 0.3
      func u(_ v: Double) -> UInt8 { UInt8(min(max(v, 0), 255).rounded()) }
      return RGB(u(shown.r), u(shown.g), u(shown.b))
    }
  }
}

/// Runs whichever capture the current effect needs, and only while it needs it.
@MainActor @Observable
final class LiveLights {
  enum State: Equatable { case off, running, quiet, needsScreen, failed(String) }
  private(set) var state = State.off
  /// What the on-screen keyboard shows. Left alone while Reef is in the background.
  private(set) var levels = [UInt8](repeating: 0, count: 16)
  private(set) var colour = RGB.black

  @ObservationIgnored private var effect: Effect?
  @ObservationIgnored private var sound: SoundLevels?
  @ObservationIgnored private var screen: ScreenAverage?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var heard = Date()
  @ObservationIgnored private var last: [UInt8]?
  @ObservationIgnored private var sending = false
  @ObservationIgnored private var link = Link.bluetooth
  /// Hands a frame to the keyboard and reports whether it went out.
  @ObservationIgnored var send: (_ packet: [UInt8], _ done: @escaping @MainActor (Bool) -> Void) -> Void = { _, d in d(false) }

  func run(_ e: Effect?, link: Link) {
    self.link = link
    let e = e?.isLive == true ? e : nil
    if e == effect, e == nil || state == .running || state == .quiet { return }
    stop()
    effect = e
    guard let e else { return }
    if e == .music {
      let s = SoundLevels()
      sound = s
      heard = .distantFuture  // no complaints about silence until it has started
      state = .running
      Task {
        do { try await s.start(); if self.sound === s { self.heard = Date() } } catch {
          if self.sound === s { self.fail("macOS didn't let Reef listen to this Mac's sound.") }
        }
      }
    } else {
      guard ScreenAverage.allowed else { state = .needsScreen; return }
      let s = ScreenAverage()
      s.failed = { [weak self, weak s] in
        Task { @MainActor in if let self, self.screen === s { self.fail() } }
      }
      screen = s
      state = .running
      Task {
        do { try await s.start() } catch { if self.screen === s { self.fail() } }
      }
    }
    let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  private func fail(_ why: String = "Reef can't see the screen right now.") {
    stop()
    state = .failed(why)
  }

  private func stop() {
    timer?.invalidate()
    sound?.stop()
    screen?.stop()
    (timer, sound, screen, last, sending, effect) = (nil, nil, nil, nil, false, nil)
    state = .off
  }

  private func tick() {
    let packet: [UInt8]
    if let sound {
      let l = sound.read()
      if l.contains(where: { $0 > 0 }) { heard = Date() }
      let now: State = Date().timeIntervalSince(heard) > 4 ? .quiet : .running
      if state != now { state = now }
      if NSApp.isActive, levels != l { levels = l }
      packet = Packet.music(l, link: link)
    } else if let screen {
      let c = screen.read()
      if NSApp.isActive, colour != c { colour = c }
      packet = Packet.screenColour(c)
    } else { return }
    // One frame at a time, and none when nothing changed: the newest always
    // wins, and a still screen or silence lets the keyboard go to sleep.
    guard !sending, packet != last else { return }
    sending = true
    let mine = timer
    send(packet) { [weak self] ok in
      guard let self, self.timer === mine else { return }
      self.sending = false
      if ok { self.last = packet }
    }
  }
}
