import AVFoundation
import Foundation
import NaturalLanguage
import Observation
import CoreModels

/// Native offline macOS Text-to-Speech controller using `AVSpeechSynthesizer`
/// with automatic language detection via Apple's `NaturalLanguage` framework.
@MainActor
@Observable
public final class NativeSpeechController: NSObject, AVSpeechSynthesizerDelegate {
    public private(set) var speakingClipID: UUID?
    private var activeUtterance: AVSpeechUtterance?
    private let synthesizer = AVSpeechSynthesizer()

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func isSpeaking(_ clipID: UUID) -> Bool {
        speakingClipID == clipID
    }

    @discardableResult
    public func toggleSpeak(for item: ClipItem) -> Bool {
        guard item.sensitivity != .sensitiveSecret else { return false }
        if speakingClipID == item.id {
            stop()
            return false
        }

        let text = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        let utterance = AVSpeechUtterance(string: String(text.prefix(4_000)))
        if let voice = bestVoice(for: text) {
            utterance.voice = voice
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate

        // Assign the new activeUtterance BEFORE stopping the previous one so the async didCancel
        // callback from the old utterance never clobbers the new speakingClipID.
        activeUtterance = utterance
        speakingClipID = item.id
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        synthesizer.speak(utterance)
        return true
    }

    public func stop() {
        activeUtterance = nil
        speakingClipID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func bestVoice(for text: String) -> AVSpeechSynthesisVoice? {
        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        if let dominant = SearchTextNormalizer.detectLanguage(for: text, minCharacters: 2) {
            let rawCode = dominant.rawValue.lowercased()
            // 1. Prefer exact BCP-47 / script matches (e.g. zh-Hans vs zh-Hant, pt-BR vs pt-PT) sorted by voice quality
            let exactMatches = allVoices.filter { $0.language.lowercased() == rawCode }
            if let best = highestQualityVoice(from: exactMatches) {
                return best
            }
            // 2. Match base language (e.g. "fr", "es", "fa", "ja") preferring the user's preferred regional variant & highest quality
            let base = String(rawCode.prefix(while: { $0 != "-" && $0 != "_" }))
            let baseMatches = allVoices.filter { voice in
                let vLang = voice.language.lowercased()
                return vLang == base || vLang.hasPrefix(base + "-") || vLang.hasPrefix(base + "_")
            }
            if let best = highestQualityVoice(from: baseMatches, preferredPrefix: rawCode) {
                return best
            }
            if let direct = AVSpeechSynthesisVoice(language: dominant.rawValue) {
                return direct
            }
        }
        return AVSpeechSynthesisVoice(language: Locale.current.identifier)
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private func highestQualityVoice(
        from candidates: [AVSpeechSynthesisVoice],
        preferredPrefix: String? = nil
    ) -> AVSpeechSynthesisVoice? {
        guard !candidates.isEmpty else { return nil }
        let userPreferred = Locale.preferredLanguages.map { $0.lowercased() }
        return candidates.max { lhs, rhs in
            let lScore = voiceRank(lhs, preferredPrefix: preferredPrefix, userPreferred: userPreferred)
            let rScore = voiceRank(rhs, preferredPrefix: preferredPrefix, userPreferred: userPreferred)
            return lScore < rScore
        }
    }

    private func voiceRank(
        _ voice: AVSpeechSynthesisVoice,
        preferredPrefix: String?,
        userPreferred: [String]
    ) -> Int {
        var score = 0
        switch voice.quality {
        case .premium: score += 300
        case .enhanced: score += 200
        default: score += 100
        }
        let lang = voice.language.lowercased()
        if let preferredPrefix, lang.hasPrefix(preferredPrefix) {
            score += 40
        }
        if userPreferred.contains(lang) {
            score += 20
        }
        return score
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let active = self.activeUtterance, ObjectIdentifier(active) == finishedID else { return }
            self.activeUtterance = nil
            self.speakingClipID = nil
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let active = self.activeUtterance, ObjectIdentifier(active) == cancelledID else { return }
            self.activeUtterance = nil
            self.speakingClipID = nil
        }
    }
}
