import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 扫描下载目录，构建视频库。
///
/// 完全以文件系统为真相：旧版状态库的 `out_path` 有空值、也有指向 /private/tmp 的陈旧测试路径，
/// 所以这里不读数据库。
public enum LibraryScanError: Error, Sendable, Equatable {
    case timeout(String)
    case unreadable(String)

    public var message: String {
        switch self {
        case .timeout(let path):
            "扫描下载目录超时，可能没有文件访问权限：\(path)"
        case .unreadable(let path):
            "无法读取下载目录：\(path)"
        }
    }
}

public struct LibraryScanOutcome: Sendable {
    public var items: [LibraryVideo]
    public var error: LibraryScanError?
}

public actor LibraryScanner {
    private var cache: [String: (stamp: String, items: [LibraryVideo])] = [:]

    public init() {}

    /// 带死线的扫描，区分「确实是空库」和「没读成」。
    /// `~/Downloads` 在 TCC 待授权时枚举会无限阻塞，UI 不能干等，更不能把超时显示成空库。
    public func scanChecked(root: String, timeout: TimeInterval = 20) async -> LibraryScanOutcome {
        let standardizedRoot = (root as NSString).standardizingPath
        let stamp = directoryStamp(standardizedRoot)
        if let cached = cache[standardizedRoot], cached.stamp == stamp {
            return LibraryScanOutcome(items: cached.items, error: nil)
        }

        let wrapped: [LibraryVideo]?? = await GuardedFS.value(timeout: timeout) {
            Self.scanSync(root: standardizedRoot)
        }
        guard let scanned = wrapped else {
            Log.warning("扫描下载目录超时（可能缺少文件访问权限）：\(standardizedRoot)")
            return LibraryScanOutcome(items: [], error: .timeout(standardizedRoot))
        }
        guard let items = scanned else {
            Log.warning("无法枚举下载目录：\(standardizedRoot)")
            // 失败绝不写缓存，否则下次会一直复用这份「空库」。
            return LibraryScanOutcome(items: [], error: .unreadable(standardizedRoot))
        }

        cache[standardizedRoot] = (stamp, items)
        return LibraryScanOutcome(items: items, error: nil)
    }

    /// 兼容旧调用方；需要错误态时用 `scanChecked`。
    public func scan(root: String, timeout: TimeInterval = 20) async -> [LibraryVideo] {
        await scanChecked(root: root, timeout: timeout).items
    }

    /// 返回 nil 表示目录不可枚举（区别于「枚举成功但没有视频」）。
    static func scanSync(root standardizedRoot: String) -> [LibraryVideo]? {
        let url = URL(fileURLWithPath: standardizedRoot, isDirectory: true)
        guard FileManager.default.fileExists(atPath: standardizedRoot),
              let enumerator = FileManager.default.enumerator(
                  at: url,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                  options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else {
            return nil
        }
        var files: [(url: URL, bytes: Int64, modified: Date)] = []
        // 同目录、同主文件名的静态图集合：用于识别实况照片的伴生 .mov。
        var imageStems = Set<String>()
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            )
            guard values?.isRegularFile == true else { continue }
            if LibraryPath.imageExtensions.contains(fileURL.pathExtension.lowercased()) {
                imageStems.insert(fileURL.deletingPathExtension().path)
            }
            files.append((
                fileURL,
                Int64(values?.fileSize ?? 0),
                values?.contentModificationDate ?? .distantPast
            ))
        }
        var items: [LibraryVideo] = []
        for file in files {
            // 实况照片合成后的同名 .mov 是静态图的附属动态视频，只在库里保留一条静态图条目。
            if file.url.pathExtension.lowercased() == "mov",
               imageStems.contains(file.url.deletingPathExtension().path) {
                continue
            }
            guard let item = LibraryPath.parse(
                path: file.url.path,
                root: standardizedRoot,
                bytes: file.bytes,
                modified: file.modified
            ) else { continue }
            items.append(item)
        }
        return items.sorted { $0.modified > $1.modified }
    }

    public func invalidate() {
        cache.removeAll()
    }

    /// 廉价失效信号：根目录 + 一级子目录的 mtime。
    /// subpath_template 会把视频放进 `{owner}/{title}/`，只盯根目录 mtime 会漏掉
    /// 已有 UP 主目录下的新投稿；下载完成时引擎还会通过 libraryRevision 主动 invalidate。
    private func directoryStamp(_ path: String) -> String {
        let fm = FileManager.default
        func modified(_ target: String) -> String {
            guard let attributes = try? fm.attributesOfItem(atPath: target),
                  let date = attributes[.modificationDate] as? Date else { return "missing" }
            return String(date.timeIntervalSince1970)
        }
        var parts = [modified(path)]
        for name in ((try? fm.contentsOfDirectory(atPath: path)) ?? []).sorted() {
            let child = (path as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: child, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            parts.append("\(name):\(modified(child))")
        }
        return parts.joined(separator: "|")
    }
}

