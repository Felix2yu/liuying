import AppKit
import LiuYingCore
import SwiftUI

/// 高级：日志/数据目录、SESSDATA、一次性清理链接文件、站点登录（cookies）。
struct AdvancedPane: View {
    @Environment(AppEnvironment.self) private var env

    @State private var siteAuths: [SiteAuth] = []

    @State private var prunePreview: LinkFilePruner.Preview?
    @State private var pruneMessage: String?
    @State private var showPruneConfirm = false

    @State private var showResetConfirm = false
    @State private var resetMessage: String?
    @State private var pruning = false

    @State private var syncMessage: String?
    @State private var syncInfo: (path: String, synced: Int, known: Int)?
    @State private var syncing = false

    var body: some View {
        Form {
            Section("诊断") {
                HStack(spacing: 8) {
                    Button("查看日志") {
                        NSWorkspace.shared.selectFile(Log.logFilePath, inFileViewerRootedAtPath: "")
                    }
                    Button("打开数据目录") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: AppIdentity.supportDirectory))
                    }
                    Button("打开备份") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: AppIdentity.backupsDirectory))
                    }
                }
                .controlSize(.regular)
            }

            Section("登录态") {
                LabeledSecureField(
                    title: "手动覆盖 SESSDATA",
                    placeholder: "留空则读 auth.toml",
                    text: bind(env, \.sessdataOverride),
                    hint: sessdataHint,
                    hintColor: .orange
                )
                let resolved = AuthFile.resolveSessdata(
                    override: env.configStore.config.sessdataOverride,
                    path: env.configStore.config.biliDL.authFile,
                    profile: env.configStore.config.biliDL.authProfile
                )
                Label(
                    resolved == nil ? "当前没有可用的 SESSDATA：订阅追更会被风控" : "已就绪（不显示内容）",
                    systemImage: resolved == nil ? "exclamationmark.triangle" : "checkmark.circle"
                )
                .font(AppFont.hint)
                .foregroundStyle(resolved == nil ? Color.red : Color.secondary)
            }

            Section("站点登录（cookies）") {
                Text("X、小红书、抖音等站点的登录态通过环境变量注入引擎，引擎按站点读取对应 cookie（如 X_AUTH_TOKEN / X_CT0 / XHS_WEB_SESSION / XHS_A1）；也可以直接在 auth.toml 里按站点 profile 配 cookie。这里填环境变量更直接，改完立即生效；B 站的登录态走「登录态」一节。")
                    .font(AppFont.hint)
                    .foregroundStyle(.secondary)
                Button("添加站点凭据…", role: .destructive) { addSiteAuth() }
                ForEach(siteAuths, id: \.id) { entry in
                    @State var envName = entry.envName
                    @State var envValue = entry.envValue
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.site.isEmpty ? "未配置" : siteLabel(entry.site))
                            .font(.system(size: 13.5, weight: .semibold))
                        HStack(spacing: 8) {
                            LabeledTextField(
                                title: "环境变量名",
                                placeholder: "如 X_AUTH_TOKEN",
                                text: $envName,
                                onSubmit: { commitSiteAuthEntry(entry: entry, envName: envName, envValue: envValue) }
                            )
                            LabeledTextField(
                                title: "值",
                                placeholder: "填 cookie 值",
                                text: $envValue,
                                onSubmit: { commitSiteAuthEntry(entry: entry, envName: envName, envValue: envValue) }
                            )
                        }
                        Button("移除", role: .destructive) {
                            siteAuths.removeAll { $0 == entry }
                            env.configStore.update { $0.biliDL.siteAuths = siteAuths }
                            Task { await env.pushConfigToEngine() }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.16))
                    )
                }
            }

            Section("链接文件清理") {
                Text("下载成功后会自动把已消费的链接从 links.txt 里删掉。这里是一次性清理：用旧版已完成记录清一遍，其余行逐字节保持不变。")
                    .font(AppFont.hint)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(pruning ? "处理中…" : "预览并清理…") { preparePrune() }
                        .controlSize(.regular)
                        .disabled(pruning)
                    if pruning {
                        ProgressView().controlSize(.regular)
                    }
                }
                if let pruneMessage {
                    Text(pruneMessage).font(AppFont.hint).foregroundStyle(.secondary)
                }
            }

            Section("跨设备去重同步") {
                Toggle("换机时避免重复下载已下过的视频", isOn: bind(env, \.dedupSync))
                Text("开启后，已入队链接的去重键会写进 links.txt 同目录的清单，随 iCloud 同步；新机启动先导入清单，再把 links.txt 里的剩余链接入队，因此不会把旧视频全部重下一遍。")
                    .font(AppFont.hint)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(syncing ? "处理中…" : "从清单导入") { runSync(export: false) }
                        .controlSize(.regular)
                        .disabled(syncing)
                    Button(syncing ? "处理中…" : "导出到清单") { runSync(export: true) }
                        .controlSize(.regular)
                        .disabled(syncing)
                    if syncing { ProgressView().controlSize(.regular) }
                }
                if let syncInfo {
                    Text("清单：\(syncInfo.path)")
                        .font(AppFont.hint)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("已导入 \(syncInfo.synced) 个键 · 本机去重键共 \(syncInfo.known) 个")
                        .font(AppFont.hint)
                        .foregroundStyle(.secondary)
                }
                if let syncMessage {
                    Text(syncMessage).font(AppFont.hint).foregroundStyle(.secondary)
                }
                Text("清单只含去重键，不含视频文件；两台 Mac 同时写入会取并集，不会互相覆盖。")
                    .font(AppFont.hint)
                    .foregroundStyle(.secondary)
            }

            Section("配置") {
                Button("恢复默认设置…", role: .destructive) { showResetConfirm = true }
                    .controlSize(.regular)
                if let resetMessage {
                    Text(resetMessage).font(AppFont.hint).foregroundStyle(.secondary)
                }
                Text("会重置路径、轮询间隔、后端路由、liuying-engine / Downie 参数与开关；不影响任务队列、视频文件和 links.txt。")
                    .font(AppFont.hint)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "从 links.txt 移除已下载的链接？",
            isPresented: $showPruneConfirm,
            titleVisibility: .visible
        ) {
            Button("清理", role: .destructive) { applyPrune() }
            Button("取消", role: .cancel) {}
        } message: {
            if let preview = prunePreview {
                Text("将移除 \(preview.removedLines) 行、改写 \(preview.modifiedLines) 行，共 \(preview.removedURLs) 个链接；文件共 \(preview.totalLines) 行，其余保持不变。会先备份。")
            } else {
                Text("没有可清理的内容。")
            }
        }
        .confirmationDialog(
            "恢复默认设置？",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                Task {
                    await env.resetConfig()
                    resetMessage = "已恢复默认设置，并已同步给引擎"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有设置项回到初始值，当前配置不会另存备份。任务队列、视频文件和 links.txt 不受影响。")
        }
        .task { loadSiteAuths() }
    }

    /// SESSDATA 不能硬校验（B 站格式会变），只提示明显粘错的值，不阻止保存。
    private var sessdataHint: String? {
        let value = env.configStore.config.sessdataOverride
        guard !value.isEmpty else { return nil }
        if value.count < 8 { return "这个值太短，通常不是完整的 SESSDATA" }
        if value.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
            return "包含空白或引号，可能把整行说明一起粘进来了"
        }
        if value.hasPrefix("SESSDATA=") { return "只填等号后面的值，不要整段 Cookie" }
        return nil
    }

    private func refreshSyncInfo() async {
        guard let engine = env.engine else { return }
        let info = await engine.syncInfo()
        syncInfo = (info.path, info.syncedCount, info.knownCount)
    }

    private func runSync(export: Bool) {
        guard !syncing else { return }
        syncing = true
        Task {
            defer { syncing = false }
            guard let engine = env.engine else { return }
            let result = export
                ? await engine.exportSyncedKeysNow()
                : await engine.importSyncedKeysNow()
            syncMessage = result.message
            await refreshSyncInfo()
        }
    }

    private func preparePrune() {
        guard !pruning else { return }
        pruning = true
        Task {
            let consumed = LegacyReader.completedKeys()
            // 只清主文件：旧版完成记录都来自快捷指令那条链路（发现顺序里排第一），
            // 众妙分享扩展的新文件里不会有旧数据。
            let path = await env.engine?.linkFilePath() ?? ICloudDiscovery.placeholderPath
            prunePreview = await LinkFilePruner.preview(path: path, consumed: consumed)
            pruning = false
            if let preview = prunePreview, preview.changed {
                showPruneConfirm = true
            } else if let preview = prunePreview {
                // 文件读到了、只是没有匹配项，和「文件根本读不到」是两回事。
                pruneMessage = "没有需要清理的链接（文件 \(preview.totalLines) 行，旧版完成记录 \(consumed.count) 个键）"
            } else {
                pruneMessage = "读取链接文件失败，请检查 iCloud 权限与路径：\(path)"
            }
        }
    }

    private func applyPrune() {
        guard !pruning else { return }
        pruning = true
        Task {
            let consumed = LegacyReader.completedKeys()
            // 同 preparePrune：旧数据只可能在主文件（快捷指令链路）里。
            let path = await env.engine?.linkFilePath() ?? ICloudDiscovery.placeholderPath
            let result = await LinkFilePruner.apply(
                path: path, consumed: consumed, backupDirectory: AppIdentity.backupsDirectory
            )
            pruning = false
            if result.applied, let preview = result.preview {
                pruneMessage = "已清理 \(preview.removedURLs) 个链接（\(preview.removedLines) 行），备份：\(result.backupPath ?? "无")"
            } else {
                pruneMessage = result.reason ?? "未执行"
            }
            await env.engine?.refreshLinkStatus()
        }
    }

    /// 新增一条站点凭据（默认 X 的环境变量名，值留空填）。
    private func addSiteAuth() {
        env.configStore.update { $0.biliDL.siteAuths.append(
            SiteAuth(site: "x", envName: "X_AUTH_TOKEN", envValue: "")
        ) }
        Task { await env.pushConfigToEngine() }
    }

    private func loadSiteAuths() {
        siteAuths = env.configStore.config.biliDL.siteAuths
    }

    /// 把当前条目提交回配置（环境变量名/值变化后立即生效）。
    private func commitSiteAuthEntry(entry: SiteAuth, envName: String, envValue: String) {
        guard let idx = siteAuths.firstIndex(where: { $0 == entry }) else { return }
        siteAuths[idx] = SiteAuth(site: entry.site, envName: envName, envValue: envValue)
        env.configStore.update { $0.biliDL.siteAuths = siteAuths }
        Task { await env.pushConfigToEngine() }
    }

    private func siteLabel(_ site: String) -> String {
        switch site {
        case "x": return "X"
        case "xiaohongshu": return "小红书"
        case "douyin": return "抖音"
        default: return site
        }
    }
}

