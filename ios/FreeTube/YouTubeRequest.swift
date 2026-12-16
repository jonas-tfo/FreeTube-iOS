import UIKit

/// The equivalent of the request and response header handling in src/main/index.js and src/main/poTokenGenerator.js
enum YouTubeRequest {
    /// A desktop user agent, as YouTube redirects mobile ones to its mobile website, which has different data.
    /// It says Safari, so that it matches the engine that the BotGuard challenge runs in.
    static let userAgent: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/\(version.majorVersion).\(version.minorVersion) Safari/605.1.15"
    }()

    private static let youTube = "https://www.youtube.com"
    private static let consentCookies = "CONSENT=YES+; SOCS=CAI"

    /// Headers that describe our own page or that URLSession has to manage itself
    private static let droppedRequestHeaders: Set<String> = [
        "origin", "referer", "user-agent", "host", "connection", "content-length", "cookie", "x-cookie"
    ]

    private static let droppedResponseHeaders: Set<String> = [
        // URLSession already decoded the body
        "content-encoding", "content-length", "transfer-encoding",
        // We never want to keep YouTube's tracking cookies
        "set-cookie",
        "content-security-policy", "cross-origin-opener-policy", "cross-origin-resource-policy",
        "report-to", "reporting-endpoints"
    ]

    static func session(delegate: URLSessionDelegate?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: .main)
    }

    static func make(url: URL, method: String, headers: [String: String], body: Data?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData

        var extraCookies: String?
        for (name, value) in headers {
            if name.lowercased() == "x-cookie" {
                extraCookies = value
            }
            if !droppedRequestHeaders.contains(name.lowercased()) {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let host = url.host ?? ""

        if host == "www.youtube.com" || host == "youtube.com" {
            request.setValue(
                [consentCookies, extraCookies].compactMap { $0 }.joined(separator: "; "),
                forHTTPHeaderField: "Cookie"
            )

            if url.path.hasPrefix("/youtubei/") || url.path.hasPrefix("/api/jnn/") {
                // InnerTube rejects requests if the referer isn't YouTube or empty
                request.setValue(youTube + "/", forHTTPHeaderField: "Referer")
                request.setValue(youTube, forHTTPHeaderField: "Origin")
                request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
                request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Mode")
                request.setValue("false", forHTTPHeaderField: "X-Youtube-Bootstrap-Logged-In")
            } else if url.path == "/watch" || url.path == "/" || url.path.isEmpty {
                request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
                request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
                request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
                request.setValue("?1", forHTTPHeaderField: "Sec-Fetch-User")
            } else if url.path == "/sw.js_data" || url.path.hasPrefix("/api/timedtext") {
                request.setValue(youTube + "/sw.js", forHTTPHeaderField: "Referer")
                request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
                request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Mode")
            }
        } else if host.hasSuffix(".googlevideo.com") {
            request.setValue(youTube + "/", forHTTPHeaderField: "Referer")
            request.setValue(youTube, forHTTPHeaderField: "Origin")
        } else if [".googleusercontent.com", ".ggpht.com", ".ytimg.com"].contains(where: host.hasSuffix) {
            request.setValue(youTube + "/", forHTTPHeaderField: "Referer")
        }

        return request
    }

    static func responseHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in response.allHeaderFields
        where !droppedResponseHeaders.contains(name.lowercased()) {
            headers[name] = value
        }
        headers["X-Final-Url"] = response.url?.absoluteString
        return headers
    }
}
