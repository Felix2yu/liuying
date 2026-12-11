import Foundation

/// iCloud Drive 自动发现。
///
/// 两条硬约束（都是实测踩出来的）：
///  1. **必须命中即短路**。旧版第 4 条宽泛模式 `*/Documents/*/links.txt` 会遍历整棵 iCloud 树，
///     卡在 `lstat` 上分钟级不返回，而自动发现每轮都可能重跑。
///  2. **全部调用必须带死线**。TCC 待授权时 `opendir` 会在 syscall 层无限阻塞。
///
/// 返回**全部**命中的链接文件而不是第一个：快捷指令容器与众妙分享扩展
/// 各写各的 `links.txt`，两边要同时监听（顺序即优先级，快捷指令在前）。
public enum ICloudDiscovery {
    public static let root = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Mobile Documents")

    /// iOS 快捷指令写的是它自己的 app 容器，不是常规的 com~apple~CloudDocs。
    public static let shortcutsContainer = "iCloud~is~workflow~my~workflows"

    public static var placeholderPath: String {
        (root as NSString).appendingPathComponent("\(shortcutsContainer)/Documents/Bili/links.txt")
    }

    /// 窄模式：一次目录列举 + 定点存在性检查，成本可控。
    /// - Returns: 空数组表示没找到，或探测超时。
    /// - Parameter root: 测试可注入假的 Mobile Documents 根；默认真实 iCloud 根。
    public static func discoverNarrowAll(
        root: String = ICloudDiscovery.root,
        timeout: TimeInterval = 5
    ) async -> [String] {
        let result = await GuardedFS.value(timeout: timeout) {
            narrowSyncAll(root: root)
        }
        return result ?? []
    }

    /// 宽泛回退：`*/Documents/*/links.txt`。只在窄模式落空时偶尔跑，且限条目数。
    public static func discoverBroadAll(
        root: String = ICloudDiscovery.root,
        containerLimit: Int = 40,
        timeout: TimeInterval = 8
    ) async -> [String] {
        let result = await GuardedFS.value(timeout: timeout) {
            broadSyncAll(root: root, containerLimit: containerLimit)
        }
        return result ?? []
    }

    static func narrowSyncAll(root: String) -> [String] {
        let fm = FileManager.default
        let candidates = ["Documents/Bili/links.txt", "Shortcuts/Bili/links.txt"]
        var found: [String] = []

        // 快捷指令容器优先（iOS 端的实际落点）；命中也继续找，其它容器可能是众妙分享。
        for relative in candidates {
            let path = (root as NSString).appendingPathComponent("\(shortcutsContainer)/\(relative)")
            if fm.fileExists(atPath: path) { found.append(path) }
        }
        let cloudDocs = (root as NSString).appendingPathComponent(
            "com~apple~CloudDocs/Shortcuts/Bili/links.txt"
        )
        if fm.fileExists(atPath: cloudDocs) { found.append(cloudDocs) }

        // iCloud Drive 根下用户自选的一级文件夹（众妙分享扩展经文件选择器授权的常见落点）。
        // 只列一层 + 定点检查，不递归——递归就是旧版卡死 lstat 的那条路。
        let cloudDocsRoot = (root as NSString).appendingPathComponent("com~apple~CloudDocs")
        if let subs = try? fm.contentsOfDirectory(atPath: cloudDocsRoot) {
            for sub in subs.sorted() {
                let path = (cloudDocsRoot as NSString).appendingPathComponent("\(sub)/links.txt")
                if fm.fileExists(atPath: path) { found.append(path) }
            }
        }

        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return found }
        for entry in entries.sorted() where entry != shortcutsContainer && entry != "com~apple~CloudDocs" {
            for relative in candidates {
                let path = (root as NSString)
                    .appendingPathComponent(entry)
                    .appending("/\(relative)")
                if fm.fileExists(atPath: path) { found.append(path) }
            }
        }
        return found
    }

    static func broadSyncAll(root: String, containerLimit: Int) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var found: [String] = []
        for entry in entries.sorted().prefix(containerLimit) {
            let documents = (root as NSString).appendingPathComponent("\(entry)/Documents")
            guard let subdirs = try? fm.contentsOfDirectory(atPath: documents) else { continue }
            for subdir in subdirs.sorted() {
                let path = (documents as NSString).appendingPathComponent("\(subdir)/links.txt")
                if fm.fileExists(atPath: path) { found.append(path) }
            }
        }
        return found
    }
}
