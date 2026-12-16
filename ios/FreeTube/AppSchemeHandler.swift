import UniformTypeIdentifiers
import WebKit

/// Serves the bundled web app at `ftapp://app/` and proxies its cross-origin requests at `ftapp://app/__proxy__?url=…`.
///
/// As the proxy is on the same origin as the page, WebKit doesn't apply CORS to it.
/// Responses are streamed, because SABR playback reads the video data while it is still arriving.
final class AppSchemeHandler: NSObject, WKURLSchemeHandler, URLSessionDataDelegate {
    static let scheme = "ftapp"
    static let root = URL(string: "ftapp://app/index.html")!

    private let webRoot = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true).standardizedFileURL
    private lazy var session = YouTubeRequest.session(delegate: self)

    // Only accessed on the main thread, WebKit calls us there and it is the session's delegate queue too
    private var schemeTasks: [Int: WKURLSchemeTask] = [:]
    private var dataTasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start schemeTask: WKURLSchemeTask) {
        guard let url = schemeTask.request.url else { return fail(schemeTask, .badURL) }

        if url.path == "/__proxy__" {
            proxy(schemeTask, url)
        } else {
            serveFile(schemeTask, url)
        }
    }

    func webView(_ webView: WKWebView, stop schemeTask: WKURLSchemeTask) {
        // Calling a stopped scheme task throws an exception, so make sure we forget about it
        if let dataTask = dataTasks.removeValue(forKey: ObjectIdentifier(schemeTask)) {
            schemeTasks[dataTask.taskIdentifier] = nil
            dataTask.cancel()
        }
    }

    private func fail(_ schemeTask: WKURLSchemeTask, _ code: URLError.Code) {
        schemeTask.didFailWithError(URLError(code))
    }

    // MARK: Bundled files

    private func serveFile(_ schemeTask: WKURLSchemeTask, _ url: URL) {
        let path = url.path.isEmpty || url.path == "/" ? "index.html" : String(url.path.dropFirst())
        let file = webRoot.appendingPathComponent(path).standardizedFileURL

        guard file.path.hasPrefix(webRoot.path + "/"), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            respond(schemeTask, url, status: 404, type: "text/plain", data: Data())
            return
        }

        let type: String
        switch file.pathExtension {
        case "html": type = "text/html; charset=utf-8"
        case "js": type = "text/javascript; charset=utf-8"
        case "css": type = "text/css; charset=utf-8"
        case "json": type = "application/json; charset=utf-8"
        default: type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
        respond(schemeTask, url, status: 200, type: type, data: data)
    }

    private func respond(_ schemeTask: WKURLSchemeTask, _ url: URL, status: Int, type: String, data: Data) {
        let headers = ["Content-Type": type, "Content-Length": String(data.count), "Cache-Control": "no-cache"]
        schemeTask.didReceive(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        )
        schemeTask.didReceive(data)
        schemeTask.didFinish()
    }

    // MARK: Proxy

    private func proxy(_ schemeTask: WKURLSchemeTask, _ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let value = items?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: value),
              target.scheme == "https" || target.scheme == "http"
        else { return fail(schemeTask, .badURL) }

        let original = schemeTask.request
        let dataTask = session.dataTask(with: YouTubeRequest.make(
            url: target,
            method: original.httpMethod ?? "GET",
            headers: original.allHTTPHeaderFields ?? [:],
            body: original.httpBody ?? original.httpBodyStream.map(Self.readAll)
        ))
        schemeTasks[dataTask.taskIdentifier] = schemeTask
        dataTasks[ObjectIdentifier(schemeTask)] = dataTask
        dataTask.resume()
    }

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { return data }
            data.append(buffer, count: count)
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let schemeTask = schemeTasks[dataTask.taskIdentifier], let response = response as? HTTPURLResponse else {
            return completionHandler(.cancel)
        }
        schemeTask.didReceive(HTTPURLResponse(
            url: schemeTask.request.url!,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: YouTubeRequest.responseHeaders(response)
        )!)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        schemeTasks[dataTask.taskIdentifier]?.didReceive(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let schemeTask = schemeTasks.removeValue(forKey: task.taskIdentifier) else { return }
        dataTasks[ObjectIdentifier(schemeTask)] = nil

        if let error {
            schemeTask.didFailWithError(error)
        } else {
            schemeTask.didFinish()
        }
    }
}
