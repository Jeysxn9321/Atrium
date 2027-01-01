import Foundation

/// What the page may fetch through the app: Trakt, and a Letterboxd diary feed (Letterboxd sends no CORS headers).
/// A short list of addresses and headers, no cookies, and nothing is ever logged.
final class WebBridge: NSObject, URLSessionDataDelegate {
    static let traktHosts: Set<String> = ["api.trakt.tv", "auth.trakt.tv"]
    static let maxBytes = 5 * 1024 * 1024
    static let maxFile = 1024 * 1024

    /// https only, no user, password or port; the exact hosts; on Letterboxd only a member's feed.
    static func allowed(_ url: URL, _ method: String) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
              parts.user == nil, parts.password == nil, parts.port == nil, let host = parts.host else { return false }
        if traktHosts.contains(host) { return ["GET", "POST", "DELETE"].contains(method) }
        guard host == "letterboxd.com", method == "GET", parts.query == nil, parts.fragment == nil else { return false }
        return parts.percentEncodedPath.range(of: #"\A/[A-Za-z0-9_]{1,40}/rss/\z"#, options: .regularExpression) != nil
    }

    /// The headers that go along; the sign-in and Trakt's own only to Trakt.
    static func headers(_ given: [String: Any], for url: URL) -> [String: String] {
        var names = ["content-type": "Content-Type"]
        if traktHosts.contains(url.host ?? "") {
            names["authorization"] = "Authorization"
            names["trakt-api-version"] = "trakt-api-version"
            names["trakt-api-key"] = "trakt-api-key"
        }
        var out: [String: String] = [:]
        for (name, value) in given {
            if let kept = names[name.lowercased()], let text = value as? String { out[kept] = text }
        }
        return out
    }

    /// A plain .csv name with no folders in it, or nil.
    static func fileName(_ name: String) -> String? {
        guard name.count <= 80, name.range(of: #"\A[A-Za-z0-9_\-][A-Za-z0-9_\-.]*\.csv\z"#, options: .regularExpression) != nil else { return nil }
        return name
    }

    private let method: String
    private let done: ([String: Any]) -> Void
    private var received = Data()
    private var tooBig = false

    private init(method: String, done: @escaping ([String: Any]) -> Void) {
        self.method = method
        self.done = done
    }

    /// `done` is called once, on the main queue: {status, headers, text} or {error}.
    static func fetch(_ url: URL, method: String, headers: [String: Any], body: String,
                      configuration: URLSessionConfiguration = .ephemeral, done: @escaping ([String: Any]) -> Void) {
        guard allowed(url, method) else {
            DispatchQueue.main.async { done(["error": "not allowed"]) }
            return
        }
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in Self.headers(headers, for: url) { request.setValue(value, forHTTPHeaderField: name) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        request.setValue("Atrium/\(version)", forHTTPHeaderField: "User-Agent")
        if method != "GET" && !body.isEmpty { request.httpBody = Data(body.utf8) }
        // the session holds its delegate until its one task is over
        let session = URLSession(configuration: configuration, delegate: WebBridge(method: method, done: done), delegateQueue: nil)
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()
    }

    /// Only to an address that could have been asked for, on the same host.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.host == task.originalRequest?.url?.host, Self.allowed(url, method) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(Self.maxBytes) { tooBig = true }
        completionHandler(tooBig ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if tooBig { return }
        received.append(data)
        if received.count > Self.maxBytes {
            tooBig = true
            received = Data()
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        var answer: [String: Any] = ["error": tooBig ? "too large" : "no answer"]
        if !tooBig, error == nil, let http = task.response as? HTTPURLResponse {
            var kept: [String: String] = [:]
            for name in ["retry-after", "x-pagination-page-count", "x-pagination-item-count"] {
                if let value = http.value(forHTTPHeaderField: name) { kept[name] = value }
            }
            answer = ["status": http.statusCode, "headers": kept, "text": String(decoding: received, as: UTF8.self)]
        }
        let done = self.done
        DispatchQueue.main.async { done(answer) }
    }
}
