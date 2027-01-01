import Foundation

/// These messages are safe to surface. Provider errors may include private filenames.
public enum IntakeError: LocalizedError, Equatable {
    case count(Int), stillOnly, incomplete, duplicate, unavailable, storage, lostLease
    case shortVideo(position: Int), unreadableVideo(position: Int)
    case noUsableLive
    case sharedStills(Int), sharedMissingMotion(affected: Int, total: Int)

    public var errorDescription: String? {
        switch self {
        case .count(let n) where n < Journey.size.lowerBound:
            "还差 \(Journey.size.lowerBound - n) 张，请一起选 3–30 张实况照片。"
        case .count: "一次最多接收 30 张实况照片。"
        case .sharedStills(let count): "这 \(count) 张照片只读到了静图"
        case .sharedMissingMotion(let affected, let total):
            affected == total ? "这 \(total) 张照片都读不到实况" : "\(total) 张照片中有 \(affected) 张读不到实况"
        case .noUsableLive: "这组没有可用的完整实况。"
        case .stillOnly: "只收到了静图。请在 Triptych 中选择实况照片。"
        case .incomplete: "没有收到完整的实况。请在 Triptych 中重新选择实况照片。"
        case .shortVideo(let position):
            "第 \(position) 张实况的动态画面不足 1.8 秒。这组还没导入，请换掉这张再试。"
        case .unreadableVideo(let position):
            "读不到第 \(position) 张实况的动态画面。这组还没导入，请换掉这张再试。"
        case .duplicate: "这组有重复的实况照片，请重新选择。"
        case .unavailable: "暂时读不到原片。请在「照片」中下载完整实况后重试。"
        case .storage: "无法写入暗房。请解锁手机并检查可用空间后重试。"
        case .lostLease: "这组照片的状态已改变，请重新打开暗房。"
        }
    }
}
