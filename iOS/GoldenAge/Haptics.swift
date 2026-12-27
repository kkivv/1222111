import CoreHaptics
import SwiftUI
import UIKit

enum Haptics {
  enum Strength: String, CaseIterable {
    case off = "不震动", light = "轻微", standard = "默认", strong = "加强"
    var gain: Float {
      switch self {
      case .off: return 0
      case .light: return 0.55
      case .standard: return 0.8
      case .strong: return 1.1
      }
    }
  }

  enum Detail: String, CaseIterable {
    case simple = "简洁", standard = "默认", rich = "丰富"
    func includes(_ level: Detail) -> Bool {
      self == .rich || level == .simple || self == level
    }
  }

  typealias Pulse = (delay: Double, intensity: Float, sharpness: Float)
  enum Cue {
    case touch, tick, soft, crisp, confirm, success, warning, error

    var pulses: [Pulse] {
      switch self {
      case .touch: return [(0, 0.31, 0.35)]
      case .tick: return [(0, 0.45, 0.83)]
      case .soft: return [(0, 0.56, 0.10)]
      case .crisp: return [(0, 0.66, 0.92)]
      case .confirm: return [(0, 0.83, 0.45)]
      case .success: return [(0, 0.45, 0.50), (0.085, 0.79, 0.76)]
      case .warning: return [(0, 0.76, 0.46), (0.12, 0.51, 0.32)]
      case .error: return [(0, 0.82, 0.85), (0.075, 0.66, 0.80), (0.15, 0.74, 0.72)]
      }
    }

    var level: Detail {
      switch self {
      case .confirm, .success, .warning, .error: return .simple
      case .tick, .soft, .crisp: return .standard
      case .touch: return .rich
      }
    }
  }

  static let strengthKey = "hapticStrength"
  static let detailKey = "hapticDetail"

  static func gain(for cue: Cue, minimum: Detail?, strength: Strength, detail: Detail) -> Float {
    detail.includes(minimum ?? cue.level) ? strength.gain : 0
  }

  @MainActor static func play(_ cue: Cue, _ minimum: Detail? = nil) {
    let defaults = UserDefaults.standard
    let strength = Strength(rawValue: defaults.string(forKey: strengthKey) ?? "") ?? .standard
    let detail = Detail(rawValue: defaults.string(forKey: detailKey) ?? "") ?? .standard
    let intensity = gain(for: cue, minimum: minimum, strength: strength, detail: detail)
    guard intensity > 0, UIApplication.shared.applicationState == .active, !Task.isCancelled else { return }
    let time = ProcessInfo.processInfo.systemUptime
    Task { await Player.shared.play(cue, gain: intensity, requestedAt: time) }
  }

  // 引擎串行启动，避免等待硬件阻塞主线程。冷启动过慢时丢弃过时的触感。
  private actor Player {
    static let shared = Player()
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?

    func play(_ cue: Cue, gain: Float, requestedAt: TimeInterval) {
      guard supported else { return }
      do {
        if engine == nil {
          let newEngine = try CHHapticEngine()
          newEngine.playsHapticsOnly = true
          newEngine.isAutoShutdownEnabled = true
          engine = newEngine
        }
        guard let engine else { return }
        try engine.start()
        guard ProcessInfo.processInfo.systemUptime - requestedAt < 0.15 else { return }
        let events = cue.pulses.map { pulse in
          CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, pulse.intensity * gain)),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: pulse.sharpness),
          ], relativeTime: pulse.delay)
        }
        let pattern = try CHHapticPattern(events: events, parameters: [])
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: CHHapticTimeImmediate)
      } catch {
        engine = nil
        NSLog("GDAG haptic playback failed: %@", error.localizedDescription)
      }
    }
  }
}

struct HapticPreferences: View {
  @AppStorage(Haptics.strengthKey) private var strength = Haptics.Strength.standard
  @AppStorage(Haptics.detailKey) private var detail = Haptics.Detail.standard

  var body: some View {
    Picker("震动强度", selection: $strength) {
      ForEach(Haptics.Strength.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
    .onChange(of: strength) { _, value in
      if value != .off { Haptics.play(.crisp, .simple) }
    }
    .accessibilityHint("只控制 GDAG 主动触发的震动，系统控件不受影响")
    Picker("触感丰富程度", selection: $detail) {
      ForEach(Haptics.Detail.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
    .disabled(strength == .off)
    .accessibilityHint("简洁保留关键结果，默认增加常用交互，丰富包含更多操作细节")
  }
}

struct SchedulePressStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.982 : 1)
      .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.24), value: configuration.isPressed)
      .onChange(of: configuration.isPressed) { _, pressed in
        if pressed { Haptics.play(.soft) }
      }
  }
}

// 保留 NavigationLink 的系统点击、取消和辅助功能行为，只在首次进入目的页反馈。
struct EntryHaptic: ViewModifier {
  let cue: Haptics.Cue
  @State private var played = false

  init(_ cue: Haptics.Cue) { self.cue = cue }

  func body(content: Content) -> some View {
    content.onAppear {
      guard !played else { return }
      played = true
      Haptics.play(cue)
    }
  }
}
