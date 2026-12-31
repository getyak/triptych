import MediaEngine

/// Fixed point hundredths of a point. Unknown observations are neutral.
public struct Evidence: Sendable {
    public let shot: ShotID
    public let score: Int

    public init?(shot: ShotID, detail: Int, expression: Int?, composition: Int,
                 exposure: Int, motion: Int?, aesthetics: Int) {
        let values = [detail, expression ?? 50, composition, exposure, motion ?? 50, aesthetics]
        guard values.allSatisfy({ (0...100).contains($0) }) else { return nil }
        self.shot = shot
        self.score = zip(values, [28, 22, 18, 12, 12, 8]).reduce(0) { $0 + $1.0 * $1.1 }
    }

    public static func preferred(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.score == rhs.score ? lhs.shot.index < rhs.shot.index : lhs.score > rhs.score
    }
}

public enum Route: Sendable {
    case local, privateCompute, externalSheet
}

public protocol FrameAnalyzing: Actor {
    func inspect(_ journey: Journey) async throws -> [Evidence]
}

public protocol Directing: Actor {
    func propose(_ evidence: [Evidence], for journey: Journey, via route: Route) async throws -> [Cut]
}

public protocol Verifying: Sendable {
    func verify(_ cut: Cut, against evidence: [Evidence]) throws
}

/// Transport is denied by default. The caller supplies a consent scoped to this job.
public struct SheetPermit: Sendable {
    public init() {}

    public func allows(explicitConsent: Bool, automated: Bool, longestSide: Int,
                       bytes: Int, estimatedMicrosCNY: Int, used: Bool) -> Bool {
        explicitConsent && !automated && !used && (1...512).contains(longestSide)
            && (1...163_840).contains(bytes) && (1..<20_000).contains(estimatedMicrosCNY)
    }
}
