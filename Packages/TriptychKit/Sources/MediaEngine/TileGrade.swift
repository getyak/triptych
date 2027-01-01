import Foundation

/// Fixed local adjustments, in stops, applied before the shared film process.
/// The draft stores these five scalars only. There is no source histogram,
/// subject data, or frame-dependent adjustment to replay.
public struct TileGrade: Codable, Equatable, Sendable {
    public static let identity = TileGrade()

    public let exposureEV: Double
    public let shadowsEV: Double
    public let highlightsEV: Double
    /// Positive moves toward red and away from blue.
    public let warmthEV: Double
    /// Positive moves toward magenta and away from green.
    public let tintEV: Double

    private static let exposureLimit = 0.40
    private static let shadowLimit = 0.15
    private static let highlightLimit = 0.25
    private static let warmthLimit = 0.08
    private static let tintLimit = 0.05

    public init(exposureEV: Double = 0, shadowsEV: Double = 0, highlightsEV: Double = 0,
                warmthEV: Double = 0, tintEV: Double = 0) {
        func bounded(_ value: Double, _ limit: Double) -> Double {
            value.isFinite ? min(limit, max(-limit, value)) : 0
        }
        self.exposureEV = bounded(exposureEV, Self.exposureLimit)
        self.shadowsEV = bounded(shadowsEV, Self.shadowLimit)
        self.highlightsEV = bounded(highlightsEV, Self.highlightLimit)
        self.warmthEV = bounded(warmthEV, Self.warmthLimit)
        self.tintEV = bounded(tintEV, Self.tintLimit)
    }

    // Never silently change an existing saved recipe on read.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys, limit: Double) throws -> Double {
            let value = try values.decode(Double.self, forKey: key)
            guard value.isFinite, abs(value) <= limit else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values,
                                                       debugDescription: "Invalid tile grade")
            }
            return value
        }
        exposureEV = try read(.exposureEV, limit: Self.exposureLimit)
        shadowsEV = try read(.shadowsEV, limit: Self.shadowLimit)
        highlightsEV = try read(.highlightsEV, limit: Self.highlightLimit)
        warmthEV = try read(.warmthEV, limit: Self.warmthLimit)
        tintEV = try read(.tintEV, limit: Self.tintLimit)
    }
}
