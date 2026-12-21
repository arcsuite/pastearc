import AppKit

/// Subtle, optional native macOS acoustic feedback for emotional touch.
@MainActor
public enum FeedbackSoundPlayer {
    /// Linear volume scale from 0.0 (muted) to 1.0 (100%), synced with `AppCoordinator.soundVolumePercent`.
    public static var volumeScale: Float = 1.0

    public static func playCopyCue(enabled: Bool) {
        guard enabled, volumeScale > 0.001 else { return }
        if let sound = NSSound(named: NSSound.Name("Tink")) {
            sound.volume = 0.25 * volumeScale
            sound.play()
        }
    }

    public static func playPinCue(enabled: Bool) {
        guard enabled, volumeScale > 0.001 else { return }
        if let sound = NSSound(named: NSSound.Name("Pop")) {
            sound.volume = 0.25 * volumeScale
            sound.play()
        }
    }
}
