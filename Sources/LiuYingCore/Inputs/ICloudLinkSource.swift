import Foundation

/// 轮询 iCloud 里的链接文件，提取新增 URL。
///
/// 与旧版 Python 一一对应的行为：四类自动发现、`(mtime, size)` 签名、
/// 读取死线（iCloud 占位符首次读取会触发云端下载）、读取失败不更新签名、
/// 逐级探测区分「权限拦截」与「目录还没建」。
///
/// 新增的一条（实测必需）：**所有 iCloud 文件系统调用都带死线**。
/// TCC 待授权时 `opendir`/`open`/`stat` 会在 syscall 层无限阻塞，
/// 不设死线会让引擎和界面一起卡死。
///
/// **多文件监听**：快捷指令容器与众妙分享扩展各写各的 `links.txt`，
/// 两个文件同时轮询、合并提取。`path`（主文件）供去重清单与 UI 使用，
/// 发现顺序里快捷指令容器仍排第一，保持旧行为。
public actor ICloudLinkSource {
    public struct Signature: Sendable, Equatable {
        public var mtimeNanoseconds: Int64
        public var size: Int64
    }

    public enum Status: Sendable, Equatable {
        case ok(path: String)
        case autoDiscovering(path: String)
        case notCreated(path: String)
        case permissionDenied(path: String)
        /// 调用超时，通常是在等系统授权。
        case permissionPending(path: String)
        case unreadable(path: String)
        case readTimedOut(path: String)

        public var displayText: String {
            switch self {
            case .ok(let path): "正常：\(path)"
            case .autoDiscovering(let path): "自动发现中：\(path)"
            case .notCreated(let path): "链接文件尚未创建：\(path)"
            case .permissionDenied(let path): "权限被拦截：\(path)"
            case .permissionPending(let path): "访问被系统挂起（可能在等授权）：\(path)"
            case .unreadable(let path): "无法读取：\(path)"
            case .readTimedOut(let path): "读取超时：\(path)"
            }
        }

        public var isHealthy: Bool {
            switch self {
            case .ok: true
            default: false
            }
        }

        /// 需要用户去系统设置授权的情况。
        public var needsAuthorization: Bool {
            switch self {
            case .permissionDenied, .permissionPending, .unreadable: true
            case .ok, .autoDiscovering, .notCreated, .readTimedOut: false
            }
        }
    }

    /// 正在监听的全部链接文件（自动发现模式下可能多个；配置了固定路径时只有一个）。
    public private(set) var paths: [String] = []
    public private(set) var lastStatus: Status

    private var configuredPath: String
    /// 自动发现的扫描根（测试可注入假目录；生产环境是真实 Mobile Documents）。
    private let discoveryRoot: String
    /// 每个文件各自的 `(mtime, size)` 签名；读取成功才提交。
    private var lastSignatures: [String: Signature] = [:]
    private var discoveryNeeded: Bool
    private var lastBroadAttempt: Date?
    private var lastNarrowAttempt: Date?
    /// 访问被挂起时退避到什么时候。避免每轮都往 syscall 里撞 30 秒。
    private var suspendedUntil: Date?

    static let readTimeout: TimeInterval = 30
    static let statTimeout: TimeInterval = 5
    static let broadCooldown: TimeInterval = 600
    /// 窄发现的定期刷新间隔：众妙分享扩展第一次分享时才创建文件，
    /// 只在「路径丢失」时发现会永远错过新容器。
    static let narrowCooldown: TimeInterval = 60
    static let suspendDuration: TimeInterval = 300

    public init(
        configuredPath: String,
        discoveryRoot: String = ICloudDiscovery.root
    ) {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespaces)
        self.configuredPath = trimmed
        self.discoveryRoot = discoveryRoot
        if trimmed.isEmpty {
            self.discoveryNeeded = true
            self.lastStatus = .autoDiscovering(path: ICloudDiscovery.placeholderPath)
        } else {
            self.paths = [AppIdentity.expand(trimmed)]
            self.discoveryNeeded = false
            self.lastStatus = .ok(path: AppIdentity.expand(trimmed))
        }
    }

    /// 配置热更新：必须与「上一次保存的值」比较，不能拿形参 trim 后跟形参原值比
    /// （后者恒相等，会让设置里的路径改动永远不生效）。
    public func reconfigure(configuredPath newPath: String) {
        let trimmed = newPath.trimmingCharacters(in: .whitespaces)
        guard trimmed != self.configuredPath else { return }
        self.configuredPath = trimmed
        if trimmed.isEmpty {
            paths = []
            discoveryNeeded = true
            lastStatus = .autoDiscovering(path: ICloudDiscovery.placeholderPath)
        } else {
            paths = [AppIdentity.expand(trimmed)]
            discoveryNeeded = false
            lastStatus = .ok(path: AppIdentity.expand(trimmed))
        }
        lastSignatures = [:]
        lastBroadAttempt = nil
        lastNarrowAttempt = nil
        suspendedUntil = nil
    }

    /// 主文件：去重清单、权限探测与 UI 展示都用它。
    /// 发现顺序里快捷指令容器优先，所以只用快捷指令链路时与旧行为一致。
    public var path: String {
        if let first = paths.first { return first }
        return configuredPath.isEmpty
            ? ICloudDiscovery.placeholderPath
            : AppIdentity.expand(configuredPath)
    }

    // MARK: - 采集

    public func collect() async -> [String] {
        // 上一次访问被系统挂起 → 退避期内直接跳过，别每轮都撞一次。
        if let until = suspendedUntil {
            guard Date() >= until else { return [] }
            suspendedUntil = nil
        }

        // 自动发现模式：初始、定期刷新、或有文件丢失时重新发现监听集合。
        if configuredPath.isEmpty {
            let due = discoveryNeeded
                || paths.isEmpty
                || lastNarrowAttempt.map({ Date().timeIntervalSince($0) >= Self.narrowCooldown }) ?? true
            if due {
                lastNarrowAttempt = Date()
                let found = await discover()
                if !found.isEmpty {
                    adopt(found)
                    discoveryNeeded = false
                } else if paths.isEmpty {
                    await diagnoseMissing()
                    return []
                }
                // 列不出目录但已有监听集合 → 保留旧集合，下轮再试。
            }
        } else if paths.isEmpty {
            paths = [AppIdentity.expand(configuredPath)]
        }

        if paths.isEmpty {
            await diagnoseMissing()
            return []
        }

        // 逐个 stat（带死线）；消失的从集合里摘掉，全部消失则回到发现/诊断。
        var missing: [String] = []
        var toRead: [(path: String, signature: Signature)] = []
        for watched in paths {
            switch await statGuarded(watched) {
            case .timedOut:
                suspend(reason: "访问链接文件超时（可能在等系统授权）")
                return []
            case .missing:
                missing.append(watched)
            case .ok(let signature):
                if lastSignatures[watched] != signature {
                    toRead.append((watched, signature))
                }
            }
        }
        if !missing.isEmpty {
            paths.removeAll { missing.contains($0) }
            for gone in missing { lastSignatures[gone] = nil }
            Log.info("链接文件暂时消失，已移出监听：\(missing.joined(separator: ", "))")
            if paths.isEmpty {
                if configuredPath.isEmpty {
                    discoveryNeeded = true
                    await diagnoseMissing()
                    return []
                }
                // 配置的文件没了：按旧行为回退一次自动发现，找不到就走诊断。
                let found = await discover()
                if !found.isEmpty {
                    adopt(found)
                } else {
                    await diagnoseMissing()
                    return []
                }
            }
        }

        if toRead.isEmpty {
            lastStatus = .ok(path: statusDisplayPath())
            return []
        }

        var collected: [String] = []
        var seen = Set<String>()
        var hitTimeout = false
        for item in toRead {
            switch await DeadlinedRead.text(at: item.path, timeout: Self.readTimeout) {
            case .success(let text):
                suspendedUntil = nil
                // 提交「读取前」的签名：若 iPhone 恰好在读取期间追加了一行，
                // 下一轮 stat 会看到变化并重新采集，不会把新行静默吞掉。
                // 拿不到读取前签名时该文件不提交，强制下一轮重读（DB 去重兜底）。
                lastSignatures[item.path] = item.signature
                for url in URLExtractor.extract(from: text) where seen.insert(url).inserted {
                    collected.append(url)
                }
            case .timeout:
                hitTimeout = true
                Log.warning("读取链接文件超时（\(Int(Self.readTimeout))s：\(item.path)）")
            case .failure(let message):
                Log.warning("读取链接文件失败：\(message)（\(item.path)）")
            }
        }
        if hitTimeout {
            suspend(reason: "读取链接文件超时（\(Int(Self.readTimeout))s）")
        } else {
            lastStatus = .ok(path: statusDisplayPath())
        }
        if !collected.isEmpty {
            Log.info("采集到 \(collected.count) 条链接（\(paths.count) 个文件）")
        }
        return collected
    }

    /// 一次超时就退避 5 分钟，并明确告诉 UI 需要去系统设置授权。
    private func suspend(reason: String) {
        suspendedUntil = Date().addingTimeInterval(Self.suspendDuration)
        lastStatus = .permissionPending(path: path)
        Log.warning("\(reason)；\(Int(Self.suspendDuration / 60)) 分钟后重试。路径：\(path)")
    }

    private func adopt(_ found: [String]) {
        if found != paths {
            Log.info(
                "监听链接文件变更：\(paths.isEmpty ? "（空）" : paths.joined(separator: ", "))"
                    + " → \(found.joined(separator: ", "))"
            )
            let foundSet = Set(found)
            lastSignatures = lastSignatures.filter { foundSet.contains($0.key) }
            paths = found
        }
        lastStatus = .ok(path: statusDisplayPath())
    }

    /// UI 展示用：多文件时在主路径后标注数量（`.ok` 的关联值只进 displayText）。
    private func statusDisplayPath() -> String {
        guard paths.count > 1 else { return path }
        return "\(path) 等 \(paths.count) 个文件"
    }

    // MARK: - 发现与诊断

    private func discover() async -> [String] {
        let narrow = await ICloudDiscovery.discoverNarrowAll(root: discoveryRoot)
        if !narrow.isEmpty { return narrow }
        let now = Date()
        if let last = lastBroadAttempt, now.timeIntervalSince(last) < Self.broadCooldown { return [] }
        lastBroadAttempt = now
        return await ICloudDiscovery.discoverBroadAll(root: discoveryRoot)
    }

    /// 逐级向上探测，区分「权限拦截 / 待授权」与「目录还没建」。
    /// 必须用 `opendir` 而不是 `stat`：stat 能成功不代表能列目录（TCC 拦的正是列举/读取）。
    public func diagnoseMissing() async {
        var probePath = path
        while true {
            switch await listGuarded(probePath) {
            case .timedOut:
                lastStatus = .permissionPending(path: probePath)
                Log.warning("探测目录超时（可能在等系统授权）：\(probePath)")
                return
            case .denied:
                lastStatus = .permissionDenied(path: probePath)
                Log.error("权限被拦截：无法访问 \(probePath)。请在系统设置「完全磁盘访问权限」中授权 \(AppIdentity.displayName).app。")
                return
            case .unreadable(let message):
                lastStatus = .unreadable(path: probePath)
                Log.warning("无法检查目录 \(probePath)：\(message)")
                return
            case .missing:
                let parent = (probePath as NSString).deletingLastPathComponent
                if parent == probePath {
                    lastStatus = .notCreated(path: path)
                    return
                }
                probePath = parent
            case .ok:
                lastStatus = .notCreated(path: path)
                Log.info("链接文件尚不存在：\(path)")
                return
            }
        }
    }

    // MARK: - 签名

    private enum StatOutcome {
        case ok(Signature)
        case missing
        case timedOut
    }

    private enum ListOutcome {
        case ok
        case missing
        case denied
        case unreadable(String)
        case timedOut
    }

    private struct RawStat: Sendable {
        var signature: Signature?
        var errno: Int32
    }

    private enum RawList: Sendable {
        case ok
        case missing
        case denied
        case unreadable(String)
    }

    private func statGuarded(_ path: String) async -> StatOutcome {
        let raw = await GuardedFS.value(timeout: Self.statTimeout) {
            var info = stat()
            if stat(path, &info) == 0 {
                return RawStat(
                    signature: Signature(
                        mtimeNanoseconds: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000
                            + Int64(info.st_mtimespec.tv_nsec),
                        size: Int64(info.st_size)
                    ),
                    errno: 0
                )
            }
            return RawStat(signature: nil, errno: errno)
        }
        guard let raw else { return .timedOut }
        guard let signature = raw.signature else { return .missing }
        return .ok(signature)
    }

    private func listGuarded(_ path: String) async -> ListOutcome {
        let raw = await GuardedFS.value(timeout: Self.statTimeout) {
            errno = 0
            guard let directory = opendir(path) else {
                switch errno {
                case ENOENT: return RawList.missing
                case EPERM, EACCES: return RawList.denied
                default: return RawList.unreadable(String(cString: strerror(errno)))
                }
            }
            closedir(directory)
            return RawList.ok
        }
        guard let raw else { return .timedOut }
        switch raw {
        case .ok: return .ok
        case .missing: return .missing
        case .denied: return .denied
        case .unreadable(let message): return .unreadable(message)
        }
    }

    public func signature() async -> Signature? {
        switch await statGuarded(path) {
        case .ok(let signature): signature
        default: nil
        }
    }

    /// 我们自己在文件上写过之后调用：清掉全部签名，让下一轮重新读。
    public func invalidateSignature() {
        lastSignatures = [:]
    }

    public var status: Status { lastStatus }
}
