import WebKit

/// Generates content-bound PO tokens by running src/botGuardScript.js, like src/main/poTokenGenerator.js does.
///
/// BotGuard is third-party code that needs a real `window` and `document`,
/// so it gets its own web view with its own in-memory storage, away from the user's data.
@MainActor
final class PoTokenGenerator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Placed behind the main web view, as WebKit throttles web views that aren't in a window
    private weak var container: UIView?
    private let session = YouTubeRequest.session(delegate: nil)
    private var previous: Task<String, Error>?
    private var loaded: CheckedContinuation<Void, Error>?

    private lazy var script: String? = Bundle.main.url(forResource: "botGuard", withExtension: "js", subdirectory: "web")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    init(container: UIView) {
        self.container = container
    }

    func generate(_ arguments: [String: Any]) async throws -> String {
        // One at a time
        let previous = self.previous
        let task = Task {
            _ = try? await previous?.value
            return try await self.run(arguments)
        }
        self.previous = task
        return try await task.value
    }

    private func run(_ arguments: [String: Any]) async throws -> String {
        guard let script, let container else { throw Failure(errorDescription: "The BotGuard script is missing") }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "botGuardFetch")

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), configuration: configuration)
        webView.customUserAgent = YouTubeRequest.userAgent
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        container.insertSubview(webView, at: 0)
        defer {
            configuration.userContentController.removeAllScriptMessageHandlers()
            webView.removeFromSuperview()
        }

        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(
                "<!DOCTYPE html><html lang=\"en\"><head><title></title></head><body></body></html>",
                baseURL: URL(string: "https://www.youtube.com/")
            )
        }

        let result = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
        guard let token = result as? String, !token.isEmpty else {
            throw Failure(errorDescription: "BotGuard didn't return a token")
        }
        return token
    }

    // MARK: WKNavigationDelegate

    private func finishLoading(_ error: Error?) {
        if let error {
            loaded?.resume(throwing: error)
        } else {
            loaded?.resume()
        }
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoading(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(Failure(errorDescription: "The BotGuard web view crashed"))
    }

    // MARK: Requests from the script

    /// The script only talks to Google, so don't let it reach anything else
    private static let allowedHosts: Set<String> = ["www.youtube.com", "www.google.com", "jnn-pa.googleapis.com"]

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let request = message.body as? [String: Any],
              let url = (request["url"] as? String).flatMap(URL.init(string:)),
              url.scheme == "https", Self.allowedHosts.contains(url.host ?? "")
        else { return (nil, "Request not allowed") }

        do {
            let (data, response) = try await session.data(for: YouTubeRequest.make(
                url: url,
                method: request["method"] as? String ?? "GET",
                headers: request["headers"] as? [String: String] ?? [:],
                body: (request["body"] as? String).map { Data($0.utf8) }
            ))
            return ([
                "status": (response as? HTTPURLResponse)?.statusCode ?? 0,
                "body": String(decoding: data, as: UTF8.self)
            ] as [String: Any], nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}
