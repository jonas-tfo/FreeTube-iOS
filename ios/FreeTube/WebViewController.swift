import UIKit
import WebKit

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply,
    UIDocumentPickerDelegate {
    private var webView: WKWebView!
    /// WebKit moves the web view to a different window for fullscreen videos, which removes its constraints.
    /// So the constraints go on this view and the web view just fills it.
    private let webViewContainer = UIView()
    private let topBackground = UIView()
    private let bottomBackground = UIView()
    private var statusBarStyle = UIStatusBarStyle.default

    private lazy var poTokenGenerator = PoTokenGenerator(container: view)
    private let databases = FileStore(.applicationSupportDirectory, "Databases")
    private let cache = FileStore(.cachesDirectory, "PlayerCache")

    private var pageIsReady = false
    private var pendingUrl: String?
    private var exportCompletion: ((Bool) -> Void)?

    override var preferredStatusBarStyle: UIStatusBarStyle { statusBarStyle }

    /// Shows errors that stop the web app from starting, as there would only be an empty screen otherwise
    private static let startupErrorScript = """
    window.addEventListener('error', (event) => {
      setTimeout(() => {
        const app = document.getElementById('app')
        if (event.message && app && app.childElementCount === 0) {
          app.style.cssText = 'padding: 20px; font: 14px monospace; color: #888; white-space: pre-wrap; overflow-wrap: anywhere'
          app.textContent += `FreeTube failed to start\\n\\n${event.message}\\n${event.filename}:${event.lineno}:${event.colno}\\n\\n`
        }
      }, 1000)
    })
    """

    // MARK: Setup

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(AppSchemeHandler(), forURLScheme: AppSchemeHandler.scheme)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "freetube")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ftNativeUserAgent = '\(YouTubeRequest.userAgent)';" + Self.startupErrorScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        webView.isInspectable = true
        #endif

        for subview in [topBackground, bottomBackground, webViewContainer] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        webView.frame = webViewContainer.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webViewContainer.addSubview(webView)

        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            webViewContainer.topAnchor.constraint(equalTo: safeArea.topAnchor),
            webViewContainer.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            webViewContainer.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            webViewContainer.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor),

            topBackground.topAnchor.constraint(equalTo: view.topAnchor),
            topBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBackground.bottomAnchor.constraint(equalTo: safeArea.topAnchor),

            bottomBackground.topAnchor.constraint(equalTo: safeArea.topAnchor),
            bottomBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBackground.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        webView.load(URLRequest(url: AppSchemeHandler.root))
    }

    // MARK: App events

    /// Handles `freetube://<YouTube URL>` links
    func open(_ url: URL) {
        var target = url.absoluteString
        for prefix in ["freetube://", "freetube:"] where target.hasPrefix(prefix) {
            target = String(target.dropFirst(prefix.count))
            break
        }
        // iOS drops the colon of the inner URL
        if target.hasPrefix("https//") {
            target = "https://" + target.dropFirst("https//".count)
        } else if !target.hasPrefix("http") {
            target = "https://" + target
        }

        if pageIsReady {
            webView.callAsyncJavaScript("window.ftNativeOpenUrl(url)", arguments: ["url": target], in: nil, in: .page)
        } else {
            pendingUrl = target
        }
    }

    func notifyPage(_ function: String) {
        webView?.evaluateJavaScript("window.\(function)?.()")
    }

    func continuePlaybackInBackground() {
        // Keeps us running long enough for the page to resume the video, after that the audio itself keeps us alive
        let task = UIApplication.shared.beginBackgroundTask()
        notifyPage("ftNativeDidEnterBackground")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { UIApplication.shared.endBackgroundTask(task) }
    }

    // MARK: Commands from src/ios/bridge.js

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == AppSchemeHandler.scheme,
              let body = message.body as? [String: Any],
              let command = body["command"] as? String
        else { return (nil, "Invalid message") }

        do {
            return (try await perform(command, body) ?? NSNull(), nil)
        } catch {
            return (nil, "\(command): \(error.localizedDescription)")
        }
    }

    private struct InvalidArguments: LocalizedError {
        var errorDescription: String? { "Invalid arguments" }
    }

    private func perform(_ command: String, _ body: [String: Any]) async throws -> Any? {
        func string(_ name: String) throws -> String {
            guard let value = body[name] as? String else { throw InvalidArguments() }
            return value
        }
        func data(_ name: String) throws -> Data {
            guard let value = Data(base64Encoded: try string(name)) else { throw InvalidArguments() }
            return value
        }

        switch command {
        case "ready":
            pageIsReady = true
            defer { pendingUrl = nil }
            return pendingUrl

        case "generatePoToken":
            return try await poTokenGenerator.generate([
                "videoId": try string("videoId"),
                "context": try string("context"),
                "initialAttestationData": try string("initialAttestationData"),
                "ytConfig": try string("ytConfig")
            ])

        case "storageRead":
            return try databases.read(string("key")).map { String(decoding: $0, as: UTF8.self) }
        case "storageWrite":
            try databases.write(string("key"), Data(string("value").utf8))
        case "storageAppend":
            try databases.append(string("key"), Data(string("value").utf8))
        case "storageDelete":
            try databases.delete(string("key"))

        case "cacheRead":
            return try cache.read(string("key"))?.base64EncodedString()
        case "cacheWrite":
            try cache.write(string("key"), data("data"))

        case "exportFile":
            return await export(try data("data"), filename: try string("filename"))

        case "keepAwake":
            UIApplication.shared.isIdleTimerDisabled = body["enabled"] as? Bool ?? false

        case "setColours":
            if let top = colour(body["top"]), let bottom = colour(body["bottom"]) {
                topBackground.backgroundColor = top
                bottomBackground.backgroundColor = bottom
                var white: CGFloat = 0
                top.getWhite(&white, alpha: nil)
                statusBarStyle = white > 0.5 ? .darkContent : .lightContent
                setNeedsStatusBarAppearanceUpdate()
            }

        default:
            throw InvalidArguments()
        }
        return nil
    }

    private func colour(_ value: Any?) -> UIColor? {
        guard let parts = value as? [Double], parts.count == 3 else { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    // MARK: Exporting files

    private func export(_ data: Data, filename: String) async -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent((filename as NSString).lastPathComponent)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            return false
        }

        exportCompletion?(false)
        return await withCheckedContinuation { continuation in
            exportCompletion = { continuation.resume(returning: $0) }
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        exportCompletion?(true)
        exportCompletion = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        exportCompletion?(false)
        exportCompletion = nil
    }

    // MARK: Navigation

    private func openExternally(_ url: URL?) {
        if let url, ["http", "https", "mailto"].contains(url.scheme) {
            UIApplication.shared.open(url)
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, action.request.url?.scheme != AppSchemeHandler.scheme else {
            return .allow
        }
        openExternally(action.request.url)
        return .cancel
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        openExternally(action.request.url)
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Happens when iOS runs low on memory
        pageIsReady = false
        webView.reload()
    }

    // MARK: JavaScript dialogs

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in continuation.resume(returning: true) })
            present(alert, animated: true)
        }
    }
}
