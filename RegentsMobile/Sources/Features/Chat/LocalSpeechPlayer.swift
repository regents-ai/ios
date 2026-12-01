import AVFoundation
import Foundation
import Observation

/// 100% offline assistant read-aloud powered by Apple's on-device `AVSpeechSynthesizer`.
/// Zero network bytes; clean mutually-exclusive single-message playback.
@Observable
@MainActor
final class LocalSpeechPlayer: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var speakingMessageID: UUID?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(messageID: UUID, text: String) {
        if speakingMessageID == messageID {
            stop()
            return
        }
        stop()
        let cleaned = text
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speakingMessageID = messageID
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingMessageID = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingMessageID = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingMessageID = nil
        }
    }
}
