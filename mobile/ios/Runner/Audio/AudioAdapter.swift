import AVFoundation
import Speech

class VizhiAudioAdapter {
    func isOnDeviceRecognitionAvailable() -> Bool {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
        return recognizer?.supportsOnDeviceRecognition ?? false
    }

    func configureSession(urgent: Bool) {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = urgent
            ? [.defaultToSpeaker, .interruptSpokenAudioAndMixWithOthers]
            : [.defaultToSpeaker, .duckOthers]
        try? session.setCategory(.playAndRecord, mode: .spokenAudio, options: options)
        try? session.setActive(true)
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
