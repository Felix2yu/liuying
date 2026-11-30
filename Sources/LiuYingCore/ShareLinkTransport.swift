import Foundation

public enum ShareLinkTransport {
    public static let scheme = "liuying"
    public static let host = "share"
    public static let path = "/share"

    private static let parameter = "url"

    public static func normalizedText(_ text: String) -> String? {
        let urls = URLExtractor.extract(from: text)
        return urls.isEmpty ? nil : urls.joined(separator: "\n")
    }

    public static func makeURL(text: String) -> URL? {
        guard let normalized = normalizedText(text) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = path
        components.queryItems = [URLQueryItem(name: parameter, value: normalized)]
        return components.url
    }

    public static func text(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              ["", "/", path].contains(url.path),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              components.queryItems?.count == 1,
              let value = components.queryItems?.first?.value,
              components.queryItems?.first?.name == parameter
        else { return nil }
        return normalizedText(value)
    }
}
