import DesignSystem
import SwiftUI

/// A dark, low-frequency continuation of the paper at the viewport edges.
/// These eight colour swatches never enter the encoded proof or its hit map.
struct EdgeLight: View {
    let image: CGImage
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var phase
    @State private var swatches: Swatches?

    private struct Swatches: Sendable {
        let top: [Color]
        let bottom: [Color]
    }

    var body: some View {
        let enabled = !opaque && contrast == .standard && phase == .active
        ZStack {
            Darkroom.canvas
            if enabled, let swatches {
                VStack(spacing: 0) {
                    LinearGradient(colors: swatches.top, startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: swatches.bottom, startPoint: .leading, endPoint: .trailing)
                }
                .opacity(0.33)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.33), location: 0),
                        .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.9),
                        .init(color: .black.opacity(0.35), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: enabled ? ObjectIdentifier(image) : nil) {
            guard enabled else { swatches = nil; return }
            let sample = await Self.sample(image)
            guard !Task.isCancelled, phase == .active else { return }
            swatches = sample
        }
    }

    @concurrent private static func sample(_ image: CGImage) async -> Swatches? {
        guard !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 4, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 16, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 16))
        func row(_ y: Int) -> [Color] {
            (0..<4).map { x in
                let i = y * 16 + x * 4
                return Color(.sRGB, red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255,
                             blue: Double(bytes[i + 2]) / 255)
            }
        }
        return withExtendedLifetime(context) { Swatches(top: row(0), bottom: row(15)) }
    }
}
