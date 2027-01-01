import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import FilmRenderer

struct RenderRecoveryTests {
    private let reset = NSError(domain: AVFoundationErrorDomain, code: -11819)

    @Test func aResetGetsOneFreshAttempt() async throws {
        var calls: [Bool] = []
        let answer = try await RenderRecovery.run { reduced in
            calls.append(reduced)
            if !reduced { throw reset }
            return 42
        }
        #expect(answer == 42)
        #expect(calls == [false, true])
        calls.removeAll()
        do {
            _ = try await RenderRecovery.run { reduced -> Int in
                calls.append(reduced)
                throw reset
            }
            Issue.record("The second error must reach the caller")
        } catch {
            #expect(RenderRecovery(error) == .mediaReset)
        }
        #expect(calls == [false, true])
    }

    @Test func pixelBufferPressureGetsOneReducedAttempt() async {
        for error: CVError in [.allocationFailed, .poolAllocationFailed, .wouldExceedAllocationThreshold] {
            #expect(RenderRecovery(error) == .memory)
        }
        var calls: [Bool] = []
        do {
            _ = try await RenderRecovery.run { reduced -> Int in
                calls.append(reduced)
                throw CVError.poolAllocationFailed
            }
            Issue.record("The second allocation failure must reach the caller")
        } catch {
            #expect(RenderRecovery(error) == .memory)
        }
        #expect(calls == [false, true])
    }

    @Test func noRetryOrStorageAdviceForUnrelatedFailures() async {
        #expect(RenderRecovery(NSError(domain: "other", code: -11819)) == .other)
        #expect(RenderRecovery(NSError(domain: AVFoundationErrorDomain, code: -11801)) == .memory)
        #expect(RenderRecovery(NSError(domain: AVFoundationErrorDomain, code: -11800,
                                        userInfo: [NSUnderlyingErrorKey: reset])) == .mediaReset)
        #expect(RenderRecovery(CocoaError(.fileWriteOutOfSpace)) == .storage)
        #expect(RenderRecovery(NSError(domain: AVFoundationErrorDomain, code: -11807)) == .storage)
        for error: any Error in [CancellationError(), CVError.invalidPixelFormat, FilmError.invalidPair, FilmError.coolingDown,
                                  FilmError.missingAudio, FilmError.unsupportedTiming,
                                  CocoaError(.fileWriteOutOfSpace), FilmError.timedOut] {
            var attempts = 0
            do {
                _ = try await RenderRecovery.run { _ -> Int in
                    attempts += 1
                    throw error
                }
                Issue.record("Must propagate the error")
            } catch {}
            #expect(attempts == 1)
        }
    }

    @Test func highResolutionIsBoundedWithoutChangingFrameCount() {
        let footprint = 2 * 2160 * 3840 * 3 + 1440 * 1920 * 3
        let normal = RenderLoad(bytesPerFrame: footprint, reduced: false)
        let reduced = RenderLoad(bytesPerFrame: footprint, reduced: true)
        #expect(normal.batch < 8)
        #expect(reduced.batch < normal.batch)
        #expect(RenderLoad(bytesPerFrame: 480 * 640 * 3, reduced: false).batch == 72)
        for load in [normal, reduced] {
            for count in 54...72 {
                #expect(load.windows(count: count).flatMap(Array.init) == Array(0..<count))
            }
        }
    }
}
