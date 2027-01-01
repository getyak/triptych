import Foundation

/// Center in the upright source, measured from the top left. Zoom is relative
/// to the automatic framing, never to the previous drag or the display size.
public struct TileCrop: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let zoom: Double

    public init?(x: Double, y: Double, zoom: Double) {
        self.x = x
        self.y = y
        self.zoom = zoom
        guard isValid else { return nil }
    }

    var isValid: Bool {
        (0...1).contains(x) && (0...1).contains(y) && (1...1.6).contains(zoom)
    }
}
