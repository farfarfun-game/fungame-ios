import Foundation
import Network

/// 本地静态资源路由结果，独立于网络层以便单元测试直接验证。
public enum LocalBundleRouteResult: Equatable, Sendable {
    case file(url: URL, mimeType: String)
    case notFound
    case forbidden
    case proxyAPI
    case offlineAPIBlocked
}

/// 纯逻辑静态文件路由器：防止路径穿越、禁用 `/sw.js`、识别 `/api` 代理（或离线阻断）并提供 SPA 回退。
public struct LocalBundleRouter: Sendable {
    public static let offlineFlagScript = "<script>window.__FUNGAME_OFFLINE__=true;</script>"

    public let distDir: URL
    public let offlineOnly: Bool
    private let resolvedDistDir: URL
    private let resolvedDistPrefix: String

    public init(distDir: URL, offlineOnly: Bool = false) {
        self.distDir = distDir
        self.offlineOnly = offlineOnly
        let resolved = distDir.standardizedFileURL.resolvingSymlinksInPath()
        self.resolvedDistDir = resolved
        self.resolvedDistPrefix = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"
    }

    public func route(requestPath: String) -> LocalBundleRouteResult {
        let pathOnly = stripQueryAndFragment(requestPath)
        if containsUnsafeRawCharacters(pathOnly) {
            return .forbidden
        }
        if hasDotDotSegment(pathOnly) {
            return .forbidden
        }
        guard let decodedPath = pathOnly.removingPercentEncoding else {
            return .forbidden
        }
        if containsUnsafeRawCharacters(decodedPath) || hasDotDotSegment(decodedPath) {
            return .forbidden
        }

        let segments = decodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
            .map(String.init)
        let normalizedPath = "/" + segments.joined(separator: "/")

        if normalizedPath == "/api" || normalizedPath.hasPrefix("/api/") {
            return offlineOnly ? .offlineAPIBlocked : .proxyAPI
        }
        if normalizedPath == "/sw.js" {
            return .notFound
        }

        if segments.isEmpty {
            return indexFallbackResult()
        }

        var candidate = resolvedDistDir
        for segment in segments {
            candidate.appendPathComponent(segment)
        }
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard isContainedInDistDir(resolvedCandidate) else {
            return .forbidden
        }

        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolvedCandidate.path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                return .file(url: resolvedCandidate, mimeType: Self.mimeType(for: resolvedCandidate))
            }
            let dirIndex = resolvedCandidate.appendingPathComponent("index.html").standardizedFileURL.resolvingSymlinksInPath()
            var indexIsDir: ObjCBool = false
            if isContainedInDistDir(dirIndex),
               FileManager.default.fileExists(atPath: dirIndex.path, isDirectory: &indexIsDir),
               !indexIsDir.boolValue {
                return .file(url: dirIndex, mimeType: "text/html; charset=utf-8")
            }
        }

        // 无文件扩展名的前端路由（如 /home、/offline、/play-level）回退至 index.html
        if resolvedCandidate.pathExtension.isEmpty {
            return indexFallbackResult()
        }
        return .notFound
    }

    /// 在 `index.html` 的 `<head>` 之后同步注入 `window.__FUNGAME_OFFLINE__=true;`，
    /// 确保前端脚本执行前即可识别完全离线模式。
    public static func injectOfflineFlag(_ html: String) -> String {
        if html.contains("window.__FUNGAME_OFFLINE__") {
            return html
        }
        if let headRange = html.range(of: "<head>", options: .caseInsensitive) {
            var updated = html
            updated.insert(contentsOf: offlineFlagScript, at: headRange.upperBound)
            return updated
        }
        if let headOpenRange = html.range(of: "<head ", options: .caseInsensitive),
           let closeBracket = html[headOpenRange.upperBound...].firstIndex(of: ">") {
            var updated = html
            let insertAt = html.index(after: closeBracket)
            updated.insert(contentsOf: offlineFlagScript, at: insertAt)
            return updated
        }
        if let headCloseRange = html.range(of: "</head>", options: .caseInsensitive) {
            var updated = html
            updated.insert(contentsOf: offlineFlagScript, at: headCloseRange.lowerBound)
            return updated
        }
        return offlineFlagScript + html
    }

    public static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html", "htm":
            return "text/html; charset=utf-8"
        case "js", "mjs", "cjs":
            return "application/javascript; charset=utf-8"
        case "css":
            return "text/css; charset=utf-8"
        case "wasm":
            return "application/wasm"
        case "json", "webmanifest", "map":
            return "application/json; charset=utf-8"
        case "svg":
            return "image/svg+xml"
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "webp":
            return "image/webp"
        case "gif":
            return "image/gif"
        case "ico":
            return "image/x-icon"
        case "avif":
            return "image/avif"
        case "woff2":
            return "font/woff2"
        case "woff":
            return "font/woff"
        case "ttf":
            return "font/ttf"
        case "otf":
            return "font/otf"
        case "mp3":
            return "audio/mpeg"
        case "ogg":
            return "audio/ogg"
        case "wav":
            return "audio/wav"
        case "m4a":
            return "audio/mp4"
        case "mp4":
            return "video/mp4"
        case "txt":
            return "text/plain; charset=utf-8"
        case "xml":
            return "application/xml; charset=utf-8"
        default:
            return "application/octet-stream"
        }
    }

    private func indexFallbackResult() -> LocalBundleRouteResult {
        let indexURL = resolvedDistDir.appendingPathComponent("index.html").standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        if isContainedInDistDir(indexURL),
           FileManager.default.fileExists(atPath: indexURL.path, isDirectory: &isDirectory),
           !isDirectory.boolValue {
            return .file(url: indexURL, mimeType: "text/html; charset=utf-8")
        }
        return .notFound
    }

    private func isContainedInDistDir(_ url: URL) -> Bool {
        url.path == resolvedDistDir.path || url.path.hasPrefix(resolvedDistPrefix)
    }

    private func stripQueryAndFragment(_ target: String) -> String {
        var end = target.endIndex
        if let q = target.firstIndex(of: "?") {
            end = min(end, q)
        }
        if let h = target.firstIndex(of: "#") {
            end = min(end, h)
        }
        return String(target[..<end])
    }

    private func containsUnsafeRawCharacters(_ path: String) -> Bool {
        path.contains("\0") || path.contains("\\")
    }

    private func hasDotDotSegment(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }
}

