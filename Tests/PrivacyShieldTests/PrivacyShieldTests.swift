import Foundation
import Testing
@testable import PrivacyShield

@Suite("Zero-Leak PrivacyShield Tests")
struct PrivacyShieldTests {
    let shield = DefaultPrivacyShield(secretAutoExpireInterval: 45)

    @Test("Ignores concealed pasteboard markers")
    func ignoresConcealedMarker() {
        let decision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            sourceBundleID: "com.apple.Safari",
            plainText: "my-secret-password"
        )
        if case .ignore = decision {
            #expect(true)
        } else {
            Issue.record("Expected concealed item to be ignored, got \(decision)")
        }
    }

    @Test("Ignores excluded password manager apps")
    func ignoresPasswordManagers() {
        let decision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.1password.1password",
            plainText: "correct-horse-battery-staple"
        )
        if case .ignore = decision {
            #expect(true)
        } else {
            Issue.record("Expected 1Password copy to be ignored, got \(decision)")
        }
    }

    @Test("Flags browser-copied API keys and OTPs as auto-expiring sensitive secrets")
    func detectsBrowserExtensionSecrets() {
        let apiDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.google.Chrome",
            plainText: "sk_live_1234567890abcdef123456"
        )
        #expect(apiDecision == .allowSensitive(autoExpireAfter: 45, reason: "API Key"))

        let otpDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Safari",
            plainText: "482910"
        )
        #expect(otpDecision == .allowSensitive(autoExpireAfter: 45, reason: "One-Time Code"))
    }

    @Test("Allows normal text")
    func allowsNormalText() {
        let decision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Notes",
            plainText: "Meeting notes for PasteArc Phase 1"
        )
        #expect(decision == .allowStandard)
    }

    @Test("Detects high-entropy random passwords via Shannon Entropy for Ephemeral Glass Vault")
    func detectsHighEntropySecret() {
        let decision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.google.Chrome",
            plainText: "k9#Xm2!qP7$vL4@nR8&z"
        )
        #expect(decision == .allowSensitive(autoExpireAfter: 45, reason: "High-Entropy Secret"))
    }

    @Test("Detects embedded API keys, JWTs, and secrets inside multi-line .env and JSON payloads (PA-06)")
    func detectsEmbeddedMultiLineSecrets() {
        let envPayload = """
        APP_ENV=production
        PORT=8080
        OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop
        LOG_LEVEL=info
        """
        let envDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.microsoft.VSCode",
            plainText: envPayload
        )
        #expect(envDecision == .allowSensitive(autoExpireAfter: 45, reason: "API Key"))

        let jsonPayload = """
        {
          "service": "billing",
          "token": "ghp_1234567890abcdefghij1234567890abcd"
        }
        """
        let jsonDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Terminal",
            plainText: jsonPayload
        )
        #expect(jsonDecision == .allowSensitive(autoExpireAfter: 45, reason: "API Key"))

        let jwtPayload = """
        Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IlBhc3RlQXJjIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c
        """
        let jwtDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Terminal",
            plainText: jwtPayload
        )
        #expect(jwtDecision == .allowSensitive(autoExpireAfter: 45, reason: "JWT Token"))
    }

    @Test("Scans secrets embedded beyond 4 KB up to 64 KB without flagging long benign documents (PA-06)")
    func detectsSecretsPastFourKilobytes() {
        let padding = String(repeating: "Quarterly operational note for offline workflow.\n", count: 140)
        #expect(padding.count > 4_096)

        let benignDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Notes",
            plainText: padding
        )
        #expect(benignDecision == .allowStandard)

        let secretAfterPadding = padding + "\nAWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE123\n"
        let secretDecision = shield.evaluate(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Notes",
            plainText: secretAfterPadding
        )
        #expect(secretDecision == .allowSensitive(autoExpireAfter: 45, reason: "API Key"))
    }

    @Test("Stage 1 Zero-Read blocks TextExpander, TypeIt4Me, nspasteboard.org markers, and expanded password managers")
    func zeroReadBlocksMarkersAndPasswordManagers() {
        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text", "de.petermaurer.TransientPasteboardType"],
            sourceBundleID: "com.smileonmymac.textexpander"
        ) != nil)

        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text", "com.typeit4me.clipping"],
            sourceBundleID: "com.ettoresoftware.TypeIt4Me"
        ) != nil)

        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text", "Pasteboard generator type"],
            sourceBundleID: "com.runningwithcrayons.Alfred"
        ) != nil)

        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.protonpass.mac"
        ) != nil)

        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.nordpass.macos"
        ) != nil)

        #expect(shield.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Notes"
        ) == nil)
    }

    @Test("Stage 1 Zero-Read honors ignoreUniversalClipboard and customIgnoredUTIs")
    func zeroReadHonorsUniversalClipboardAndCustomUTIs() {
        let configurable = DefaultPrivacyShield(
            ignoreUniversalClipboard: false,
            customIgnoredUTIs: ["com.example.custom-transient"]
        )
        let remoteTypes: Set<String> = ["public.utf8-plain-text", DefaultPrivacyShield.remoteClipboardMarker]
        #expect(configurable.shouldIgnoreBeforeReading(pasteboardTypes: remoteTypes, sourceBundleID: "com.apple.Notes") == nil)

        configurable.ignoreUniversalClipboard = true
        #expect(configurable.shouldIgnoreBeforeReading(pasteboardTypes: remoteTypes, sourceBundleID: "com.apple.Notes") != nil)

        #expect(configurable.shouldIgnoreBeforeReading(
            pasteboardTypes: ["public.utf8-plain-text", "com.example.custom-transient"],
            sourceBundleID: "com.apple.Notes"
        ) != nil)
    }
}
