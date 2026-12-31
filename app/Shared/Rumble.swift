import CoreHaptics
import GameController

/// Lets the player feel shots and wounds: through the controller in use, or on an
/// iPhone held in the hands, through the phone.
@MainActor
final class Rumble {
    var isOn = true
    private weak var controller: GCController?
    private var engine: CHHapticEngine?
    #if os(iOS)
    private let phone = UIImpactFeedbackGenerator(style: .heavy)
    #endif

    func play(_ what: GameFeedback, strength: Float, on controller: GCController?) {
        guard isOn else { return }
        guard let controller else {
            #if os(iOS)
            phone.impactOccurred(intensity: CGFloat(what == .shot ? 0.8 : strength))
            #endif
            return
        }
        guard let engine = engine(for: controller), let player = try? engine.makePlayer(with: pattern(what, strength)) else { return }
        try? engine.start()
        try? player.start(atTime: CHHapticTimeImmediate)
    }

    /// Engines are costly to make, so each controller keeps one.
    private func engine(for controller: GCController) -> CHHapticEngine? {
        if self.controller === controller { return engine }
        self.controller = controller
        engine = controller.haptics?.createEngine(withLocality: .default)
        engine?.playsHapticsOnly = true
        engine?.isAutoShutdownEnabled = true
        return engine
    }

    private func pattern(_ what: GameFeedback, _ strength: Float) throws -> CHHapticPattern {
        func event(_ intensity: Float, _ sharpness: Float, _ duration: TimeInterval) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ], relativeTime: 0, duration: duration)
        }
        return try CHHapticPattern(events: [what == .shot ? event(0.9, 0.7, 0.09) : event(strength, 0.2, 0.35)], parameters: [])
    }
}
