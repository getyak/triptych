import AVFoundation
import CoreGraphics
import Foundation

/// Ephemeral measurements only. In particular, never write capture times,
/// preview fingerprints, or audio statistics into a draft.
struct ShotCues: Sendable {
    var captured: Date?
    var subject: CGRect?
    var warmth: Int?
    var tint: Int?
    var motion: MotionCue?
    var sound: Int?
}

struct ColorSample {
    let warmth: Int
    let tint: Int

    init?(_ image: CGImage) {
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: bytes.baseAddress, width: 8, height: 8, bitsPerComponent: 8,
                                         bytesPerRow: 32, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            bitmap.interpolationQuality = .medium
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        guard drawn else { return nil }
        var warmth = 0, tint = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            warmth += r - b
            tint += g - (r + b) / 2
        }
        self.warmth = warmth / 64
        self.tint = tint / 64
    }
}

struct MotionCue: Sendable {
    let strength: Int
    let offsetMS: Int
    let horizontal: Int

    struct Sample {
        let time: Double
        let measurement: FrameFeatures.Movement
    }

    /// The shortest legal movie has 0.9 s on either side of the peak.
    /// Ignore distant samples, large changes and unreliable camera matches.
    static func strongest(in samples: [Sample], peak: Double) -> Self? {
        var winner: MotionCue?
        for sample in samples where abs(sample.time - peak) <= 0.7 {
            let movement = sample.measurement
            guard movement.drift <= 16, movement.action <= 55 else { continue }
            let cue = MotionCue(strength: min(100, max(0, (movement.action - 3) * 5)),
                                offsetMS: Int(((sample.time - peak) * 1_000).rounded()),
                                horizontal: movement.horizontal)
            if let old = winner, old.strength > cue.strength ||
                (old.strength == cue.strength && abs(old.offsetMS) <= abs(cue.offsetMS)) { continue }
            winner = cue
        }
        return winner
    }
}

/// Read only a short PCM interval around the automatic cover. No waveform,
/// speech information, or buffer survives the pass. This is a tiebreaker,
/// never permission to unmute, substitute a track, or mix audio.
struct SoundMeter {
    private var count = 0
    private var clipped = 0
    private var energy = 0
    private var sum = 0

    mutating func add(_ data: Data) {
        data.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count - 1, by: 2) {
                let word = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                let value = Int(Int16(littleEndian: word))
                let level = abs(value)
                count += 1
                sum += value
                if level >= 32_600 { clipped += 1 }
                energy += level * level
            }
        }
    }

    var score: Int {
        guard count > 0 else { return 0 }
        let mean = sum / count
        // Remove DC before checking for an audible signal.
        guard energy / count - mean * mean >= 32 * 32 else { return 0 }
        return max(0, 100 - clipped * 5_000 / count)
    }

    static func measure(_ asset: AVAsset, track: AVAssetTrack, at peak: CMTime) async throws -> Int? {
        try Task.checkCancellation()
        let half = CMTime(value: 1, timescale: 5)
        let edit = CMTimeRange(start: peak - half, duration: half + half)
        let overlap = try await track.load(.timeRange).intersection(edit)
        guard overlap.isValid, !overlap.isEmpty else { return nil }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = overlap
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: false, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { return nil }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { if reader.status == .reading { reader.cancelReading() } }
        var meter = SoundMeter()
        for _ in 0..<64 {
            try Task.checkCancellation()
            guard let sample = try await provider.next() else {
                return reader.status == .completed && meter.count > 0 ? meter.score : nil
            }
            guard case .dataBuffer(let bytes) = sample.content,
                  sample.totalSampleSize > 0, sample.totalSampleSize <= 384_000 - meter.count * 2 else { return nil }
            meter.add(Data(bytes))
        }
        return nil
    }
}
