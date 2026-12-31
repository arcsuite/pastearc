import AppKit
import Foundation

/// Zero-dependency, ultra-low-latency procedural acoustic engine for PasteArc Revolver.
/// Synthesizes studio-grade Swiss-watch / camera-dial micro-ticks, soft boundary stops,
/// airy Thanos dust-sweep, and crystalline Undo shimmer purely in memory (0% idle CPU, 100% offline).
@MainActor
public final class RevolverSoundEngine {
    public static let shared = RevolverSoundEngine()

    public var isEnabled: Bool = true

    /// Linear volume scale from 0.0 (muted) to 1.0 (100%). Controlled by Settings -> Sound Effects Volume.
    public var volumeScale: Float = 1.0

    private var canPlay: Bool {
        isEnabled && volumeScale > 0.001
    }

    private let tickPool: [[NSSound]]
    private let copyPool: [NSSound]
    private let pinPool: [NSSound]
    private let boundarySound: NSSound?
    private let snapDissolveSound: NSSound?
    private let undoShimmerSound: NSSound?
    private var voiceCursor: Int = 0
    private var copyVoiceCursor: Int = 0
    private var pinVoiceCursor: Int = 0
    private var lastTickAt: TimeInterval = 0
    private var lastBoundaryAt: TimeInterval = 0
    private var lastCopyAt: TimeInterval = 0
    private var lastPinAt: TimeInterval = 0

    private init() {
        // 3 subtle pitch-varied Swiss-watch dial ticks, each with 3 polyphonic voices for smooth rapid scrolling
        let pitches: [Double] = [2780.0, 2920.0, 3060.0]
        var pools: [[NSSound]] = []
        for freq in pitches {
            let wav = Self.synthesizeDialTickWAV(baseFrequency: freq)
            var voices: [NSSound] = []
            for _ in 0..<3 {
                if let s = NSSound(data: wav) {
                    s.volume = 0.24
                    voices.append(s)
                }
            }
            pools.append(voices)
        }
        self.tickPool = pools

        let copyWAV = Self.synthesizeCopyConfirmWAV()
        self.copyPool = (0..<2).compactMap { _ in
            let s = NSSound(data: copyWAV)
            s?.volume = 0.20
            return s
        }

        let pinWAV = Self.synthesizePinConfirmWAV()
        self.pinPool = (0..<2).compactMap { _ in
            let s = NSSound(data: pinWAV)
            s?.volume = 0.21
            return s
        }

        let boundaryWAV = Self.synthesizeBoundaryStopWAV()
        let boundary = NSSound(data: boundaryWAV)
        boundary?.volume = 0.18
        self.boundarySound = boundary

        let dissolveWAV = Self.synthesizeDustSweepWAV()
        let dissolve = NSSound(data: dissolveWAV)
        dissolve?.volume = 0.26
        self.snapDissolveSound = dissolve

        let undoWAV = Self.synthesizeUndoShimmerWAV()
        let undo = NSSound(data: undoWAV)
        undo?.volume = 0.22
        self.undoShimmerSound = undo
    }

