import CoreHaptics
import UIKit

class VizhiHapticAdapter {
    private var engine: CHHapticEngine?

    init() {
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            engine = try? CHHapticEngine()
            try? engine?.start()
        }
    }

    func trigger(pattern: String) {
        if let engine = engine, CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            let events: [CHHapticEvent]
            switch pattern {
            case "urgent":
                events = [0.0, 0.14, 0.28].map { t in
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9)
                        ],
                        relativeTime: t
                    )
                }
            case "dropoff":
                events = [
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                        ],
                        relativeTime: 0.0,
                        duration: 0.22
                    ),
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.8)
                        ],
                        relativeTime: 0.30,
                        duration: 0.22
                    )
                ]
            default:
                events = [
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.6),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4)
                        ],
                        relativeTime: 0.0
                    )
                ]
            }
            if let chPattern = try? CHHapticPattern(events: events, parameters: []),
               let player = try? engine.makePlayer(with: chPattern) {
                try? player.start(atTime: 0)
                return
            }
        }

        let style: UIImpactFeedbackGenerator.FeedbackStyle =
            (pattern == "urgent" || pattern == "dropoff") ? .heavy : .medium
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }
}
