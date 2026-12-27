import CoreML
import Foundation
import Vision

class VizhiInferenceAdapter {
    private var visionModel: VNCoreMLModel?

    func runtimeName() -> String {
        return "Core ML + Vision (iOS on-device)"
    }

    func loadDetectorIfPresent() -> Bool {
        guard let url = Bundle.main.url(forResource: "vizhi_detector", withExtension: "mlmodelc") else {
            return false
        }
        guard let mlModel = try? MLModel(contentsOf: url),
              let vnModel = try? VNCoreMLModel(for: mlModel) else {
            return false
        }
        visionModel = vnModel
        return true
    }

    func checkInstalledModels() -> [String: Bool] {
        let hasCoreMlDetector =
            Bundle.main.url(forResource: "vizhi_detector", withExtension: "mlmodelc") != nil
        let hasDepth =
            Bundle.main.url(forResource: "vizhi_depth", withExtension: "mlmodelc") != nil
        return [
            "detectorBundled": hasCoreMlDetector,
            "multiClassDetectorInstalled": hasCoreMlDetector,
            "depthModelInstalled": hasDepth,
            "segmentationModelInstalled": false,
            "sherpaTamilSttInstalled": false,
            "sherpaTamilTtsInstalled": false,
            "tesseractTamilInstalled": false
        ]
    }
}
