import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)

        if let controller = window?.rootViewController as? FlutterViewController {
            let sensorAdapter = VizhiSensorAdapter()
            let hapticAdapter = VizhiHapticAdapter()
            let cameraAdapter = VizhiCameraAdapter()
            let audioAdapter = VizhiAudioAdapter()
            let inferenceAdapter = VizhiInferenceAdapter()

            let sensorEvents = FlutterEventChannel(
                name: "com.vizhi.app/sensors",
                binaryMessenger: controller.binaryMessenger
            )
            sensorEvents.setStreamHandler(sensorAdapter)

            let channel = FlutterMethodChannel(
                name: "com.vizhi.app/device",
                binaryMessenger: controller.binaryMessenger
            )

            channel.setMethodCallHandler { call, result in
                switch call.method {
                case "getCapabilities":
                    var caps = sensorAdapter.getCapabilities()
                    caps["hasBackCamera"] = cameraAdapter.hasBackCamera()
                    caps["onDeviceSpeechAvailable"] = audioAdapter.isOnDeviceRecognitionAvailable()
                    caps["inferenceRuntime"] = inferenceAdapter.runtimeName()
                    result(caps)
                case "checkInstalledModels":
                    result(inferenceAdapter.checkInstalledModels())
                case "triggerHaptic":
                    let args = call.arguments as? [String: Any]
                    let pattern = (args?["pattern"] as? String) ?? "soft"
                    hapticAdapter.trigger(pattern: pattern)
                    result(nil)
                case "requestAudioFocus":
                    let args = call.arguments as? [String: Any]
                    let urgent = (args?["urgent"] as? Bool) ?? false
                    audioAdapter.configureSession(urgent: urgent)
                    result(nil)
                case "abandonAudioFocus":
                    audioAdapter.deactivateSession()
                    result(nil)
                case "setTorch":
                    let args = call.arguments as? [String: Any]
                    let enabled = (args?["enabled"] as? Bool) ?? false
                    result(cameraAdapter.setTorch(enabled: enabled))
                case "recognizeTextTesseract", "runDepthInference", "runSegmentationInference":
                    result(nil)
                case "synthesizeOfflineTts":
                    result(false)
                default:
                    result(FlutterMethodNotImplemented)
                }
            }
        }

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
}
