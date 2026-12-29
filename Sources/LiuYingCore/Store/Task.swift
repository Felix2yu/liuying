import Foundation

public enum TaskState: String, Codable, Sendable, CaseIterable {
    case pending
    case downloading
    case done
    case failed
    /// 用户主动取消。终态，不再被 claim 自动重跑；可用「重新下载」显式 requeue。
    case cancelled
    /// 已交给 Downie 等外部应用，脚本侧无法确认完成。
    /// 不算 done，用户确认后才转 done；期间不删 links.txt、不自动重试。
    case sent

    public var displayName: String {
        switch self {
        case .pending: "待处理"
        case .downloading: "下载中"
        case .done: "已完成"
        case .failed: "失败"
        case .cancelled: "已取消"
        case .sent: "已交给 Downie"
        }
    }
}

/// 单条任务的下载内容。固化在任务上，去重键与后端参数都由它派生，
/// 避免「入队时的全局设置」与「下载时的全局设置」不一致。
public enum MediaMode: String, Codable, Sendable, CaseIterable {
    case video
    case audio

    public var displayName: String {
        switch self {
        case .video: "视频 + 音频"
        case .audio: "仅音频"
        }
    }

    /// 该模式是否只对 B 站生效（内嵌引擎只有 B 站支持 -audio-only）。
    public var isAudioOnly: Bool { self == .audio }
}

public enum TaskSource: String, Codable, Sendable, CaseIterable {
    case icloud
    /// 用户在 App 里手动粘贴/拖入。
    case manual
    case share
    case clipboard
    case subscription
    /// 从 Downie 历史导出文件登记的记录（只作已完成归档，不触发下载）。
    case downieImport = "downie_import"

    public var displayName: String {
        switch self {
        case .icloud: "iCloud"
        case .manual: "手动"
        case .share: "分享"
        case .clipboard: "剪贴板"
        case .subscription: "订阅"
        case .downieImport: "Downie 导入"
        }
    }
}

/// 一次下载产出的一个文件。多 P 视频会有多行 —— 旧版只记 `sorted(new)[-1]`，这是明确的 bug。
public struct TaskOutput: Sendable, Identifiable, Hashable {
    public var id: Int64
    public var taskID: Int64
    public var path: String
    public var kind: String
    public var bytes: Int64?

    public init(id: Int64 = 0, taskID: Int64 = 0, path: String, kind: String = "video", bytes: Int64? = nil) {
        self.id = id
        self.taskID = taskID
        self.path = path
        self.kind = kind
        self.bytes = bytes
    }
}

public struct DownloadTask: Sendable, Identifiable, Equatable {
    public var id: Int64
    public var rawURL: String
    public var taskKey: String
    public var bvid: String?
    public var title: String?
    public var ownerName: String?
    public var ownerMid: Int64?
    public var state: TaskState
    public var attempts: Int
    public var backend: String?
    public var error: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var source: TaskSource
    public var subscriptionID: Int64?
    public var pubdate: Date?
    public var duration: Int?
    public var pageCount: Int?
    /// 失败退避的下次可领时间；nil 表示立即可领。
    public var nextRetryAt: Date?
    /// 下载内容（视频+音频 / 仅音频）。入队时固化，下载时据此选参数。
    public var mediaMode: MediaMode
    public var outputs: [TaskOutput]

    /// 队列行优先显示标题，退化为 BV，再退化为原始链接。
    /// 旧记录没回填标题时，从已下载的媒体文件名兜底（引擎按视频标题命名）。
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let outputTitle { return outputTitle }
        if let bvid, !bvid.isEmpty { return bvid }
        return rawURL
    }

    private var outputTitle: String? {
        guard let output = outputs.first(where: { $0.kind == "video" || $0.kind == "audio" }) else {
            return nil
        }
        let name = URL(fileURLWithPath: output.path).deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }
}

/// 待入库的一条新任务。
public struct NewTask: Sendable {
    public var rawURL: String
    public var taskKey: String
    public var source: TaskSource
    public var subscriptionID: Int64?
    public var bvid: String?
    public var title: String?
    public var ownerName: String?
    public var ownerMid: Int64?
    public var pubdate: Date?
    public var duration: Int?
    public var pageCount: Int?
    /// 本次入队选择的下载内容。由调用方传入，不读全局配置。
    public var mediaMode: MediaMode

    public init(
        rawURL: String,
        taskKey: String,
        source: TaskSource,
        subscriptionID: Int64? = nil,
        bvid: String? = nil,
        title: String? = nil,
        ownerName: String? = nil,
        ownerMid: Int64? = nil,
        pubdate: Date? = nil,
        duration: Int? = nil,
        pageCount: Int? = nil,
        mediaMode: MediaMode = .video
    ) {
        self.rawURL = rawURL
        self.taskKey = taskKey
        self.source = source
        self.subscriptionID = subscriptionID
        self.bvid = bvid
        self.title = title
        self.ownerName = ownerName
        self.ownerMid = ownerMid
        self.pubdate = pubdate
        self.duration = duration
        self.pageCount = pageCount
        self.mediaMode = mediaMode
    }
}