/// 缩略图：按需生成，缓存到 AppSupport/thumbs。
///
/// 不用 AVAssetImageGenerator —— AV1-in-mkv 它解不出来，ffmpeg 可以。
public actor Thumbnailer {
    private var inFlight: [String: Task<String?, Never>] = [:]

    /// 视频库行内常显缩略图后，一屏可能同时请求十几张。
    /// 不限制会瞬间起十几个 ffmpeg 解码进程，4K 素材能把 CPU 打满、列表反而更慢。
    /// 两个并发足够喂饱 UI，又不会让风扇起飞。
    private static let gate = ConcurrencyGate(limit: 2)

    public init() {}

    public func thumbnail(for path: String, maxWidth: Int = 560) async -> String? {
        let key = Self.cacheKey(path)
        let target = (AppIdentity.thumbnailsDirectory as NSString).appendingPathComponent("\(key).png")
        if FileManager.default.fileExists(atPath: target) { return target }
        if let existing = inFlight[path] { return await existing.value }

        let task = Task<String?, Never> { [target, path, maxWidth] in
            // 排队期间可能已被别的请求生成（缓存跨进程持久化）。
            if FileManager.default.fileExists(atPath: target) { return target }
            await Self.gate.acquire()
            defer { Task { await Self.gate.release() } }
            if FileManager.default.fileExists(atPath: target) { return target }
            // 图片用 ImageIO 直接出缩略图：ffmpeg 的 `-ss 3` 对静图取不到帧，
            // WebP/HEIC 也未必能解码。视频沿用 ffmpeg 截帧。
            if LibraryPath.imageExtensions.contains((path as NSString).pathExtension.lowercased()) {
                guard Self.writeImageThumbnail(path: path, target: target, maxWidth: maxWidth) else {
                    Log.debug("缩略图生成失败：\(path)")
                    return nil
                }
                return target
            }
            guard let ffmpeg = Subprocess.lookupOnPATH("ffmpeg") else { return nil }
            try? FileManager.default.createDirectory(
                atPath: AppIdentity.thumbnailsDirectory, withIntermediateDirectories: true
            )
            let result = await Subprocess.run(
                executable: ffmpeg,
                arguments: [
                    "-y", "-ss", "3", "-i", path,
                    "-frames:v", "1",
                    "-vf", "scale=\(maxWidth):-1",
                    "-f", "image2", target,
                ],
                environment: Subprocess.environment(),
                timeout: 20
            )
            guard result.exitCode == 0, FileManager.default.fileExists(atPath: target) else {
                Log.debug("缩略图生成失败：\(path) \(result.stderr.suffix(200))")
                return nil
            }
            return target
        }
        inFlight[path] = task
        let value = await task.value
        inFlight[path] = nil
        return value
    }

    /// 用 ImageIO 生成图片缩略图（PNG）。支持 HEIC/JPEG/PNG/WebP/GIF。
    static func writeImageThumbnail(path: String, target: String, maxWidth: Int) -> Bool {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxWidth,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return false
        }
        try? FileManager.default.createDirectory(
            atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        guard let dest = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: target) as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, thumb, nil)
        return CGImageDestinationFinalize(dest)
    }

    static func cacheKey(_ path: String) -> String {
        // 路径 + 修改时间一起哈希：重下同一个文件（同名不同内容）也能刷出新缩略图。
        let stamp = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
            .flatMap { $0 }?.timeIntervalSince1970 ?? 0
        let digest = Insecure.MD5.hash(data: Data("\(path)|\(stamp)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// 轻量异步并发闸门。release 时若有等待者，直接把名额转交，避免计数竞争。
private actor ConcurrencyGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            active -= 1
        }
    }
}