import Foundation

/// 手动添加的结果明细：把「没识别到链接」「全部重复」「入队失败」区分开。
public struct ManualAddResult: Sendable, Equatable {
    public var parsed: Int
    public var added: Int
    public var duplicates: Int
    /// 本次真正插入的任务 id，用于「撤销本次添加」。
    public var addedIDs: [Int64]
    /// 请求仅音频、但站点不支持而降级为视频+音频的条数。
    public var audioDowngraded: Int
    public var failure: String?

    public init(
        parsed: Int = 0, added: Int = 0, duplicates: Int = 0,
        addedIDs: [Int64] = [], audioDowngraded: Int = 0, failure: String? = nil
    ) {
        self.parsed = parsed
        self.added = added
        self.duplicates = duplicates
        self.addedIDs = addedIDs
        self.audioDowngraded = audioDowngraded
        self.failure = failure
    }
}

/// 一次入队的汇总（重复数只用于 UI 反馈，引擎主循环只看 added）。
public struct EnqueueOutcome: Sendable, Equatable {
    public var added: Int
    public var duplicates: Int
    public var addedIDs: [Int64]
    /// 请求仅音频、但站点不支持而降级为视频+音频的条数。
    public var audioDowngraded: Int

    public init(
        added: Int = 0, duplicates: Int = 0, addedIDs: [Int64] = [], audioDowngraded: Int = 0
    ) {
        self.added = added
        self.duplicates = duplicates
        self.addedIDs = addedIDs
        self.audioDowngraded = audioDowngraded
    }
}

/// Downie 历史导入的明细。「文件内重复」与「任务库里已存在」分开报，
/// 用户才能知道某条没导进来是重复了还是本来就有任务。
public struct DownieImportResult: Sendable, Equatable {
    /// 解析出的记录条数（含重复）。
    public var scanned: Int
    /// 同一份文件里 URL 或去重键撞车的条数。
    public var duplicatesInFile: Int
    /// 任务库里已有相同去重键的条数（不论原任务是什么状态）。
    public var alreadyExists: Int
    public var imported: Int
    public var importedIDs: [Int64]
    public var failure: String?

    public init(
        scanned: Int = 0, duplicatesInFile: Int = 0, alreadyExists: Int = 0,
        imported: Int = 0, importedIDs: [Int64] = [], failure: String? = nil
    ) {
        self.scanned = scanned
        self.duplicatesInFile = duplicatesInFile
        self.alreadyExists = alreadyExists
        self.imported = imported
        self.importedIDs = importedIDs
        self.failure = failure
    }
}

