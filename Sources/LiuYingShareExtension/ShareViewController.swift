import AppKit
import LiuYingCore
import Social
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: SLComposeServiceViewController {
    private final class ProviderBox: @unchecked Sendable {
        let provider: NSItemProvider
        init(_ provider: NSItemProvider) { self.provider = provider }
    }

    private var sharedText: String?
    private var isCompleting = false
    private var audioOnly = false

    /// macOS 的分享面板没有配置行（SLComposeSheetConfigurationItem 是 iOS-only），
    /// 直接在面板底部加一个复选框，原生可编译。
    private func installModeCheckbox() {
        let checkbox = NSButton(
            checkboxWithTitle: "仅下载音频（仅 B 站生效）", target: self,
            action: #selector(modeCheckboxToggled(_:))
        )
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(checkbox)
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            checkbox.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            checkbox.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
    }

    @objc private func modeCheckboxToggled(_ sender: NSButton) {
        audioOnly = sender.state == .on
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installModeCheckbox()
        textView.string = "正在读取分享内容…"
        loadSharedText { [weak self] text in
            Task { @MainActor in self?.finishLoading(text) }
        }
    }

    override func didSelectPost() {
        guard !isCompleting else { return }
        let mode: MediaMode = audioOnly ? .audio : .video
        guard let sharedText, let url = ShareLinkTransport.makeURL(text: sharedText, mediaMode: mode) else {
            showError("没有识别到可下载的 http(s) 链接。")
            return
        }

        isCompleting = true
        guard NSWorkspace.shared.open(url) else {
            isCompleting = false
            showError("无法打开留影，请确认主应用已安装。")
            return
        }
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    override func didSelectCancel() {
        extensionContext?.cancelRequest(
            withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
        )
    }

    private func finishLoading(_ text: String?) {
        guard !isCompleting else { return }
        sharedText = text
        textView.string = text ?? "没有识别到可下载的 http(s) 链接"
    }

    private func loadSharedText(completion: @escaping @Sendable (String?) -> Void) {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let attachments = item.attachments
        else {
            completion(nil)
            return
        }

        let plainTextProvider = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }).map(ProviderBox.init)

        if let provider = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }) {
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let text = Self.normalized(item: item, isURL: true) {
                    completion(text)
                } else {
                    Self.loadPlainText(plainTextProvider?.provider, completion: completion)
                }
            }
            return
        }

        Self.loadPlainText(plainTextProvider?.provider, completion: completion)
    }

    nonisolated private static func loadPlainText(
        _ provider: NSItemProvider?,
        completion: @escaping @Sendable (String?) -> Void
    ) {
        guard let provider else {
            completion(nil)
            return
        }
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
            completion(normalized(item: item, isURL: false))
        }
    }

    nonisolated private static func normalized(item: NSSecureCoding?, isURL: Bool) -> String? {
        let text: String
        if isURL {
            if let url = item as? URL {
                text = url.absoluteString
            } else if let url = item as? NSURL, let value = url.absoluteString {
                text = value
            } else if let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) {
                text = url.absoluteString
            } else {
                return nil
            }
        } else if let value = item as? String {
            text = value
        } else if let value = item as? NSAttributedString {
            text = value.string
        } else if let data = item as? Data {
            guard let value = String(data: data, encoding: .utf8) else { return nil }
            text = value
        } else {
            return nil
        }
        return ShareLinkTransport.normalizedText(text)
    }

    private func showError(_ message: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "无法发送到留影"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }
}
