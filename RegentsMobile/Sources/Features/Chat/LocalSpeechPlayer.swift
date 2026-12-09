import AVFoundation
import Foundation
import Observation

/// 100% offline assistant read-aloud powered by on-device `AVSpeechSynthesizer`.
@Observable
@MainActor
final class LocalSpeechPlayer: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var speakingMessageID: UUID?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var activeUtteranceID: ObjectIdentifier?

    private func ensureSynthesizer() -> AVSpeechSynthesizer {
        if let synthesizer { return synthesizer }
        let created = AVSpeechSynthesizer()
        created.delegate = self
        synthesizer = created
        return created
    }

    func toggle(messageID: UUID, text: String) {
        if speakingMessageID == messageID { stop(); return }
        stop()
        let cleaned = text.replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        activeUtteranceID = ObjectIdentifier(utterance)
        speakingMessageID = messageID
        ensureSynthesizer().speak(utterance)
    }

    func stop() {
        activeUtteranceID = nil
        if let synthesizer, synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingMessageID = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor in
            if self.activeUtteranceID == finishedID {
                self.activeUtteranceID = nil
                self.speakingMessageID = nil
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledID = ObjectIdentifier(utterance)
        Task { @MainActor in
            if self.activeUtteranceID == cancelledID {
                self.activeUtteranceID = nil
                self.speakingMessageID = nil
            }
        }
    }
}
