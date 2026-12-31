import Foundation
import MediaEngine

public enum FilmStock: String, CaseIterable, Sendable {
    case daylight, linen, cyan, amber, negative, tungsten, midnight, silver, carbon, mist
}

public struct RenderPlan: Sendable {
    public let cut: Cut
    public let stock: FilmStock
    public let audio: ShotID?
    public let tracks: [ShotID: Timeline]

    public init?(cut: Cut, stock: FilmStock, audio: ShotID?, tracks: [ShotID: Timeline]) {
        guard Set(tracks.keys) == Set(cut.shots),
              audio.map(cut.shots.contains) ?? true else { return nil }
        self.cut = cut
        self.stock = stock
        self.audio = audio
        self.tracks = tracks
    }
}

public protocol FilmRendering: Actor {
    func render(_ plan: RenderPlan, in journey: UUID,
                progress: @Sendable (Double) -> Void) async throws -> LivePair
}

public protocol CubeLoading: Actor {
    /// Returns a validated, red-fastest RGB lattice in the stock's declared space.
    func load(_ stock: FilmStock) async throws -> [SIMD3<Float>]
}
