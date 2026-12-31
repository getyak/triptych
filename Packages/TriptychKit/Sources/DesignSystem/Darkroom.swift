import SwiftUI
import MediaEngine

public enum Darkroom {
    public static let canvas = Color(red: 11/255, green: 11/255, blue: 12/255)
    public static let paper = Color(red: 247/255, green: 244/255, blue: 237/255)
    public static let amber = Color(red: 255/255, green: 196/255, blue: 123/255)
    public static let minimumTarget: CGFloat = 44
    public static let title = Font.system(.largeTitle, design: .serif)
    public static let metadata = Font.system(.caption, design: .monospaced)
}

public extension View {
    func darkroomControl() -> some View {
        padding(.horizontal, 20)
            .frame(minHeight: Darkroom.minimumTarget)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

public enum Feedback: String, Sendable {
    case detent, shutter, ejection
}

@MainActor public protocol FeedbackPlaying: AnyObject {
    func play(_ event: Feedback)
}

@MainActor public protocol ProofControlling: AnyObject {
    var cut: Cut { get }
    func select(_ layout: PrintLayout)
    func setMood(_ mood: Mood)
    func replace(_ shot: ShotID)
}
