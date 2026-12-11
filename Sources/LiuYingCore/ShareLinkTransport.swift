import Foundation

public enum ShareLinkTransport {
    public static let scheme = "liuying"
    public static let host = "share"
    public static let path = "/share"

    private static let parameter = "url"
    private static let modeParameter = "mode"

    /// 分享进来的一条链接及其下载模式。
    public struct SharedLink: Sendable, Equatable {
        public var text: String
        public var mediaMode: MediaMode
    }

    public static func normalizedText(_ text: String) -> String? {
        let urls = URLExtractor.extract(from: text)
        return urls.isEmpty ? nil : urls.joined(separator: "\n")
    }

    /// - Parameter mediaMode: 分享面板选择的下载内容；默认视频+音频。
    public static func makeURL(text: String, mediaMode: MediaMode = .video) -> URL? {
        guard let normalized = normalizedText(text) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = path
        var items = [URLQueryItem(name: parameter, value: normalized)]
        if mediaMode == .audio {
            items.append(URLQueryItem(name: modeParameter, value: "audio"))
        }
        components.queryItems = items
        return components.url
    }

    /// 解析分享链接。兼容旧格式（只有 url 参数）；mode 缺省或无法识别时按视频+音频。
    public static func sharedLink(from url: URL) -> SharedLink? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              ["", "/", path].contains(url.path),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              let items = components.queryItems,
              items.filter({ $0.name == parameter }).count == 1,
              items.filter({ $0.name == modeParameter }).count <= 1,
              let value = items.first(where: { $0.name == parameter })?.value,
              items.allSatisfy({ $0.name == parameter || $0.name == modeParameter })
        else { return nil }
        guard let text = normalizedText(value) else { return nil }
        let rawMode = items.first(where: { $0.name == modeParameter })?.value
        let mode: MediaMode = rawMode == "audio" ? .audio : .video
        return SharedLink(text: text, mediaMode: mode)
    }

    /// 只取链接文本，供既有调用方使用；模式请用 `sharedLink(from:)` 读取。
    public static func text(from url: URL) -> String? {
        sharedLink(from: url)?.text
    }
}