/// 主编排器：轮询 → 去重入队 → 串行下载 → 容器规整 → 删链接 → 通知。
///
/// 串行下载是刻意的（与旧版一致）：并发下载既抢带宽，也更容易触发 B 站风控。
public actor Engine {
    public typealias SnapshotSink = @Sendable (EngineSnapshot) -> Void

    /// 终态落库失败时的补写队列。写失败绝不能被 try? 吞掉：任务会永久停在
    /// downloading（claim 只挑 pending、delete 拒删），只能靠重启恢复。
    private struct StateWrite: Sendable {
        var id: Int64
        var state: TaskState
        var outputs: [TaskOutput]
        var error: String?
        var backend: String?
        var title: String?
        var ownerName: String?
        var bvid: String?
    }

    private let store: TaskStore
    private let keyResolver = KeyResolver()
    private let clipboard = ClipboardMonitor()
    private var config: AppConfig
    private var linkSource: ICloudLinkSource
    private var biliClient: BiliClient
    private var notifier: any EngineNotifying
    private var subscriptionPoller: SubscriptionPoller?
    private var lastSubscriptionPoll: Date?

    private(set) var snapshot = EngineSnapshot()
    private var sink: SnapshotSink?
    private var loopTask: Task<Void, Never>?
    private var paused = false
    private var tickRequested = false
    private var currentHandle: ProcessHandle?
    private var logTail = LogTail()
    private var pendingStateWrites: [StateWrite] = []
    /// 快照里带多少条历史。默认 30 条够菜单栏用，队列页可逐步加载更多。
    private var recentLimit = 30

    /// 下载成功后待从 links.txt 清掉的 URL / canonical key。
    /// 保序：截断时不能随机丢掉还没清理的键。
    private var pendingPrune: [String] = []
    private var pruneFailures = 0
    private var nextPruneAllowedAt = Date.distantPast

    /// 跨设备去重同步。导入只在启动后第一轮做一次（幂等）；导出在新键入队时累积、轮末写回。
    private var didImportSyncedKeys = false
    private var pendingSyncKeys: Set<String> = []
    private var syncFailures = 0
    private var nextSyncAllowedAt = Date.distantPast

    /// - Parameter biliClient: 由 App 层注入，与订阅轮询器**共用同一个实例**。
    ///   两个独立实例时改 SESSDATA 只会更新引擎里的那个，订阅仍拿旧凭据被 412 风控。
    public init(
        store: TaskStore,
        config: AppConfig,
        notifier: any EngineNotifying = NoopNotifier(),
        subscriptionPoller: SubscriptionPoller? = nil,
        biliClient: BiliClient? = nil
    ) {
        self.store = store
        self.config = config
        self.notifier = notifier
        self.subscriptionPoller = subscriptionPoller
        self.linkSource = ICloudLinkSource(configuredPath: config.watchFile)
        self.biliClient = biliClient ?? BiliClient(sessdata: Self.resolveSessdata(config))
    }

    // MARK: - 配置

    public func updateConfig(_ newConfig: AppConfig) async {
        config = newConfig
        await linkSource.reconfigure(configuredPath: newConfig.watchFile)
        await biliClient.updateSessdata(Self.resolveSessdata(newConfig))
        await subscriptionPoller?.setNotifyEnabled(newConfig.notify)
        await subscriptionPoller?.setAudioOnly(
            newConfig.biliDL.audioOnly && newConfig.bilibiliBackend == .biliDL
        )
        // 间隔从 1 小时改成 5 秒不该再等满当前这一轮。
        tickRequested = true
    }

    public func setNotifier(_ notifier: any EngineNotifying) {
        self.notifier = notifier
    }

    public func setSnapshotSink(_ sink: SnapshotSink?) {
        self.sink = sink
        Task { await publish() }
    }

    public static func resolveSessdata(_ config: AppConfig) -> String? {
        AuthFile.resolveSessdata(
            override: config.sessdataOverride,
            path: config.biliDL.authFile,
            profile: config.biliDL.authProfile
        )
    }

    // MARK: - 生命周期

    public func start() {
        guard loopTask == nil else { return }
        paused = false
        snapshot.isRunning = true
        snapshot.isPaused = false
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
        // 立刻发布一次：不发布的话 UI 要等到第一轮跑完才知道引擎已运行。
        Task { await publish() }
        Log.info("引擎启动：轮询 \(max(5, config.pollInterval))s")
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
        currentHandle?.cancel()
        snapshot.isRunning = false
        Self.cleanupWorkDirectories()
        Task { await publish() }
        Log.info("引擎已停止")
    }

    /// 强退/终止时 process 的 defer 可能没跑到，work/task-* 会越攒越多。
    private static func cleanupWorkDirectories() {
        let fm = FileManager.default
        let root = AppIdentity.workDirectory
        for name in ((try? fm.contentsOfDirectory(atPath: root)) ?? []) where name.hasPrefix("task-") {
            try? fm.removeItem(atPath: (root as NSString).appendingPathComponent(name))
        }
    }

    public func pause() {
        paused = true
        snapshot.isPaused = true
        Task { await publish() }
        Log.info("引擎已暂停")
    }

    public func resume() {
        paused = false
        snapshot.isPaused = false
        tickRequested = true
        Task { await publish() }
        Log.info("引擎已继续")
    }

    /// 立刻跑一轮（睡眠唤醒、菜单「立即检查」、登录后补跑）。
    public func tickNow() {
        tickRequested = true
    }

    public func cancelCurrentDownload() {
        currentHandle?.cancel()
    }

    // MARK: - 主循环

    private func runLoop() async {
        while !Task.isCancelled {
            await runRound()
            let interval = max(5, config.pollInterval)
            let deadline = Date().addingTimeInterval(TimeInterval(interval))
            while Date() < deadline, !Task.isCancelled, !tickRequested {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            tickRequested = false
        }
    }

    private func runRound() async {
        await flushStateWrites()
        do {
            _ = try await ingestOnce()
            if !paused {
                _ = try await processOnce()
            }
            await flushPrune()
            await flushSync()
            if pendingStateWrites.isEmpty {
                snapshot.lastError = nil
            } else {
                snapshot.lastError = "有 \(pendingStateWrites.count) 个任务状态写入失败，正在重试"
            }
        } catch {
            snapshot.lastError = error.localizedDescription
            Log.error("主循环异常：\(error)")
        }
        snapshot.lastRoundAt = Date()
        await publish()
    }

    /// 手动触发一轮（不含睡眠）。
    public func runOnce() async {
        await runRound()
    }

    // MARK: - 采集

    @discardableResult
    private func ingestOnce() async throws -> Int {
        var added = 0
        let urls = await linkSource.collect()
        // collect() 已跑完自动发现，此刻 path 才是真实链接文件所在目录。
        // 必须在本轮 enqueue 之前把旧机的键导进来，否则空库会把残留行全当下单。
        await importSyncedKeysIfNeeded()
        let defaultMode = config.defaultMediaMode
        added += try await enqueue(urls: urls, source: .icloud, mediaMode: defaultMode).added

        if config.clipboardMonitor {
            let copied = clipboard.poll()
            if !copied.isEmpty {
                added += try await enqueue(urls: copied, source: .clipboard, mediaMode: defaultMode).added
            }
        }

        let status = await linkSource.status
        snapshot.linkStatusText = status.displayText
        snapshot.linkStatusHealthy = status.isHealthy

        added += await ingestSubscriptions()
        return added
    }

    private func enqueue(
        urls: [String],
        source: TaskSource,
        mediaMode: MediaMode = .video,
        subscriptionID: Int64? = nil,
        metadata: [String: BiliVideo] = [:]
    ) async throws -> EnqueueOutcome {
        guard !urls.isEmpty else { return EnqueueOutcome() }
        var known = try await store.knownKeys()
        var outcome = EnqueueOutcome()
        for url in urls {
            // 逐条判断这条链接能不能真的只下音频：B 站 + 内嵌引擎才行。
            // 不满足就在入队前降级，任务里存的 mode 与实际产物保持一致。
            let requestedAudio = mediaMode == .audio
            let effectiveMode: MediaMode = requestedAudio
                && URLExtractor.isBilibiliHost(url)
                && config.bilibiliBackend == .biliDL ? .audio : .video
            if requestedAudio && effectiveMode == .video { outcome.audioDowngraded += 1 }
            // t.bilibili.com 动态短链：先换成投稿 URL 再算去重键/bvid。
            // rawURL 仍存用户原始链接（links.txt 清理与展示都认它）；失败则退回原样，
            // 与 b23.tv 解析失败时「宁可多下一次也不丢链接」同一策略。
            var keySource = url
            if let dynamicID = CanonicalKey.dynamicID(in: url),
               let bv = try? await biliClient.dynamicVideoBVID(id: dynamicID) {
                keySource = "https://www.bilibili.com/video/\(bv)"
            }
            let canonicalKey = await keyResolver.key(for: keySource)
            let key = CanonicalKey.audioOnlyKey(
                canonicalKey, url: url, audioOnly: effectiveMode == .audio
            )
            guard !known.contains(key) else {
                outcome.duplicates += 1
                continue
            }
            let video = metadata[canonicalKey]
            let newTask = NewTask(
                rawURL: url,
                taskKey: key,
                source: source,
                subscriptionID: subscriptionID,
                // bvid 只能是纯 BV/av 号；localKey 会带分 P 后缀，不能喂给 API。
                bvid: video?.bvid ?? CanonicalKey.videoID(in: keySource),
                title: video?.title,
                pubdate: video?.created,
                mediaMode: effectiveMode
            )
            if let id = try await store.add(newTask) {
                known.insert(key)
                outcome.added += 1
                outcome.addedIDs.append(id)
                if config.dedupSync { pendingSyncKeys.insert(key) }
                Log.info("新链接入队：\(url)（键 \(key)，来源 \(source.displayName)）")
                if config.notify {
                    await notifier.taskAdded(title: video?.title ?? key, url: url)
                }
            } else {
                outcome.duplicates += 1
            }
        }
        return outcome
    }

    /// App 内手动添加：粘贴一整段分享文案也认。
    /// 返回明细而不是一个 Int —— 0 可能是「没识别到」「全部重复」或「写库失败」。
    /// - Parameter mediaMode: 本次选择的下载内容；非 B 站链接会降级为视频+音频。
    @discardableResult
    public func addManual(text: String, mediaMode: MediaMode = .video) async -> ManualAddResult {
        await add(text: text, source: .manual, mediaMode: mediaMode)
    }

    @discardableResult
    public func addShared(text: String, mediaMode: MediaMode = .video) async -> ManualAddResult {
        await add(text: text, source: .share, mediaMode: mediaMode)
    }

    private func add(text: String, source: TaskSource, mediaMode: MediaMode) async -> ManualAddResult {
        let urls = URLExtractor.extract(from: text)
        guard !urls.isEmpty else { return ManualAddResult() }
        do {
            let outcome = try await enqueue(urls: urls, source: source, mediaMode: mediaMode)
            await publish()
            return ManualAddResult(
                parsed: urls.count, added: outcome.added, duplicates: outcome.duplicates,
                addedIDs: outcome.addedIDs
            )
        } catch {
            Log.error("\(source.displayName)添加入队失败：\(error)")
            return ManualAddResult(parsed: urls.count, failure: error.localizedDescription)
        }
    }

    /// 撤销一次手动批量添加。已经开始下载的任务不会被抽走。
    /// - Returns: 实际撤销的条数。
    @discardableResult
    public func undoManual(taskIDs: [Int64]) async -> Int {
        guard !taskIDs.isEmpty else { return 0 }
        do {
            let removed = try await store.deletePending(ids: taskIDs)
            await publish()
            return removed
        } catch {
            Log.error("撤销添加失败：\(error)")
            snapshot.lastError = "撤销添加失败：\(error.localizedDescription)"
            await publish()
            return 0
        }
    }

    /// 导入 Downie 的**下载记录**：登记为「已完成」的归档任务，不触发下载、不删 links.txt、
    /// 不发新增通知。目的是让去重键覆盖「Downie 里已经下过的内容」，并让队列里有统一历史。
    /// 需要重新下载时，用户在队列里对这条点「重新下载」（走既有 requeue 流程）。
    @discardableResult
    public func importDownieRecords(_ records: [DownieHistoryRecord]) async -> DownieImportResult {
        guard !records.isEmpty else { return DownieImportResult() }
        var result = DownieImportResult(scanned: records.count)
        do {
            // 导入前就存在的键 = 「对应下载任务已存在」；本次导入自己插入的键 = 「文件内重复」。
            // 两者都是跳过，但报给用户的口径必须分开，否则用户会以为库里本来就有这些任务。
            let preexisting = try await store.knownKeys()
            var insertedKeys = Set<String>()
            var seenURLs = Set<String>()
            for record in records {
                guard seenURLs.insert(record.url).inserted else {
                    result.duplicatesInFile += 1
                    continue
                }
                let key = await keyResolver.key(for: record.url)
                guard !preexisting.contains(key) else {
                    result.alreadyExists += 1
                    continue
                }
                guard insertedKeys.insert(key).inserted else {
                    result.duplicatesInFile += 1
                    continue
                }
                let newTask = NewTask(
                    rawURL: record.url,
                    taskKey: key,
                    source: .downieImport,
                    // bvid 只能是纯 BV/av 号；localKey 会带分 P 后缀，不能喂给 API。
                    bvid: CanonicalKey.videoID(in: record.url),
                    title: record.title
                )
                if let id = try await store.addArchived(
                    newTask, backend: "downie", title: record.title
                ) {
                    result.imported += 1
                    result.importedIDs.append(id)
                } else {
                    // 并发写入下 key 被别的入口抢先占了，按「已存在」计，并释放本次占位。
                    insertedKeys.remove(key)
                    result.alreadyExists += 1
                }
            }
            Log.info(
                "导入 Downie 记录：新增 \(result.imported) 条，文件内重复 \(result.duplicatesInFile) 条，"
                    + "已有任务 \(result.alreadyExists) 条"
            )
            await publish()
            return result
        } catch {
            Log.error("导入 Downie 记录失败：\(error)")
            result.failure = error.localizedDescription
            return result
        }
    }

    /// 撤销一次导入。只删本次新增的、来源为 `.downieImport` 的归档记录。
    @discardableResult
    public func undoImport(taskIDs: [Int64]) async -> Int {
        guard !taskIDs.isEmpty else { return 0 }
        do {
            let removed = try await store.deleteImported(ids: taskIDs)
            await publish()
            return removed
        } catch {
            Log.error("撤销导入失败：\(error)")
            snapshot.lastError = "撤销导入失败：\(error.localizedDescription)"
            await publish()
            return 0
        }
    }

    // MARK: - 下载

    private func processOnce() async throws -> Int {
        var completed = 0
        // 按「处理次数」限流而不是成功次数：失败任务会被放回 pending，
        // 用成功数计数会导致同一条在一轮里被反复 claim。
        let limit = max(1, config.maxTasksPerRound)
        var processed = 0
        while !paused, !Task.isCancelled, processed < limit {
            let claimed = try await store.claim(limit: 1)
            guard let task = claimed.first else { break }
            processed += 1
            if await process(task: task) { completed += 1 }
        }
        return completed
    }

    /// - Returns: 是否下载成功。
    private func process(task: DownloadTask) async -> Bool {
        let workDir = (AppIdentity.workDirectory as NSString).appendingPathComponent("task-\(task.id)")
        try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: workDir) }

        // 尽力取标题/UP 主：旧版 title 永远是空的，这里补上。
        var title = task.title
        var ownerName = task.ownerName
        var bvid = task.bvid
        // b23.tv 短链的 rawURL 里没有 BV，但入队解析出的 task_key 通常已经是 BV。
        let candidate = bvid
            ?? CanonicalKey.videoID(in: task.taskKey)
            ?? CanonicalKey.videoID(in: task.rawURL)
        if let candidate, candidate.hasPrefix("BV") {
            if let detail = try? await biliClient.view(bvid: candidate) {
                title = detail.title
                ownerName = detail.ownerName
                bvid = detail.bvid
                try? await store.setMetadata(
                    id: task.id, bvid: detail.bvid, title: detail.title,
                    ownerName: detail.ownerName, ownerMid: detail.ownerMid,
                    duration: detail.duration, pageCount: detail.pages.count
                )
            }
        }

        let display = title ?? bvid ?? task.rawURL
        logTail.clear()
        snapshot.currentTaskID = task.id
        snapshot.currentText = display
        await publish()

        let handle = ProcessHandle()
        currentHandle = handle
        let backend = makeBackend(for: task.rawURL, mediaMode: task.mediaMode)
        Log.info("开始下载 [\(task.attempts)/3] \(display)（\(backend.name)）")

        // 闭包在后台私有队列上被调用，不能直接碰 actor 状态；LogTail/ProgressBox 自带锁。
        let tail = logTail
        let progressBox = ProgressBox()
        snapshot.currentProgress = nil

        // 下载期间 runLoop 被 processTask 阻塞，快照不会自己刷新，
        // 所以这里起一个轻量 ticker 只推进度（不查库），让 UI 有实时百分比。
        let ticker = Task { [progressBox] in
            while !Task.isCancelled {
                self.snapshot.currentProgress = progressBox.latest
                self.publishProgress()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer {
            ticker.cancel()
            snapshot.currentProgress = nil
        }

        let result = await backend.download(
            url: task.rawURL, workDir: workDir, handle: handle,
            onLine: { line in tail.append(line) },
            onProgress: { progress in progressBox.update(progress) }
        )

        currentHandle = nil
        snapshot.currentTaskID = nil
        snapshot.currentText = nil

        // 引擎下载时会解析出标题 / UP 主 / BV，回填后队列才能显示视频名而不是短链。
        if let resolved = result.resolvedTitle, !resolved.isEmpty { title = resolved }
        if let resolved = result.resolvedOwnerName, !resolved.isEmpty { ownerName = resolved }
        if let resolved = result.resolvedBVID, !resolved.isEmpty { bvid = resolved }

        if result.cancelled {
            // 取消是终态：放回 pending 会让 processOnce 立刻重新 claim，等于「点了取消马上重下」。
            _ = await commit(StateWrite(
                id: task.id, state: .cancelled, outputs: [], error: "已取消",
                backend: backend.name, title: title, ownerName: ownerName, bvid: bvid
            ))
            Log.warning("下载已取消：\(display)")
            await publish()
            return false
        }

        if result.success {
            // Downie 只能确认「已交给它」，落 .sent 等用户确认；不算已完成，也不删链接。
            let state: TaskState = result.handedOff ? .sent : .done
            guard await commit(StateWrite(
                id: task.id, state: state, outputs: result.outputs, error: nil,
                backend: backend.name, title: title, ownerName: ownerName, bvid: bvid
            )) else {
                // 状态没写成，绝不能先删 links.txt 或广播成功通知。
                await publish()
                return false
            }
            if result.handedOff {
                Log.info("已交给 Downie，等待用户确认完成：\(display)")
            } else {
                // 只有「确实来自 links.txt + 后端确认了产出文件」才删行。
                // 手动/剪贴板/订阅任务的 URL 不在文件里；liuying-engine 零产出也没证明下载成功。
                if task.source == .icloud, result.safeToPrune {
                    markPrune(task.rawURL, task.taskKey)
                }
                snapshot.libraryRevision += 1
                Log.success("下载完成：\(display)（\(result.outputs.count) 个文件）")
                if config.notify {
                    await notifier.taskFinished(title: display, outputPaths: result.outputs.map(\.path))
                }
            }
            await publish()
            return true
        }

        let error = result.errorMessage ?? "未知错误"
        if task.attempts >= 3 {
            _ = await commit(StateWrite(
                id: task.id, state: .failed, outputs: [], error: error,
                backend: backend.name, title: title, ownerName: ownerName, bvid: bvid
            ))
            Log.error("下载失败（已放弃）：\(display) — \(error)")
            if config.notify {
                await notifier.taskFailed(title: display, error: error)
            }
        } else {
            do {
                try await store.retryLater(id: task.id, error: error, attempt: task.attempts)
                Log.error("下载失败（将退避重试）：\(display) — \(error)")
            } catch {
                // 连「放回 pending」都写失败，任务会永久停在 downloading；明确标失败让用户能重投。
                Log.error("重试状态写入失败：\(error)")
                _ = await commit(StateWrite(
                    id: task.id, state: .failed, outputs: [], error: "重试状态写入失败：\(error)",
                    backend: backend.name, title: title, ownerName: ownerName, bvid: bvid
                ))
            }
        }
        await publish()
        return false
    }

    /// 终态落库：失败不吞，排进补写队列，直到写成功为止。
    private func commit(_ write: StateWrite) async -> Bool {
        do {
            try await store.finish(
                id: write.id, state: write.state, outputs: write.outputs, error: write.error,
                backend: write.backend, title: write.title, ownerName: write.ownerName, bvid: write.bvid
            )
            return true
        } catch {
            Log.error("任务 \(write.id) 状态写入失败：\(error)")
            snapshot.lastError = "任务状态写入失败：\(error)，下一轮会重试"
            pendingStateWrites.append(write)
            return false
        }
    }

    private func flushStateWrites() async {
        guard !pendingStateWrites.isEmpty else { return }
        var remaining: [StateWrite] = []
        for write in pendingStateWrites {
            do {
                try await store.finish(
                    id: write.id, state: write.state, outputs: write.outputs, error: write.error,
                    backend: write.backend, title: write.title, ownerName: write.ownerName, bvid: write.bvid
                )
                if write.state == .done || write.state == .sent { snapshot.libraryRevision += 1 }
            } catch {
                remaining.append(write)
            }
        }
        pendingStateWrites = remaining
        if remaining.isEmpty {
            Log.info("任务状态补写完成")
        } else {
            Log.warning("仍有 \(remaining.count) 个任务状态写入失败，继续重试")
        }
    }

    private func makeBackend(for url: String, mediaMode: MediaMode) -> any DownloadBackend {
        let downloadDir = AppIdentity.expand(config.downloadDir)
        try? FileManager.default.createDirectory(atPath: downloadDir, withIntermediateDirectories: true)
        switch config.backend(for: url) {
        case .biliDL:
            return BiliDlBackend(
                config: config.biliDL, downloadDir: downloadDir,
                timeout: TimeInterval(Self.effectiveTimeout(config)),
                mediaMode: mediaMode
            )
        case .downie:
            return DownieBackend(config: config.downie, downloadDir: downloadDir)
        }
    }

    /// 设置优先，但保留旧版的环境变量覆盖（`BILI_WATCHER_TIMEOUT`）。
    static func effectiveTimeout(_ config: AppConfig) -> Int {
        if let raw = ProcessInfo.processInfo.environment["BILI_WATCHER_TIMEOUT"], let value = Int(raw), value > 0 {
            return value
        }
        return config.biliDLTimeout
    }

    // MARK: - 删链接

    /// 记录待清理的键；保序插入，超限时截断最旧的一段而不是随机丢键。
    private func markPrune(_ rawURL: String, _ taskKey: String) {
        for value in [rawURL, taskKey] where !pendingPrune.contains(value) {
            pendingPrune.append(value)
        }
        if pendingPrune.count > 500 {
            pendingPrune = Array(pendingPrune.suffix(300))
        }
    }

    private func flushPrune() async {
        guard !pendingPrune.isEmpty else {
            snapshot.pendingPruneCount = 0
            await publish()
            return
        }
        snapshot.pendingPruneCount = pendingPrune.count
        guard Date() >= nextPruneAllowedAt else { return }

        // 多文件监听：已消费的链接可能落在任意一个 links.txt 里，逐个清理。
        // 消失的文件跳过（没东西可删）；只有「存在且清理失败」才算失败。
        let watched = await linkSource.paths
        let existing = watched.filter { FileManager.default.fileExists(atPath: $0) }
        var appliedAny = false
        var firstFailure: String?
        for path in existing {
            let result = await LinkFilePruner.apply(
                path: path,
                consumed: Set(pendingPrune),
                backupDirectory: AppIdentity.backupsDirectory
            )
            if result.applied {
                appliedAny = true
            } else if !result.nothingMatched, firstFailure == nil {
                firstFailure = result.reason
            }
        }
        if firstFailure == nil {
            // 「文件里本来就没有这些链接」不是失败：清掉待清理键，避免菜单栏常驻报错
            // 并连续 3 次后退避 5 分钟，把真正的清理也一起拖住。
            pendingPrune.removeAll()
            pruneFailures = 0
            snapshot.pruneFailure = nil
            if appliedAny {
                await linkSource.invalidateSignature()
            }
        } else {
            snapshot.pruneFailure = firstFailure
            pruneFailures += 1
            Log.debug("链接清理未执行：\(firstFailure ?? "未知原因")")
            if pruneFailures >= 3 {
                nextPruneAllowedAt = Date().addingTimeInterval(300)
                pruneFailures = 0
                Log.warning("链接清理连续失败，退避 5 分钟")
            }
        }
        await publish()
    }

    // MARK: - 跨设备去重同步

    /// 启动后只导入一次清单。清单读失败不置位，下一轮重试；「文件不存在」是正常的新用户态，
    /// 置位跳过，避免每轮 stat。幂等：重复导入同一个键会被 store 跳过。
    private func importSyncedKeysIfNeeded() async {
        guard config.dedupSync, !didImportSyncedKeys else { return }
        // 路径还没自动发现成功时别用占位路径乱读，等下一轮 collect 拿到真实目录。
        guard (await linkSource.status).isHealthy else { return }

        let path = KnownKeySync.manifestPath(forLinkFile: await linkSource.path)
        let result = await KnownKeySync.read(path: path)
        switch result {
        case .keys(let keys):
            didImportSyncedKeys = true
            do {
                let added = try await store.importKnownKeys(keys)
                snapshot.syncedKeyCount = try await store.syncedKeyCount()
                let text = keys.isEmpty
                    ? "跨设备去重清单为空"
                    : "已导入跨设备去重清单：\(keys.count) 个键（新增 \(added)）"
                snapshot.syncStatusText = text
                Log.info(text)
            } catch {
                snapshot.syncStatusText = "导入去重清单失败：\(error.localizedDescription)"
                Log.warning(snapshot.syncStatusText ?? "")
            }
        case .missing:
            didImportSyncedKeys = true
            snapshot.syncStatusText = "跨设备去重清单尚未建立"
            Log.info("跨设备去重清单不存在，跳过导入：\(path)")
        case .failed(let message):
            // 不置位，下一轮重试；不标红 entire round，只更新同步状态文案。
            snapshot.syncStatusText = "读取去重清单失败，将重试：\(message)"
            Log.warning(snapshot.syncStatusText ?? "")
        }
    }

    /// 轮末把累积的新键写回清单（并集合并，不动文件里已有的键）。
    private func flushSync() async {
        guard config.dedupSync, !pendingSyncKeys.isEmpty else { return }
        guard Date() >= nextSyncAllowedAt else { return }
        guard (await linkSource.status).isHealthy else { return }

        let keys = pendingSyncKeys
        let path = KnownKeySync.manifestPath(forLinkFile: await linkSource.path)
        let result = await KnownKeySync.addKeys(keys, to: path)
        switch result {
        case .written(let count):
            // 只清掉本次成功写出的键：失败期间新入队的键要留着下轮重试。
            pendingSyncKeys.subtract(keys)
            syncFailures = 0
            snapshot.syncedKeyCount = (try? await store.syncedKeyCount()) ?? 0
            snapshot.syncStatusText = "去重清单已更新：共 \(count) 个键"
        case .failed(let message):
            snapshot.syncStatusText = "写入去重清单失败：\(message)"
            syncFailures += 1
            if syncFailures >= 3 {
                nextSyncAllowedAt = Date().addingTimeInterval(300)
                syncFailures = 0
                Log.warning("去重清单写入连续失败，退避 5 分钟")
            }
        }
    }

    /// 设置页手动触发：把当前全部去重键导出到清单（覆盖式并集，不丢文件里已有的键）。
    public func exportSyncedKeysNow() async -> KnownKeySync.ActionResult {
        guard (await linkSource.status).isHealthy else {
            return KnownKeySync.ActionResult(
                ok: false, count: 0, message: "链接文件路径不可用，请检查 iCloud 访问"
            )
        }
        let keys = (try? await store.knownKeys()) ?? []
        guard !keys.isEmpty else {
            return KnownKeySync.ActionResult(ok: false, count: 0, message: "当前没有可导出的去重键")
        }
        let path = KnownKeySync.manifestPath(forLinkFile: await linkSource.path)
        let result = await KnownKeySync.addKeys(keys, to: path)
        switch result {
        case .written(let count):
            pendingSyncKeys.removeAll()
            snapshot.syncedKeyCount = (try? await store.syncedKeyCount()) ?? 0
            snapshot.syncStatusText = "去重清单已更新：共 \(count) 个键"
            await publish()
            return KnownKeySync.ActionResult(ok: true, count: count, message: snapshot.syncStatusText ?? "")
        case .failed(let message):
            snapshot.syncStatusText = "导出失败：\(message)"
            await publish()
            return KnownKeySync.ActionResult(ok: false, count: 0, message: message)
        }
    }

    /// 设置页手动触发：从清单重新导入一次（幂等）。
    @discardableResult
    public func importSyncedKeysNow() async -> KnownKeySync.ActionResult {
        guard (await linkSource.status).isHealthy else {
            return KnownKeySync.ActionResult(
                ok: false, count: 0, message: "链接文件路径不可用，请检查 iCloud 访问"
            )
        }
        let path = KnownKeySync.manifestPath(forLinkFile: await linkSource.path)
        let result = await KnownKeySync.read(path: path)
        switch result {
        case .keys(let keys):
            do {
                let added = try await store.importKnownKeys(keys)
                didImportSyncedKeys = true
                snapshot.syncedKeyCount = try await store.syncedKeyCount()
                snapshot.syncStatusText = "导入完成：清单 \(keys.count) 个键，新增 \(added)"
                await publish()
                return KnownKeySync.ActionResult(ok: true, count: added, message: snapshot.syncStatusText ?? "")
            } catch {
                let message = "导入失败：\(error.localizedDescription)"
                snapshot.syncStatusText = message
                await publish()
                return KnownKeySync.ActionResult(ok: false, count: 0, message: message)
            }
        case .missing:
            let message = "找不到去重清单文件"
            snapshot.syncStatusText = message
            await publish()
            return KnownKeySync.ActionResult(ok: false, count: 0, message: message)
        case .failed(let message):
            snapshot.syncStatusText = "读取失败：\(message)"
            await publish()
            return KnownKeySync.ActionResult(ok: false, count: 0, message: message)
        }
    }

    /// 设置页显示清单真实路径与当前统计。
    public func syncInfo() async -> (path: String, syncedCount: Int, knownCount: Int) {
        let path = KnownKeySync.manifestPath(forLinkFile: await linkSource.path)
        let synced = (try? await store.syncedKeyCount()) ?? 0
        let known = (try? await store.knownKeys().count) ?? 0
        return (path, synced, known)
    }

    // MARK: - 队列操作

    public func retry(taskID: Int64) async {
        try? await store.requeue(id: taskID)
        tickRequested = true
        await publish()
    }

    /// 用另一种下载模式新建一条任务。原任务原样保留（含去重键与已产出文件），
    /// 新任务走 `#audio` 后缀键，因此视频版与音频版可以共存、互不挤掉。
    /// - Returns: 新增的任务 id；同模式、站点不支持或已存在时返回 nil。
    @discardableResult
    public func downloadAgain(taskID: Int64, mediaMode: MediaMode) async -> Int64? {
        guard let source = try? await store.task(id: taskID), source.mediaMode != mediaMode else {
            return nil
        }
        let effectiveMode: MediaMode = mediaMode == .audio
            && URLExtractor.isBilibiliHost(source.rawURL)
            && config.bilibiliBackend == .biliDL ? .audio : .video
        guard effectiveMode == mediaMode else { return nil }

        let canonicalKey = await keyResolver.key(for: source.rawURL)
        let key = CanonicalKey.audioOnlyKey(
            canonicalKey, url: source.rawURL, audioOnly: effectiveMode == .audio
        )
        // 新任务标记为手动：它是用户从队列里主动发起的，不该再去删 links.txt 里
        // 那条已被原任务消费过的链接（否则视频版还在队列时链接就被清掉了）。
        let newTask = NewTask(
            rawURL: source.rawURL,
            taskKey: key,
            source: .manual,
            subscriptionID: nil,
            bvid: source.bvid,
            title: source.title,
            ownerName: source.ownerName,
            ownerMid: source.ownerMid,
            pubdate: source.pubdate,
            duration: source.duration,
            pageCount: source.pageCount,
            mediaMode: effectiveMode
        )
        guard let id = try? await store.add(newTask) else { return nil }
        if config.dedupSync { pendingSyncKeys.insert(key) }
        Log.info("切换下载模式，新建任务 \(id)：\(source.displayTitle) → \(effectiveMode.displayName)")
        tickRequested = true
        await publish()
        return id
    }

    /// Downie 任务：用户确认文件确实下载完后，sent → done。
    /// 确认之前不删 links.txt，也不计入已完成；确认后视频库会自动刷新。
    public func confirm(taskID: Int64) async {
        guard let task = try? await store.task(id: taskID) else { return }
        guard await commit(StateWrite(
            id: taskID, state: .done, outputs: task.outputs, error: nil,
            backend: task.backend, title: task.title, ownerName: task.ownerName, bvid: task.bvid
        )) else {
            await publish()
            return
        }
        if task.source == .icloud { markPrune(task.rawURL, task.taskKey) }
        snapshot.libraryRevision += 1
        tickRequested = true
        Log.info("已确认完成：\(task.displayTitle)")
        if config.notify {
            await notifier.taskFinished(title: task.displayTitle, outputPaths: task.outputs.map(\.path))
        }
        await publish()
    }

    public func remove(taskID: Int64) async {
        try? await store.delete(id: taskID)
        await publish()
    }

    public func refreshLinkStatus() async {
        // collect() 会提交文件签名，返回值绝不能丢：启动时这个方法与主循环并行跑，
        // 旧实现把采到的链接直接扔掉，签名却已更新 → 那些链接再也不会被采集。
        let urls = await linkSource.collect()
        // 这个方法在启动时与主循环并行跑，可能先于首轮 ingest 完成。
        // 若不在入队前导入清单，空库会把 links.txt 的残留行全当下单（正是换机的 bug）。
        // importSyncedKeysIfNeeded 有一次性幂等门控，两个入口重复调用安全。
        await importSyncedKeysIfNeeded()
        if !urls.isEmpty {
            do {
                _ = try await enqueue(urls: urls, source: .icloud)
            } catch {
                Log.error("刷新链接状态时入队失败：\(error)")
            }
        }
        let status = await linkSource.status
        snapshot.linkStatusText = status.displayText
        snapshot.linkStatusHealthy = status.isHealthy
        await publish()
    }

    public func linkFilePath() async -> String {
        await linkSource.path
    }

    // MARK: - 快照

    public func refreshSnapshot() async {
        await publish()
    }

    /// 队列页「加载更多历史」：抬高快照上限，让旧任务／旧失败也可管理。
    public func showMoreHistory() async {
        recentLimit = min(recentLimit + 50, 1_000)
        await publish()
    }

    /// 只推进度、不查库：下载期间约 500ms 调一次，不能每次都跑 stats/recent。
    private func publishProgress() {
        var next = snapshot
        next.isPaused = paused
        next.syncEnabled = config.dedupSync
        next.pendingPruneCount = pendingPrune.count
        next.currentLog = logTail.snapshot
        sink?(next)
    }

    private func publish() async {
        // 查库结果必须缓存回 snapshot：下载期间进度 ticker 每 500ms 只调
        // publishProgress()，而它是从 snapshot 拷贝投影的。stats/recent 不在这里
        // 缓存的话，每次进度发布都会把队列数据抹成空，UI 在「有任务」和
        // 「队列为空」之间来回闪（实机复现：队列页与左下角状态约 0.5s/1s 交替）。
        if let stats = try? await store.stats() { snapshot.stats = stats }
        // 多查一条判断是否还有更旧记录，避免「刚好取满」被误判成还有更多。
        if let recent = try? await store.recent(limit: recentLimit + 1) {
            snapshot.recentTruncated = recent.count > recentLimit
            snapshot.recent = Array(recent.prefix(recentLimit))
        }
        snapshot.recentLimit = recentLimit

        var next = snapshot
        next.isPaused = paused
        next.syncEnabled = config.dedupSync
        next.pendingPruneCount = pendingPrune.count
        next.currentLog = logTail.snapshot
        // 只把上面两个查库字段合并回了 snapshot，绝不能把整个 next 写回：
        // publish 会在 store.stats()/recent() 上挂起，期间 start()、runRound()、
        // finish() 等会直接改 snapshot（isRunning / lastRoundAt / libraryRevision…）；
        // 写回旧拷贝会把这些改动全部抹掉（实机表现为引擎明明在轮询，菜单却显示「引擎未运行」）。
        sink?(next)
    }

    // MARK: - 订阅

    /// 订阅轮询有自己的间隔（默认 30 分钟），不跟着 15s 的链接轮询跑。
    private func ingestSubscriptions() async -> Int {
        guard let subscriptionPoller else { return 0 }
        let interval = TimeInterval(max(60, config.subscriptionInterval))
        if let last = lastSubscriptionPoll, Date().timeIntervalSince(last) < interval {
            return 0
        }
        lastSubscriptionPoll = Date()
        return await subscriptionPoller.pollAll()
    }
}