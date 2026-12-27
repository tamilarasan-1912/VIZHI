import CoreMotion
import Flutter
import Foundation

class VizhiSensorAdapter: NSObject, FlutterStreamHandler {
    private let motionManager = CMMotionManager()
    private var eventSink: FlutterEventSink?

    func getCapabilities() -> [String: Any] {
        let totalMb = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        let thermal: Int
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = 0
        case .fair: thermal = 1
        case .serious: thermal = 3
        case .critical: thermal = 4
        @unknown default: thermal = 0
        }
        return [
            "availableMemoryMb": totalMb / 2,
            "totalMemoryMb": totalMb,
            "thermalStatus": thermal,
            "hasGyroscope": motionManager.isGyroAvailable,
            "hasAccelerometer": motionManager.isAccelerometerAvailable,
            "hasVibrator": true
        ]
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 0.1
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let m = motion, let sink = self?.eventSink else { return }
                let nowMs = Int(Date().timeIntervalSince1970 * 1000)
                sink([
                    "type": "rotation_vector",
                    "values": [m.attitude.pitch, m.attitude.roll, m.attitude.yaw],
                    "timestampMs": nowMs,
                    "available": true,
                    "accuracy": "high"
                ])
            }
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        motionManager.stopDeviceMotionUpdates()
        eventSink = nil
        return nil
    }
}
