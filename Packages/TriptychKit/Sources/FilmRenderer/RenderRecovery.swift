import AVFoundation
import CoreVideo
import Foundation

/// Counts the active pixels before orientation and crop. Keep small rolls
/// streaming. Large rolls decode one source at a time in short time ranges.
/// These limits budget retained source images, not the system's codec pools.
struct RenderLoad {
    let batch: Int
    var streaming: Bool { batch == 72 }

    init(bytesPerFrame: Int, reduced: Bool) {
        let mib = 1024 * 1024
        if !reduced && bytesPerFrame <= 10 * mib {
            batch = 72
        } else {
            let budget = (reduced ? 96 : 240) * mib
            batch = min(reduced ? 2 : 6, max(1, budget / max(1, bytesPerFrame)))
        }
    }

    func windows(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: batch).map { $0..<min(count, $0 + batch) }
    }
}

/// Only a fresh render transaction may retry. Never replay a Photos write.
public enum RenderRecovery: Sendable, Equatable {
    case memory, mediaReset, codecBusy, storage, access, decode, encode, other

    public init(_ error: any Error) {
        if let failure = error as? CVError {
            switch failure {
            case .allocationFailed, .poolAllocationFailed, .wouldExceedAllocationThreshold:
                self = .memory
            default:
                self = .other
            }
            return
        }
        if let failure = error as? FilmError {
            switch failure {
            case .invalidFrame: self = .decode
            case .encodingFailed: self = .encode
            default: self = .other
            }
            return
        }
        var cause: NSError? = error as NSError
        var result: Self = .other
        // Some writer failures wrap the real AV or file error. Bound the walk.
        for _ in 0..<5 {
            guard let item = cause else { break }
            if item.domain == AVFoundationErrorDomain {
                switch item.code {
                case -11819: result = .mediaReset // AVErrorMediaServicesWereReset is iOS-only.
                case AVError.outOfMemory.rawValue: result = .memory
                case AVError.diskFull.rawValue: self = .storage; return
                case AVError.decoderTemporarilyUnavailable.rawValue,
                     AVError.encoderTemporarilyUnavailable.rawValue: result = .codecBusy
                case AVError.decodeFailed.rawValue where result == .other: result = .decode
                case AVError.encodeFailed.rawValue where result == .other: result = .encode
                default: break
                }
            } else if item.domain == NSCocoaErrorDomain {
                switch item.code {
                case NSFileWriteOutOfSpaceError: self = .storage; return
                case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: self = .access; return
                default: break
                }
            } else if item.domain == NSPOSIXErrorDomain {
                switch Int32(exactly: item.code) {
                case ENOSPC: self = .storage; return
                case ENOMEM: result = .memory
                case EACCES, EPERM: self = .access; return
                default: break
                }
            }
            cause = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        self = result
    }

    nonisolated(nonsending) static func run<T>(_ attempt: (Bool) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do {
            return try await attempt(false)
        } catch {
            try Task.checkCancellation()
            switch Self(error) {
            case .mediaReset, .memory, .codecBusy:
                // Let the cancelled AV pipeline drain and the media service reconnect.
                try await Task.sleep(for: .milliseconds(450))
                try Task.checkCancellation()
                return try await attempt(true)
            default:
                throw error
            }
        }
    }
}
