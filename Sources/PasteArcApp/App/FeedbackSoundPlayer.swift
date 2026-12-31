import AppKit
import PasteDispatch

/// Unified acoustic cue facade delegating to PasteArc's zero-allocation procedural `RevolverSoundEngine`.
/// Replaces legacy macOS system bleeps (`Tink` / `Pop`) with cohesive, cooldown-protected studio tones.
@MainActor
public enum FeedbackSoundPlayer {
    /// Linear volume scale from 0.0 (muted) to 1.0 (100%), synced with `AppCoordinator.soundVolumePercent`.
    public static var volumeScale: Float = 1.0

    public static func playCopyCue(enabled: Bool) {
        guard enabled, volumeScale > 0.001 else { return }
        RevolverSoundEngine.shared.playCopyConfirm()
    }

    public static func playPinCue(enabled: Bool) {
        guard enabled, volumeScale > 0.001 else { return }
        RevolverSoundEngine.shared.playPinConfirm()
    }
}