    /// Plays a crisp, refined Swiss-watch / camera aperture-ring micro-tick on each Revolver chamber detent.
    public func playDetentTick(stepIndex: Int, isMomentum: Bool = false) {
        guard canPlay, !tickPool.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let minInterval: TimeInterval = isMomentum ? 0.042 : 0.028
        guard (now - lastTickAt) >= minInterval else { return }
        lastTickAt = now

        let pitchBucket = abs(stepIndex) % tickPool.count
        let voices = tickPool[pitchBucket]
        guard !voices.isEmpty else { return }
        let sound = voices[voiceCursor % voices.count]
        voiceCursor &+= 1
        sound.volume = (isMomentum ? 0.16 : 0.24) * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays an immediate acoustic preview tick at the current `volumeScale` when adjusting Sound Volume in Settings.
    public func playVolumePreview() {
        guard canPlay, let voices = tickPool.first, let sound = voices.first else { return }
        sound.volume = 0.24 * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays a soft, muted mechanical stop when reaching the start or end of the Revolver drum (cooldown-protected).
    public func playBoundaryStop() {
        guard canPlay, let sound = boundarySound else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastBoundaryAt) >= 0.35 else { return }
        lastBoundaryAt = now
        sound.volume = 0.18 * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays a refined airy wind-sweep sound synced to the upward-right Thanos Snap disintegration.
    public func playSnapDissolve() {
        guard canPlay, let sound = snapDissolveSound else { return }
        sound.volume = 0.26 * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays a delicate crystalline shimmer chime on Undo reassembly.
    public func playUndoShimmer() {
        guard canPlay, let sound = undoShimmerSound else { return }
        sound.volume = 0.22 * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays a crisp, whisper-quiet studio glass tap on Copy / Paste / Move commit (45ms anti-collision cooldown).
    public func playCopyConfirm() {
        guard canPlay, !copyPool.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastCopyAt) >= 0.045 else { return }
        lastCopyAt = now
        let sound = copyPool[copyVoiceCursor % copyPool.count]
        copyVoiceCursor &+= 1
        sound.volume = 0.20 * volumeScale
        sound.stop()
        sound.play()
    }

    /// Plays a soft, warm upward tactile lock chime on Pin / Arm / Queue actions (45ms anti-collision cooldown).
    public func playPinConfirm() {
        guard canPlay, !pinPool.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastPinAt) >= 0.045 else { return }
        lastPinAt = now
        let sound = pinPool[pinVoiceCursor % pinPool.count]
        pinVoiceCursor &+= 1
        sound.volume = 0.21 * volumeScale
        sound.stop()
        sound.play()
    }

    // MARK: - Procedural 16-bit 44.1kHz Mono PCM WAV Generators

    private static func synthesizeCopyConfirmWAV() -> Data {
        let sampleRate = 44_100
        let duration = 0.020 // 20ms warm muted glass tap
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let attack = min(1.0, t / 0.0006)
            let decay = exp(-t * 260.0)
            let body = sin(2.0 * .pi * 1680.0 * t) * 0.65
                + sin(2.0 * .pi * 2520.0 * t) * exp(-t * 380.0) * 0.28
                + sin(2.0 * .pi * 840.0 * t) * exp(-t * 420.0) * 0.18
            let v = max(-1.0, min(1.0, body * attack * decay))
            samples[i] = Int16(v * 22_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizePinConfirmWAV() -> Data {
        let sampleRate = 44_100
        let duration = 0.028 // 28ms soft tactile upward lock
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let attack = min(1.0, t / 0.0008)
            let decay = exp(-t * 175.0)
            let freq = 1240.0 + min(1.0, t / 0.016) * 420.0
            let body = sin(2.0 * .pi * freq * t) * 0.68
                + sin(2.0 * .pi * (freq * 1.5) * t) * exp(-t * 260.0) * 0.24
            let v = max(-1.0, min(1.0, body * attack * decay))
            samples[i] = Int16(v * 21_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizeDialTickWAV(baseFrequency: Double) -> Data {
        let sampleRate = 44_100
        let duration = 0.014 // 14ms crisp mechanical escapement tick
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        var seed: UInt64 = 0x5741544348544943

        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let attack = min(1.0, t / 0.00045)
            let decay = exp(-t * 430.0)
            let body = sin(2.0 * .pi * baseFrequency * t) * 0.62
                + sin(2.0 * .pi * (baseFrequency * 2.04) * t) * 0.28
                + sin(2.0 * .pi * 920.0 * t) * exp(-t * 680.0) * 0.22
            // Tiny 1.2ms micro-transient click
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = (Double(Int64(bitPattern: seed) >> 33) / Double(Int32.max)) * exp(-t * 1650.0) * 0.30
            let v = max(-1.0, min(1.0, (body + noise) * attack * decay))
            samples[i] = Int16(v * 26_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizeBoundaryStopWAV() -> Data {
        let sampleRate = 44_100
        let duration = 0.022
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let attack = min(1.0, t / 0.0008)
            let decay = exp(-t * 240.0)
            let tone = sin(2.0 * .pi * 390.0 * t) * 0.72 + sin(2.0 * .pi * 780.0 * t) * 0.24
            let v = max(-1.0, min(1.0, tone * attack * decay))
            samples[i] = Int16(v * 24_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizeDustSweepWAV() -> Data {
        let sampleRate = 44_100
        let duration = 0.24
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        var seed: UInt64 = 0x5448414E4F534455
        var lp: Double = 0
        var hpPrev: Double = 0
        var hpOut: Double = 0

        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let norm = t / duration
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: seed) >> 33) / Double(Int32.max)
            // Airy sweeping band-pass breeze
            let alphaLP = 0.12 + norm * 0.26
            lp += alphaLP * (white - lp)
            hpOut = 0.88 * (hpOut + lp - hpPrev)
            hpPrev = lp
            let env = sin(norm * .pi) * pow(1.0 - norm, 0.75)
            let v = max(-1.0, min(1.0, hpOut * env * 1.45))
            samples[i] = Int16(v * 22_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizeUndoShimmerWAV() -> Data {
        let sampleRate = 44_100
        let duration = 0.19
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let n1 = sin(2.0 * .pi * 1046.5 * t) * exp(-t * 22.0) * 0.45
            let t2 = max(0, t - 0.045)
            let n2 = (t >= 0.045 ? sin(2.0 * .pi * 1567.98 * t2) * exp(-t2 * 20.0) * 0.45 : 0.0)
            let env = min(1.0, t / 0.005)
            let v = max(-1.0, min(1.0, (n1 + n2) * env))
            samples[i] = Int16(v * 20_000.0)
        }
        return encodeWAV(samples: samples, sampleRate: sampleRate)
    }

    private static func encodeWAV(samples: [Int16], sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let chunkSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        var leChunk = chunkSize.littleEndian
        data.append(Data(bytes: &leChunk, count: 4))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        var subchunk1: UInt32 = UInt32(16).littleEndian
        data.append(Data(bytes: &subchunk1, count: 4))
        var audioFormat: UInt16 = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFormat, count: 2))
        var leChannels = numChannels.littleEndian
        data.append(Data(bytes: &leChannels, count: 2))
        var leRate = UInt32(sampleRate).littleEndian
        data.append(Data(bytes: &leRate, count: 4))
        var leByteRate = byteRate.littleEndian
        data.append(Data(bytes: &leByteRate, count: 4))
        var leAlign = blockAlign.littleEndian
        data.append(Data(bytes: &leAlign, count: 2))
        var leBits = bitsPerSample.littleEndian
        data.append(Data(bytes: &leBits, count: 2))
        data.append(contentsOf: "data".utf8)
        var leDataSize = dataSize.littleEndian
        data.append(Data(bytes: &leDataSize, count: 4))
        samples.withUnsafeBufferPointer { buf in
            guard let baseAddress = buf.baseAddress else { return }
            data.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(baseAddress).assumingMemoryBound(to: UInt8.self),
                count: Int(dataSize)
            ))
        }
        return data
    }
}