/// 零外部依赖的纯 Swift Loopback HTTP/1.1 服务（仅监听 127.0.0.1 随机端口）：
/// - 0ms 托管本地打包的 Web UI（HTML/JS/CSS/Wasm/离线 JSON）
/// - 透明反向代理 `/api/*` 到云端 API，并保持 Cookie 与登录态同步
public final class LocalBundleServer: @unchecked Sendable {
    public enum ServerError: Error, Equatable, Sendable {
        case startTimedOut
        case missingBoundPort
        case cancelled
    }

    struct HTTPRequest {
        let method: String
        let target: String
        let headers: [(name: String, value: String)]
        let body: Data

        func firstHeaderValue(named lowercasedName: String) -> String? {
            headers.first(where: { $0.name.lowercased() == lowercasedName })?.value
        }

        func headerValues(named lowercasedName: String) -> [String] {
            headers.filter { $0.name.lowercased() == lowercasedName }.map(\.value)
        }
    }

    enum ChunkedDecodeResult: Equatable {
        case complete(Data)
        case incomplete
        case invalid
    }

    private struct ParsedHead {
        let method: String
        let target: String
        let headers: [(name: String, value: String)]
        let contentLength: Int
        let isChunked: Bool
    }

    private final class StartState: @unchecked Sendable {
        private let lock = NSLock()
        private var didSignal = false
        private var result: Result<UInt16, Error>?
        let semaphore = DispatchSemaphore(value: 0)

        func finish(_ value: Result<UInt16, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !didSignal else { return }
            didSignal = true
            result = value
            semaphore.signal()
        }

        func takeResult() -> Result<UInt16, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }

    private final class ConnectionContext: @unchecked Sendable {
        var buffer = Data()
        var parsedHead: ParsedHead?
        var bodyStartOffset: Int?
        var finished = false
    }

    private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
    private static let crlf = Data([0x0D, 0x0A])
    private static let maxHeaderBytes = 64 * 1024
    private static let maxBodyBytes = 32 * 1024 * 1024

    private static let forwardedRequestHeaders: Set<String> = [
        "content-type",
        "accept",
        "accept-language",
        "authorization",
        "x-fungame-request",
        "x-requested-with",
        "if-none-match",
        "if-modified-since",
    ]

    private static let hopByHopResponseHeaders: Set<String> = [
        "transfer-encoding",
        "connection",
        "content-encoding",
        "content-length",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "upgrade",
    ]

    public let router: LocalBundleRouter
    public let upstreamServer: ServerAddress
    public let offlineOnly: Bool
    private let cookieStorage: HTTPCookieStorage
    private let queue = DispatchQueue(label: "com.farfarfun.fungame.local-bundle-server")
    private let stateLock = NSLock()
    private var listener: NWListener?
    private var boundAddress: ServerAddress?
    private var urlSession: URLSession?

    public init(
        distDir: URL,
        upstreamServer: ServerAddress,
        cookieStorage: HTTPCookieStorage = .shared,
        offlineOnly: Bool = false
    ) {
        self.offlineOnly = offlineOnly
        self.router = LocalBundleRouter(distDir: distDir, offlineOnly: offlineOnly)
        self.upstreamServer = upstreamServer
        self.cookieStorage = cookieStorage
    }

    deinit {
        stop()
    }

    public func start() throws -> ServerAddress {
        stateLock.lock()
        if let existing = boundAddress {
            stateLock.unlock()
            return existing
        }
        stateLock.unlock()

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let newListener = try NWListener(using: parameters)
        let session = offlineOnly ? nil : makeProxySession()
        let startState = StartState()

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }
        newListener.stateUpdateHandler = { [weak newListener] state in
            switch state {
            case .ready:
                if let port = newListener?.port?.rawValue, port > 0 {
                    startState.finish(.success(port))
                } else {
                    startState.finish(.failure(ServerError.missingBoundPort))
                }
            case .failed(let error):
                startState.finish(.failure(error))
            case .cancelled:
                startState.finish(.failure(ServerError.cancelled))
            default:
                break
            }
        }

        stateLock.lock()
        self.listener = newListener
        self.urlSession = session
        stateLock.unlock()

        newListener.start(queue: queue)

        if startState.semaphore.wait(timeout: .now() + .seconds(5)) == .timedOut {
            stop()
            throw ServerError.startTimedOut
        }

        switch startState.takeResult() {
        case .success(let port):
            let address = ServerAddress(scheme: "http", host: "127.0.0.1", port: Int(port))
            stateLock.lock()
            self.boundAddress = address
            stateLock.unlock()
            return address
        case .failure(let error):
            stop()
            throw error
        case nil:
            stop()
            throw ServerError.cancelled
        }
    }

    public func stop() {
        stateLock.lock()
        let activeListener = listener
        let activeSession = urlSession
        listener = nil
        boundAddress = nil
        urlSession = nil
        stateLock.unlock()

        activeListener?.stateUpdateHandler = nil
        activeListener?.newConnectionHandler = nil
        activeListener?.cancel()
        activeSession?.invalidateAndCancel()
    }

    public func importCookies(_ cookies: [HTTPCookie]) {
        for cookie in cookies {
            cookieStorage.setCookie(cookie)
        }
    }

    private func makeProxySession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = cookieStorage
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }

    private func currentProxySession() -> URLSession {
        stateLock.lock()
        if let existing = urlSession {
            stateLock.unlock()
            return existing
        }
        let created = makeProxySession()
        urlSession = created
        stateLock.unlock()
        return created
    }

    // MARK: - Connection & HTTP/1.1 Reading

    private func handleNewConnection(_ connection: NWConnection) {
        let context = ConnectionContext()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveNextChunk(on: connection, context: context)
            case .failed, .cancelled:
                context.finished = true
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveNextChunk(on connection: NWConnection, context: ConnectionContext) {
        guard !context.finished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !context.finished else { return }

            if let data, !data.isEmpty {
                context.buffer.append(data)
            }

            if context.parsedHead == nil {
                if let range = context.buffer.range(of: Self.headerDelimiter) {
                    let headData = Data(context.buffer[context.buffer.startIndex..<range.lowerBound])
                    guard let head = Self.parseRequestHead(headData) else {
                        context.finished = true
                        self.sendSimpleResponse(
                            on: connection,
                            statusCode: 400,
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Bad Request".utf8)
                        )
                        return
                    }
                    if head.contentLength > Self.maxBodyBytes {
                        context.finished = true
                        self.sendSimpleResponse(
                            on: connection,
                            statusCode: 413,
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Payload Too Large".utf8)
                        )
                        return
                    }
                    context.parsedHead = head
                    context.bodyStartOffset = context.buffer.distance(from: context.buffer.startIndex, to: range.upperBound)
                } else {
                    if context.buffer.count > Self.maxHeaderBytes {
                        context.finished = true
                        self.sendSimpleResponse(
                            on: connection,
                            statusCode: 431,
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Request Header Fields Too Large".utf8)
                        )
                        return
                    }
                    if isComplete || error != nil {
                        context.finished = true
                        connection.cancel()
                        return
                    }
                    self.receiveNextChunk(on: connection, context: context)
                    return
                }
            }

            guard let head = context.parsedHead, let bodyStartOffset = context.bodyStartOffset else {
                context.finished = true
                connection.cancel()
                return
            }

            let bodyStart = context.buffer.index(context.buffer.startIndex, offsetBy: bodyStartOffset)
            let bodyBuffer = Data(context.buffer[bodyStart..<context.buffer.endIndex])

            if head.isChunked {
                if bodyBuffer.count > Self.maxBodyBytes {
                    context.finished = true
                    self.sendSimpleResponse(
                        on: connection,
                        statusCode: 413,
                        contentType: "text/plain; charset=utf-8",
                        body: Data("Payload Too Large".utf8)
                    )
                    return
                }
                switch Self.decodeChunkedBody(bodyBuffer) {
                case .complete(let decodedBody):
                    context.finished = true
                    let request = HTTPRequest(method: head.method, target: head.target, headers: head.headers, body: decodedBody)
                    self.dispatch(request: request, on: connection)
                case .invalid:
                    context.finished = true
                    self.sendSimpleResponse(
                        on: connection,
                        statusCode: 400,
                        contentType: "text/plain; charset=utf-8",
                        body: Data("Invalid Chunked Body".utf8)
                    )
                case .incomplete:
                    if isComplete || error != nil {
                        context.finished = true
                        self.sendSimpleResponse(
                            on: connection,
                            statusCode: 400,
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Incomplete Request Body".utf8)
                        )
                    } else {
                        self.receiveNextChunk(on: connection, context: context)
                    }
                }
                return
            }

            if bodyBuffer.count >= head.contentLength {
                context.finished = true
                let exactBody = head.contentLength > 0 ? Data(bodyBuffer.prefix(head.contentLength)) : Data()
                let request = HTTPRequest(method: head.method, target: head.target, headers: head.headers, body: exactBody)
                self.dispatch(request: request, on: connection)
                return
            }

            if isComplete || error != nil {
                context.finished = true
                self.sendSimpleResponse(
                    on: connection,
                    statusCode: 400,
                    contentType: "text/plain; charset=utf-8",
                    body: Data("Incomplete Request Body".utf8)
                )
                return
            }

            self.receiveNextChunk(on: connection, context: context)
        }
    }

    // MARK: - Request Dispatch

    private func dispatch(request: HTTPRequest, on connection: NWConnection) {
        guard request.target.hasPrefix("/"), !request.target.hasPrefix("//") else {
            sendSimpleResponse(
                on: connection,
                statusCode: 400,
                contentType: "text/plain; charset=utf-8",
                body: Data("Bad Request".utf8)
            )
            return
        }

        switch router.route(requestPath: request.target) {
        case .proxyAPI:
            proxyToUpstream(request: request, on: connection)
        case .offlineAPIBlocked:
            let body = Data("{\"detail\":\"Offline edition\"}".utf8)
            let headers: [(String, String)] = [
                ("Content-Type", "application/json; charset=utf-8"),
                ("Cache-Control", "no-store"),
                ("Content-Length", String(body.count)),
                ("Connection", "close"),
            ]
            sendRawResponse(
                on: connection,
                statusCode: 503,
                headers: headers,
                body: request.method.uppercased() == "HEAD" ? Data() : body
            )
        case .forbidden:
            sendSimpleResponse(
                on: connection,
                statusCode: 403,
                contentType: "text/plain; charset=utf-8",
                body: Data("Forbidden".utf8)
            )
        case .notFound:
            sendSimpleResponse(
                on: connection,
                statusCode: 404,
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found".utf8)
            )
        case .file(let fileURL, let mimeType):
            serveStaticFile(fileURL, mimeType: mimeType, method: request.method, on: connection)
        }
    }

    private func serveStaticFile(_ fileURL: URL, mimeType: String, method: String, on connection: NWConnection) {
        let upperMethod = method.uppercased()
        guard upperMethod == "GET" || upperMethod == "HEAD" else {
            sendSimpleResponse(
                on: connection,
                statusCode: 405,
                contentType: "text/plain; charset=utf-8",
                body: Data("Method Not Allowed".utf8)
            )
            return
        }

        do {
            var fileData = try Data(contentsOf: fileURL)
            if offlineOnly,
               fileURL.lastPathComponent.lowercased() == "index.html",
               let html = String(data: fileData, encoding: .utf8) {
                fileData = Data(LocalBundleRouter.injectOfflineFlag(html).utf8)
            }
            let headers: [(String, String)] = [
                ("Content-Type", mimeType),
                ("Cache-Control", "no-cache"),
                ("Content-Length", String(fileData.count)),
                ("Connection", "close"),
            ]
            let body = upperMethod == "HEAD" ? Data() : fileData
            sendRawResponse(on: connection, statusCode: 200, headers: headers, body: body)
        } catch {
            sendSimpleResponse(
                on: connection,
                statusCode: 404,
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found".utf8)
            )
        }
    }

    private func proxyToUpstream(request: HTTPRequest, on connection: NWConnection) {
        var base = "\(upstreamServer.scheme)://\(upstreamServer.host)"
        if let port = upstreamServer.port {
            base += ":\(port)"
        }
        guard let targetURL = URL(string: base + request.target) else {
            sendSimpleResponse(
                on: connection,
                statusCode: 400,
                contentType: "application/json; charset=utf-8",
                body: Data("{\"detail\":\"Invalid upstream URL\"}".utf8)
            )
            return
        }

        var upstreamRequest = URLRequest(url: targetURL)
        upstreamRequest.httpMethod = request.method.uppercased()
        upstreamRequest.httpShouldHandleCookies = false
        if !request.body.isEmpty {
            upstreamRequest.httpBody = request.body
        }

        for (name, value) in request.headers {
            let lower = name.lowercased()
            if Self.forwardedRequestHeaders.contains(lower) {
                upstreamRequest.setValue(value, forHTTPHeaderField: name)
            }
        }

        let storedCookies = cookieStorage.cookies(for: targetURL) ?? []
        let incomingCookieHeaders = request.headerValues(named: "cookie")
        if let mergedCookies = Self.mergeCookieHeaders(incomingHeaders: incomingCookieHeaders, storedCookies: storedCookies) {
            upstreamRequest.setValue(mergedCookies, forHTTPHeaderField: "Cookie")
        }

        let session = currentProxySession()
        let task = session.dataTask(with: upstreamRequest) { [weak self] data, response, error in
            guard let self else {
                connection.cancel()
                return
            }

            guard error == nil, let httpResponse = response as? HTTPURLResponse else {
                self.sendSimpleResponse(
                    on: connection,
                    statusCode: 502,
                    contentType: "application/json; charset=utf-8",
                    body: Data("{\"detail\":\"Upstream API unreachable\"}".utf8)
                )
                return
            }

            var stringHeaders: [String: String] = [:]
            for (rawKey, rawValue) in httpResponse.allHeaderFields {
                if let key = rawKey as? String, let value = rawValue as? String {
                    stringHeaders[key] = value
                }
            }

            let responseCookies = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: targetURL)
            if !responseCookies.isEmpty {
                self.cookieStorage.setCookies(responseCookies, for: targetURL, mainDocumentURL: targetURL)
            }

            let responseBody = request.method.uppercased() == "HEAD" ? Data() : (data ?? Data())
            var outgoingHeaders: [(String, String)] = []

            for (name, value) in stringHeaders {
                let lower = name.lowercased()
                if Self.hopByHopResponseHeaders.contains(lower) {
                    continue
                }
                if lower == "set-cookie" {
                    for rewritten in Self.rewriteSetCookieHeaders(value) {
                        outgoingHeaders.append(("Set-Cookie", Self.sanitizeHeaderValue(rewritten)))
                    }
                    continue
                }
                outgoingHeaders.append((Self.sanitizeHeaderValue(name), Self.sanitizeHeaderValue(value)))
            }

            let contentLengthValue: String
            if request.method.uppercased() == "HEAD",
               let upstreamLen = stringHeaders.first(where: { $0.key.lowercased() == "content-length" })?.value {
                contentLengthValue = Self.sanitizeHeaderValue(upstreamLen)
            } else {
                contentLengthValue = String(responseBody.count)
            }
            outgoingHeaders.append(("Content-Length", contentLengthValue))
            outgoingHeaders.append(("Connection", "close"))

            self.sendRawResponse(
                on: connection,
                statusCode: httpResponse.statusCode,
                headers: outgoingHeaders,
                body: responseBody
            )
        }
        task.resume()
    }

    // MARK: - HTTP Serialization

    private func sendSimpleResponse(
        on connection: NWConnection,
        statusCode: Int,
        contentType: String,
        body: Data
    ) {
        let headers: [(String, String)] = [
            ("Content-Type", contentType),
            ("Content-Length", String(body.count)),
            ("Connection", "close"),
        ]
        sendRawResponse(on: connection, statusCode: statusCode, headers: headers, body: body)
    }

    private func sendRawResponse(
        on connection: NWConnection,
        statusCode: Int,
        headers: [(String, String)],
        body: Data
    ) {
        var head = "HTTP/1.1 \(statusCode) \(Self.reasonPhrase(for: statusCode))\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"

        var payload = Data(head.utf8)
        payload.append(body)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Pure Parsing & Cookie Helpers

    private static func parseRequestHead(_ headData: Data) -> ParsedHead? {
        guard let headText = String(data: headData, encoding: .utf8) else { return nil }
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])

        var headers: [(name: String, value: String)] = []
        var contentLength = 0
        var isChunked = false

        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            headers.append((name: name, value: value))

            let lower = name.lowercased()
            if lower == "content-length" {
                guard let parsed = Int(value), parsed >= 0 else { return nil }
                contentLength = parsed
            } else if lower == "transfer-encoding", value.lowercased().contains("chunked") {
                isChunked = true
            }
        }

        return ParsedHead(
            method: method,
            target: target,
            headers: headers,
            contentLength: contentLength,
            isChunked: isChunked
        )
    }

    static func decodeChunkedBody(_ data: Data) -> ChunkedDecodeResult {
        var result = Data()
        var cursor = data.startIndex

        while true {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                return .incomplete
            }
            guard let sizeLine = String(data: data[cursor..<lineEnd.lowerBound], encoding: .utf8) else {
                return .invalid
            }
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                return .invalid
            }
            cursor = lineEnd.upperBound

            if chunkSize == 0 {
                if cursor == data.endIndex {
                    return .incomplete
                }
                if data[cursor...].starts(with: crlf) {
                    return .complete(result)
                }
                if data.range(of: headerDelimiter, in: cursor..<data.endIndex) != nil {
                    return .complete(result)
                }
                return .incomplete
            }

            guard data.distance(from: cursor, to: data.endIndex) >= chunkSize + 2 else {
                return .incomplete
            }
            let chunkEnd = data.index(cursor, offsetBy: chunkSize)
            result.append(data[cursor..<chunkEnd])
            let trailerEnd = data.index(chunkEnd, offsetBy: 2)
            guard data[chunkEnd..<trailerEnd] == crlf else {
                return .invalid
            }
            cursor = trailerEnd
        }
    }

    static func mergeCookieHeaders(incomingHeaders: [String], storedCookies: [HTTPCookie]) -> String? {
        var order: [String] = []
        var values: [String: String] = [:]

        for header in incomingHeaders {
            for part in header.split(separator: ";") {
                let trimmed = part.trimmingCharacters(in: .whitespaces)
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                if values[name] == nil {
                    order.append(name)
                }
                values[name] = val
            }
        }

        // 云端同步来的会话 Cookie 优先覆盖同名的本地旧值
        for cookie in storedCookies {
            if values[cookie.name] == nil {
                order.append(cookie.name)
            }
            values[cookie.name] = cookie.value
        }

        guard !order.isEmpty else { return nil }
        return order.compactMap { name in
            guard let value = values[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    static func rewriteSetCookieHeaders(_ rawValue: String) -> [String] {
        let individualCookies = splitCombinedSetCookieHeader(rawValue)
        return individualCookies.compactMap { cookieLine in
            let segments = cookieLine.split(separator: ";", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let nameValue = segments.first else { return nil }

            var kept: [String] = [nameValue]
            for attr in segments.dropFirst() {
                let lower = attr.lowercased()
                if lower == "secure" { continue }
                if lower.hasPrefix("domain=") { continue }
                if lower == "samesite=none" {
                    kept.append("SameSite=Lax")
                    continue
                }
                kept.append(attr)
            }
            return kept.joined(separator: "; ")
        }
    }

    private static func splitCombinedSetCookieHeader(_ raw: String) -> [String] {
        var results: [String] = []
        var currentStart = raw.startIndex
        var idx = raw.startIndex

        while idx < raw.endIndex {
            if raw[idx] == "," {
                var lookahead = raw.index(after: idx)
                while lookahead < raw.endIndex && raw[lookahead] == " " {
                    lookahead = raw.index(after: lookahead)
                }
                if startsNewCookieAssignment(in: raw, from: lookahead) {
                    let piece = raw[currentStart..<idx].trimmingCharacters(in: .whitespaces)
                    if !piece.isEmpty {
                        results.append(piece)
                    }
                    currentStart = lookahead
                    idx = lookahead
                    continue
                }
            }
            idx = raw.index(after: idx)
        }

        let tail = raw[currentStart..<raw.endIndex].trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            results.append(tail)
        }
        return results
    }

    private static func startsNewCookieAssignment(in text: String, from start: String.Index) -> Bool {
        var idx = start
        var hasNameChar = false
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "=" {
                return hasNameChar
            }
            if ch == ";" || ch == "," || ch == " " || ch == "\t" {
                return false
            }
            hasNameChar = true
            idx = text.index(after: idx)
        }
        return false
    }

    private static func sanitizeHeaderValue(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    private static func reasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 201: return "Created"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 303: return "See Other"
        case 304: return "Not Modified"
        case 307: return "Temporary Redirect"
        case 308: return "Permanent Redirect"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }
}
