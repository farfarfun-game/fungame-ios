import Foundation
import Network
import XCTest
@testable import FungameShellCore

final class ServerAddressTests: XCTestCase {
    private func ok(_ s: String) -> ServerAddress? { try? ServerAddress.parse(s).get() }

    func testBareIPDefaultsToHttp() {
        let a = ok("192.168.1.10")
        XCTAssertEqual(a, ServerAddress(scheme: "http", host: "192.168.1.10", port: nil))
        XCTAssertEqual(a?.url.absoluteString, "http://192.168.1.10/")
    }
    func testIPWithPort() { XCTAssertEqual(ok(" 10.0.0.1:8080 ")?.url.absoluteString, "http://10.0.0.1:8080/") }
    func testHttpsHostLowercased() { XCTAssertEqual(ok("HTTPS://Example.COM/")?.url.absoluteString, "https://example.com/") }
    func testErrors() {
        XCTAssertEqual(ServerAddress.parse("  "), .failure(.empty))
        XCTAssertEqual(ServerAddress.parse("ftp://a.com"), .failure(.unsupportedScheme))
        XCTAssertEqual(ServerAddress.parse("http://a.com/x"), .failure(.hasPathOrQuery))
        XCTAssertEqual(ServerAddress.parse("http://a.com?q=1"), .failure(.hasPathOrQuery))
        XCTAssertEqual(ServerAddress.parse("http://u:p@a.com"), .failure(.hasPathOrQuery))
        XCTAssertEqual(ServerAddress.parse("http://a.com:99999"), .failure(.invalid))
        XCTAssertEqual(ServerAddress.parse("http://"), .failure(.invalid))
    }
}

final class NavigationPolicyTests: XCTestCase {
    private func policy(_ s: String, bundled: ServerAddress? = nil, offlineOnly: Bool = false) -> NavigationPolicy {
        NavigationPolicy(server: try! ServerAddress.parse(s).get(), bundledOrigin: bundled, offlineOnly: offlineOnly)
    }
    private func d(_ p: NavigationPolicy, _ u: String, main: Bool = true) -> NavigationDecision {
        p.decide(url: URL(string: u), isMainFrame: main)
    }

    func testSameOriginAllowed() {
        let p = policy("http://10.0.0.1:8080")
        XCTAssertEqual(d(p, "http://10.0.0.1:8080/games/1?x=2"), .allow)
        XCTAssertEqual(d(p, "about:blank"), .allow)
    }
    func testDifferentPortSchemeHostNotSameOrigin() {
        let p = policy("http://10.0.0.1:8080")
        XCTAssertEqual(d(p, "http://10.0.0.1:9090/"), .openExternal)
        XCTAssertEqual(d(p, "https://10.0.0.1:8080/"), .openExternal)
        XCTAssertEqual(d(p, "http://evil.com/"), .openExternal)
        XCTAssertEqual(d(p, "http://10.0.0.1.evil.com:8080/"), .openExternal)
    }
    func testDefaultPortNormalised() {
        XCTAssertEqual(d(policy("http://a.com"), "http://a.com:80/x"), .allow)
        XCTAssertEqual(d(policy("https://a.com:443"), "https://a.com/x"), .allow)
    }
    func testSubframeCrossOriginBlocked() {
        XCTAssertEqual(d(policy("http://a.com"), "http://b.com/", main: false), .block)
    }
    func testOtherSchemes() {
        let p = policy("http://a.com")
        XCTAssertEqual(d(p, "tel:123"), .openExternal)
        XCTAssertEqual(d(p, "javascript:alert(1)"), .block)
        XCTAssertEqual(d(p, "file:///etc/passwd"), .block)
        XCTAssertEqual(p.decide(url: nil), .block)
    }
    func testCasdoorLoginAndCallbackStayInWebView() {
        let p = policy("https://fungame.farfarfun.com")
        XCTAssertEqual(d(p, "https://id.farfarfun.com/login/oauth/authorize?client_id=fungame&state=test"), .allow)
        XCTAssertEqual(d(p, "https://ID.FARFARFUN.COM:443/login"), .allow)
        XCTAssertEqual(d(p, "https://fungame.farfarfun.com/api/auth/oidc/callback?code=test&state=test"), .allow)
    }
    func testCasdoorAllowlistRequiresExactHttpsOrigin() {
        let p = policy("https://fungame.farfarfun.com")
        XCTAssertEqual(d(p, "http://id.farfarfun.com/login"), .openExternal)
        XCTAssertEqual(d(p, "https://id.farfarfun.com:8443/login"), .openExternal)
        XCTAssertEqual(d(p, "https://id.farfarfun.com.evil.test/login"), .openExternal)
        XCTAssertEqual(d(p, "https://other.farfarfun.com/login"), .openExternal)
        XCTAssertEqual(d(p, "https://id.farfarfun.com@evil.test/login"), .block)
        XCTAssertEqual(d(p, "https://evil.test@id.farfarfun.com/login"), .block)
        XCTAssertEqual(d(p, "http://id.farfarfun.com/login", main: false), .block)
    }

    func testBundledOriginAllowExternalAndBlockRules() {
        let local = ServerAddress(scheme: "http", host: "127.0.0.1", port: 54321)
        let p = policy("https://fungame.farfarfun.com", bundled: local)

        XCTAssertEqual(d(p, "http://127.0.0.1:54321/"), .allow)
        XCTAssertEqual(d(p, "http://127.0.0.1:54321/play-level?id=2"), .allow)
        XCTAssertEqual(d(p, "http://127.0.0.1:54321/assets/app.js", main: false), .allow)
        XCTAssertEqual(d(p, "https://fungame.farfarfun.com/api/auth/oidc/callback?code=1"), .allow)
        XCTAssertEqual(d(p, "https://id.farfarfun.com/login"), .allow)

        // 不同端口/协议/主机依然拒绝或走外部
        XCTAssertEqual(d(p, "http://127.0.0.1:9999/"), .openExternal)
        XCTAssertEqual(d(p, "https://127.0.0.1:54321/"), .openExternal)
        XCTAssertEqual(d(p, "http://127.0.0.1:9999/", main: false), .block)
        XCTAssertEqual(d(p, "http://user@127.0.0.1:54321/"), .block)
        XCTAssertEqual(d(p, "https://evil.example/"), .openExternal)
    }

    func testOIDCLoginRedirectURL() {
        let local = ServerAddress(scheme: "http", host: "127.0.0.1", port: 54321)
        let p = policy("https://fungame.farfarfun.com", bundled: local)
        let cloudOnly = policy("https://fungame.farfarfun.com")

        let redirected = p.oidcLoginRedirectURL(
            for: URL(string: "http://127.0.0.1:54321/api/auth/oidc/login?next=%2Fhome&lang=zh")
        )
        XCTAssertEqual(
            redirected?.absoluteString,
            "https://fungame.farfarfun.com/api/auth/oidc/login?next=%2Fhome&lang=zh"
        )

        let noQuery = p.oidcLoginRedirectURL(for: URL(string: "http://127.0.0.1:54321/api/auth/oidc/login"))
        XCTAssertEqual(noQuery?.absoluteString, "https://fungame.farfarfun.com/api/auth/oidc/login")

        XCTAssertNil(p.oidcLoginRedirectURL(for: URL(string: "http://127.0.0.1:54321/api/auth/me")))
        XCTAssertNil(p.oidcLoginRedirectURL(for: URL(string: "https://fungame.farfarfun.com/api/auth/oidc/login")))
        XCTAssertNil(p.oidcLoginRedirectURL(for: URL(string: "http://127.0.0.1:9999/api/auth/oidc/login")))
        XCTAssertNil(cloudOnly.oidcLoginRedirectURL(for: URL(string: "http://127.0.0.1:54321/api/auth/oidc/login")))
        XCTAssertNil(p.oidcLoginRedirectURL(for: nil))
    }

    func testBundledReturnURL() {
        let local = ServerAddress(scheme: "http", host: "127.0.0.1", port: 54321)
        let p = policy("https://fungame.farfarfun.com", bundled: local)
        let cloudOnly = policy("https://fungame.farfarfun.com")

        XCTAssertEqual(
            p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/home?login=ok#top"))?.absoluteString,
            "http://127.0.0.1:54321/home?login=ok#top"
        )
        XCTAssertEqual(
            p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/"))?.absoluteString,
            "http://127.0.0.1:54321/"
        )
        XCTAssertEqual(
            p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com"))?.absoluteString,
            "http://127.0.0.1:54321/"
        )
        XCTAssertEqual(
            p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/api-docs"))?.absoluteString,
            "http://127.0.0.1:54321/api-docs"
        )

        // /api 与 /api/* 必须留在云端
        XCTAssertNil(p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/api")))
        XCTAssertNil(p.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/api/auth/oidc/callback?code=1")))
        // 非 server 源或无 bundledOrigin 时不改写
        XCTAssertNil(p.bundledReturnURL(for: URL(string: "https://id.farfarfun.com/login")))
        XCTAssertNil(p.bundledReturnURL(for: URL(string: "http://127.0.0.1:54321/home")))
        XCTAssertNil(cloudOnly.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/home")))
        XCTAssertNil(p.bundledReturnURL(for: nil))
    }

    func testOfflineOnlyPolicyBlocksCloudAndCasdoorAndDisablesOIDCRedirects() {
        let local = ServerAddress(scheme: "http", host: "127.0.0.1", port: 54321)
        let offline = policy("https://fungame.farfarfun.com", bundled: local, offlineOnly: true)
        let offlineWithoutLocal = policy("https://fungame.farfarfun.com", bundled: nil, offlineOnly: true)

        // 仅放行本地 bundledOrigin 与 about:blank
        XCTAssertEqual(d(offline, "http://127.0.0.1:54321/offline"), .allow)
        XCTAssertEqual(d(offline, "http://127.0.0.1:54321/assets/app.js", main: false), .allow)
        XCTAssertEqual(d(offline, "about:blank"), .allow)

        // 阻断云端、Casdoor、外部链接与其他本地端口
        XCTAssertEqual(d(offline, "https://fungame.farfarfun.com/"), .block)
        XCTAssertEqual(d(offline, "https://fungame.farfarfun.com/api/auth/oidc/login"), .block)
        XCTAssertEqual(d(offline, "https://id.farfarfun.com/login"), .block)
        XCTAssertEqual(d(offline, "https://example.com/"), .block)
        XCTAssertEqual(d(offline, "http://127.0.0.1:9999/offline"), .block)
        XCTAssertEqual(d(offline, "http://user@127.0.0.1:54321/offline"), .block)
        XCTAssertEqual(d(offline, "tel:123"), .block)
        XCTAssertEqual(d(offlineWithoutLocal, "https://fungame.farfarfun.com/"), .block)
        XCTAssertEqual(d(offlineWithoutLocal, "http://127.0.0.1:54321/offline"), .block)

        // 离线版禁用 OIDC 改写与云端回跳
        XCTAssertNil(offline.oidcLoginRedirectURL(for: URL(string: "http://127.0.0.1:54321/api/auth/oidc/login")))
        XCTAssertNil(offline.bundledReturnURL(for: URL(string: "https://fungame.farfarfun.com/home")))
    }
}

final class LocalBundleRouterTests: XCTestCase {
    private var tempRoot: URL!
    private var distDir: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fungame-router-tests-\(UUID().uuidString)", isDirectory: true)
        distDir = tempRoot.appendingPathComponent("dist", isDirectory: true)
        try FileManager.default.createDirectory(
            at: distDir.appendingPathComponent("assets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: distDir.appendingPathComponent("wasm", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("<!doctype html><html><body>OK</body></html>".utf8)
            .write(to: distDir.appendingPathComponent("index.html"))
        try Data("console.log('hi');".utf8)
            .write(to: distDir.appendingPathComponent("assets/app.js"))
        try Data([0x00, 0x61, 0x73, 0x6D])
            .write(to: distDir.appendingPathComponent("wasm/fungame_core.wasm"))
        try Data("self.skipWaiting();".utf8)
            .write(to: distDir.appendingPathComponent("sw.js"))
        try Data("top-secret".utf8)
            .write(to: tempRoot.appendingPathComponent("secret.txt"))
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testStaticFilesMimeTypesAndSPAFallback() {
        let router = LocalBundleRouter(distDir: distDir)
        let resolvedIndex = distDir.appendingPathComponent("index.html").standardizedFileURL.resolvingSymlinksInPath()
        let resolvedJS = distDir.appendingPathComponent("assets/app.js").standardizedFileURL.resolvingSymlinksInPath()
        let resolvedWasm = distDir.appendingPathComponent("wasm/fungame_core.wasm").standardizedFileURL.resolvingSymlinksInPath()

        XCTAssertEqual(router.route(requestPath: "/"), .file(url: resolvedIndex, mimeType: "text/html; charset=utf-8"))
        XCTAssertEqual(router.route(requestPath: "/assets/app.js"), .file(url: resolvedJS, mimeType: "application/javascript; charset=utf-8"))
        XCTAssertEqual(router.route(requestPath: "/wasm/fungame_core.wasm"), .file(url: resolvedWasm, mimeType: "application/wasm"))
        XCTAssertEqual(router.route(requestPath: "/play-level?id=5"), .file(url: resolvedIndex, mimeType: "text/html; charset=utf-8"))
        XCTAssertEqual(router.route(requestPath: "/assets/missing.js"), .notFound)
    }

    func testServiceWorkerBlockedAndPathTraversalRejected() {
        let router = LocalBundleRouter(distDir: distDir)

        XCTAssertEqual(router.route(requestPath: "/sw.js"), .notFound)
        XCTAssertEqual(router.route(requestPath: "/sw.js?v=2"), .notFound)
        XCTAssertEqual(router.route(requestPath: "/../secret.txt"), .forbidden)
        XCTAssertEqual(router.route(requestPath: "/%2e%2e/secret.txt"), .forbidden)
        XCTAssertEqual(router.route(requestPath: "/assets/../../secret.txt"), .forbidden)
        XCTAssertEqual(router.route(requestPath: "/api/../secret.txt"), .forbidden)
    }

    func testAPIRoutesAndCookieHelpers() {
        let router = LocalBundleRouter(distDir: distDir)
        XCTAssertEqual(router.route(requestPath: "/api"), .proxyAPI)
        XCTAssertEqual(router.route(requestPath: "/api/echo?x=1"), .proxyAPI)

        let rewritten = LocalBundleServer.rewriteSetCookieHeaders(
            "sid=abc; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/; Secure; HttpOnly; Domain=.farfarfun.com, csrf=xyz; Domain=fungame.farfarfun.com; Path=/; SameSite=None; Secure"
        )
        XCTAssertEqual(rewritten.count, 2)
        XCTAssertEqual(rewritten[0], "sid=abc; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/; HttpOnly")
        XCTAssertEqual(rewritten[1], "csrf=xyz; Path=/; SameSite=Lax")

        let storedCookie = HTTPCookie(properties: [
            .domain: "127.0.0.1",
            .path: "/",
            .name: "sid",
            .value: "fresh",
        ])!
        let merged = LocalBundleServer.mergeCookieHeaders(
            incomingHeaders: ["sid=stale; theme=dark"],
            storedCookies: [storedCookie]
        )
        XCTAssertEqual(merged, "sid=fresh; theme=dark")
    }

    func testOfflineOnlyRoutingAndInjectOfflineFlag() {
        let offlineRouter = LocalBundleRouter(distDir: distDir, offlineOnly: true)
        XCTAssertEqual(offlineRouter.route(requestPath: "/api"), .offlineAPIBlocked)
        XCTAssertEqual(offlineRouter.route(requestPath: "/api/player/profile"), .offlineAPIBlocked)
        XCTAssertEqual(offlineRouter.route(requestPath: "/../secret.txt"), .forbidden)
        XCTAssertEqual(offlineRouter.route(requestPath: "/sw.js"), .notFound)

        // 1. 标准 <head>
        let withHead = LocalBundleRouter.injectOfflineFlag("<!doctype html><html><head><title>FunGame</title></head><body></body></html>")
        XCTAssertEqual(
            withHead,
            "<!doctype html><html><head><script>window.__FUNGAME_OFFLINE__=true;</script><title>FunGame</title></head><body></body></html>"
        )

        // 2. 带属性与大写 <HEAD lang="zh">
        let withAttrHead = LocalBundleRouter.injectOfflineFlag("<HTML><HEAD lang=\"zh\"><script src=\"app.js\"></script></HEAD></HTML>")
        XCTAssertEqual(
            withAttrHead,
            "<HTML><HEAD lang=\"zh\"><script>window.__FUNGAME_OFFLINE__=true;</script><script src=\"app.js\"></script></HEAD></HTML>"
        )

        // 3. 仅有 </head>
        let withCloseHead = LocalBundleRouter.injectOfflineFlag("<html><title>X</title></head><body></body></html>")
        XCTAssertEqual(
            withCloseHead,
            "<html><title>X</title><script>window.__FUNGAME_OFFLINE__=true;</script></head><body></body></html>"
        )

        // 4. 无 head 标签时前置
        let noHead = LocalBundleRouter.injectOfflineFlag("<!doctype html><html><body>Hi</body></html>")
        XCTAssertEqual(
            noHead,
            "<script>window.__FUNGAME_OFFLINE__=true;</script><!doctype html><html><body>Hi</body></html>"
        )

        // 5. 幂等：已有标记不重复注入
        XCTAssertEqual(LocalBundleRouter.injectOfflineFlag(withHead), withHead)
    }
}

final class LocalBundleServerTests: XCTestCase {
    private final class TestNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

    private final class MockUpstreamServer: @unchecked Sendable {
        private final class StartBox: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private var port: UInt16 = 0
            let semaphore = DispatchSemaphore(value: 0)

            func ready(_ value: UInt16) {
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return }
                done = true
                port = value
                semaphore.signal()
            }

            func takePort() -> UInt16 {
                lock.lock()
                defer { lock.unlock() }
                return port
            }
        }

        private final class ConnBuffer: @unchecked Sendable {
            var data = Data()
            var handled = false
        }

        private let queue = DispatchQueue(label: "com.farfarfun.fungame.mock-upstream")
        private var listener: NWListener?

        func start() throws -> ServerAddress {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let newListener = try NWListener(using: params)
            let box = StartBox()

            newListener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            newListener.stateUpdateHandler = { [weak newListener] state in
                if case .ready = state, let port = newListener?.port?.rawValue {
                    box.ready(port)
                }
            }
            listener = newListener
            newListener.start(queue: queue)
            guard box.semaphore.wait(timeout: .now() + .seconds(5)) == .success else {
                newListener.cancel()
                throw NSError(domain: "MockUpstreamServer", code: 1)
            }
            let boundPort = box.takePort()
            guard boundPort > 0 else {
                newListener.cancel()
                throw NSError(domain: "MockUpstreamServer", code: 2)
            }
            return ServerAddress(scheme: "http", host: "127.0.0.1", port: Int(boundPort))
        }

        func stop() {
            listener?.cancel()
            listener = nil
        }

        private func accept(_ conn: NWConnection) {
            let buf = ConnBuffer()
            conn.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    self?.readMore(conn, buf: buf)
                }
            }
            conn.start(queue: queue)
        }

        private func readMore(_ conn: NWConnection, buf: ConnBuffer) {
            guard !buf.handled else { return }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self, !buf.handled else { return }
                if let data { buf.data.append(data) }
                let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
                guard let range = buf.data.range(of: sep) else {
                    if isComplete || error != nil { conn.cancel() } else { self.readMore(conn, buf: buf) }
                    return
                }
                let headStr = String(data: buf.data[..<range.lowerBound], encoding: .utf8) ?? ""
                let lines = headStr.components(separatedBy: "\r\n")
                let reqParts = (lines.first ?? "").split(separator: " ")
                let method = reqParts.count > 0 ? String(reqParts[0]) : "GET"
                let target = reqParts.count > 1 ? String(reqParts[1]) : "/"
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let contentLength = Int(headers["content-length"] ?? "0") ?? 0
                let bodyData = Data(buf.data[range.upperBound...])
                if bodyData.count < contentLength && !isComplete && error == nil {
                    self.readMore(conn, buf: buf)
                    return
                }
                buf.handled = true
                let exactBody = String(data: bodyData.prefix(contentLength), encoding: .utf8) ?? ""

                if target == "/api/redirect" {
                    let resp = "HTTP/1.1 302 Found\r\nLocation: https://id.farfarfun.com/login\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    return
                }

                let payload: [String: String] = [
                    "method": method,
                    "target": target,
                    "authorization": headers["authorization"] ?? "",
                    "cookie": headers["cookie"] ?? "",
                    "body": exactBody,
                ]
                let jsonData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nSet-Cookie: fungame_sid=abc123; Path=/; HttpOnly; Secure; Domain=127.0.0.1\r\nContent-Length: \(jsonData.count)\r\nConnection: close\r\n\r\n"
                var resp = Data(head.utf8)
                resp.append(jsonData)
                conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private final class HTTPResponseBox: @unchecked Sendable {
        var statusCode: Int = 0
        var headers: [String: String] = [:]
        var body = Data()
        var error: Error?
    }

    private final class RawTCPBox: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            data.append(chunk)
        }

        func markFinished() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            finished = true
            return true
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    private var tempRoot: URL!
    private var distDir: URL!
    private var mockUpstream: MockUpstreamServer!
    private var server: LocalBundleServer!
    private var session: URLSession!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fungame-server-tests-\(UUID().uuidString)", isDirectory: true)
        distDir = tempRoot.appendingPathComponent("dist", isDirectory: true)
        try FileManager.default.createDirectory(
            at: distDir.appendingPathComponent("assets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: distDir.appendingPathComponent("wasm", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("<!doctype html><html><body>FunGame Bundled</body></html>".utf8)
            .write(to: distDir.appendingPathComponent("index.html"))
        try Data("export const ok = true;".utf8)
            .write(to: distDir.appendingPathComponent("assets/app.js"))
        try Data([0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00])
            .write(to: distDir.appendingPathComponent("wasm/fungame_core.wasm"))
        try Data("self.skipWaiting();".utf8)
            .write(to: distDir.appendingPathComponent("sw.js"))
        try Data("should-never-be-served".utf8)
            .write(to: tempRoot.appendingPathComponent("secret.txt"))

        mockUpstream = MockUpstreamServer()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.httpShouldSetCookies = false
        session = URLSession(configuration: sessionConfig, delegate: TestNoRedirectDelegate(), delegateQueue: nil)
    }

    override func tearDownWithError() throws {
        server?.stop()
        mockUpstream?.stop()
        session?.invalidateAndCancel()
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func sendHTTP(
        _ urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil
    ) throws -> HTTPResponseBox {
        let url = try XCTUnwrap(URL(string: urlString))
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let exp = expectation(description: "\(method) \(urlString)")
        let box = HTTPResponseBox()
        session.dataTask(with: req) { data, response, error in
            box.error = error
            if let http = response as? HTTPURLResponse {
                box.statusCode = http.statusCode
                for (k, v) in http.allHeaderFields {
                    if let ks = k as? String, let vs = v as? String {
                        box.headers[ks.lowercased()] = vs
                    }
                }
            }
            box.body = data ?? Data()
            exp.fulfill()
        }.resume()
        wait(for: [exp], timeout: 10)
        if let error = box.error { throw error }
        return box
    }

    private static func receiveAllRaw(
        conn: NWConnection,
        box: RawTCPBox,
        onComplete: @escaping @Sendable () -> Void
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data { box.append(data) }
            if isComplete || error != nil {
                conn.cancel()
                if box.markFinished() {
                    onComplete()
                }
            } else {
                receiveAllRaw(conn: conn, box: box, onComplete: onComplete)
            }
        }
    }

    private func sendRawTCP(port: Int, rawHTTP: String) throws -> String {
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port)))
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "com.farfarfun.fungame.raw-tcp-test")
        let exp = expectation(description: "raw tcp response")
        let box = RawTCPBox()

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: Data(rawHTTP.utf8), completion: .contentProcessed { _ in
                    Self.receiveAllRaw(conn: conn, box: box) {
                        exp.fulfill()
                    }
                })
            case .failed:
                conn.cancel()
                if box.markFinished() {
                    exp.fulfill()
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
        wait(for: [exp], timeout: 10)
        return String(data: box.snapshot(), encoding: .utf8) ?? ""
    }

    func testStaticFilesTraversalAndAPIProxyEndToEnd() throws {
        let upstreamOrigin = try mockUpstream.start()
        let isolatedStorage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? .shared
        server = LocalBundleServer(distDir: distDir, upstreamServer: upstreamOrigin, cookieStorage: isolatedStorage)
        let localOrigin = try server.start()
        let port = try XCTUnwrap(localOrigin.port)
        let base = "http://127.0.0.1:\(port)"

        // 1. Static files & MIME types
        let indexResp = try sendHTTP("\(base)/")
        XCTAssertEqual(indexResp.statusCode, 200)
        XCTAssertEqual(indexResp.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(String(data: indexResp.body, encoding: .utf8), "<!doctype html><html><body>FunGame Bundled</body></html>")

        let jsResp = try sendHTTP("\(base)/assets/app.js")
        XCTAssertEqual(jsResp.statusCode, 200)
        XCTAssertEqual(jsResp.headers["content-type"], "application/javascript; charset=utf-8")
        XCTAssertEqual(String(data: jsResp.body, encoding: .utf8), "export const ok = true;")

        let wasmResp = try sendHTTP("\(base)/wasm/fungame_core.wasm")
        XCTAssertEqual(wasmResp.statusCode, 200)
        XCTAssertEqual(wasmResp.headers["content-type"], "application/wasm")
        XCTAssertEqual(wasmResp.body, Data([0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]))

        // 2. SPA fallback
        let spaResp = try sendHTTP("\(base)/play-level")
        XCTAssertEqual(spaResp.statusCode, 200)
        XCTAssertEqual(spaResp.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(String(data: spaResp.body, encoding: .utf8), "<!doctype html><html><body>FunGame Bundled</body></html>")

        // 3. /sw.js -> 404
        let swResp = try sendHTTP("\(base)/sw.js")
        XCTAssertEqual(swResp.statusCode, 404)

        // 4. Path traversal -> 403 (percent-encoded and raw TCP ..)
        let encodedTraversal = try sendHTTP("\(base)/%2e%2e/secret.txt")
        XCTAssertEqual(encodedTraversal.statusCode, 403)

        let rawTraversal = try sendRawTCP(
            port: port,
            rawHTTP: "GET /../secret.txt HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        )
        XCTAssertTrue(rawTraversal.hasPrefix("HTTP/1.1 403 Forbidden\r\n"), "Unexpected raw response: \(rawTraversal)")

        // 5. Cookie sync + GET /api/echo proxy
        let syncedCookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "127.0.0.1",
            .path: "/",
            .name: "synced_session",
            .value: "xyz789",
        ]))
        server.importCookies([syncedCookie])

        let getAPI = try sendHTTP(
            "\(base)/api/echo?from=ios",
            method: "GET",
            headers: ["Authorization": "Bearer token-get"]
        )
        XCTAssertEqual(getAPI.statusCode, 200)
        let getJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: getAPI.body) as? [String: String])
        XCTAssertEqual(getJSON["method"], "GET")
        XCTAssertEqual(getJSON["target"], "/api/echo?from=ios")
        XCTAssertEqual(getJSON["authorization"], "Bearer token-get")
        XCTAssertTrue((getJSON["cookie"] ?? "").contains("synced_session=xyz789"))

        // Set-Cookie rewritten: Secure and Domain stripped so WKWebView on http://127.0.0.1 accepts it
        let setCookieHeader = try XCTUnwrap(getAPI.headers["set-cookie"])
        XCTAssertTrue(setCookieHeader.contains("fungame_sid=abc123"))
        XCTAssertFalse(setCookieHeader.lowercased().contains("secure"))
        XCTAssertFalse(setCookieHeader.lowercased().contains("domain="))

        // 6. POST /api/echo proxy with JSON body & Authorization header
        let postPayload = #"{"level":7,"score":999}"#
        let postAPI = try sendHTTP(
            "\(base)/api/echo",
            method: "POST",
            headers: [
                "Content-Type": "application/json",
                "Authorization": "Bearer token-post",
            ],
            body: Data(postPayload.utf8)
        )
        XCTAssertEqual(postAPI.statusCode, 200)
        let postJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: postAPI.body) as? [String: String])
        XCTAssertEqual(postJSON["method"], "POST")
        XCTAssertEqual(postJSON["authorization"], "Bearer token-post")
        XCTAssertEqual(postJSON["body"], postPayload)

        // 7. Redirect passed back without auto-following
        let redirectAPI = try sendHTTP("\(base)/api/redirect")
        XCTAssertEqual(redirectAPI.statusCode, 302)
        XCTAssertEqual(redirectAPI.headers["location"], "https://id.farfarfun.com/login")

        // 8. Upstream down -> 502 Bad Gateway
        mockUpstream.stop()
        let badGateway = try sendHTTP("\(base)/api/echo")
        XCTAssertEqual(badGateway.statusCode, 502)
        XCTAssertEqual(String(data: badGateway.body, encoding: .utf8), "{\"detail\":\"Upstream API unreachable\"}")
    }

    func testOfflineOnlyServerInjectsFlagAndBlocksAPIWith503() throws {
        try Data("<!doctype html><html><head><title>FunGame</title></head><body>Offline Shell</body></html>".utf8)
            .write(to: distDir.appendingPathComponent("index.html"))

        let unusedCloud = ServerAddress(scheme: "https", host: "fungame.farfarfun.com")
        server = LocalBundleServer(distDir: distDir, upstreamServer: unusedCloud, offlineOnly: true)
        let localOrigin = try server.start()
        let port = try XCTUnwrap(localOrigin.port)
        let base = "http://127.0.0.1:\(port)"

        // /offline SPA 回退返回注入了 window.__FUNGAME_OFFLINE__=true 的 index.html
        let offlinePage = try sendHTTP("\(base)/offline")
        XCTAssertEqual(offlinePage.statusCode, 200)
        XCTAssertEqual(offlinePage.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(
            String(data: offlinePage.body, encoding: .utf8),
            "<!doctype html><html><head><script>window.__FUNGAME_OFFLINE__=true;</script><title>FunGame</title></head><body>Offline Shell</body></html>"
        )

        // 根路径 / 同样注入离线标记
        let rootPage = try sendHTTP("\(base)/")
        XCTAssertEqual(rootPage.statusCode, 200)
        XCTAssertTrue((String(data: rootPage.body, encoding: .utf8) ?? "").contains("<script>window.__FUNGAME_OFFLINE__=true;</script>"))

        // 非 HTML 静态资源保持原样
        let jsResp = try sendHTTP("\(base)/assets/app.js")
        XCTAssertEqual(jsResp.statusCode, 200)
        XCTAssertEqual(String(data: jsResp.body, encoding: .utf8), "export const ok = true;")

        // /api/* 直接返回 503 Service Unavailable + Cache-Control: no-store，不访问上游
        let apiProfile = try sendHTTP("\(base)/api/player/profile")
        XCTAssertEqual(apiProfile.statusCode, 503)
        XCTAssertEqual(apiProfile.headers["content-type"], "application/json; charset=utf-8")
        XCTAssertEqual(apiProfile.headers["cache-control"], "no-store")
        XCTAssertEqual(String(data: apiProfile.body, encoding: .utf8), "{\"detail\":\"Offline edition\"}")

        let apiPost = try sendHTTP("\(base)/api/auth/login", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(apiPost.statusCode, 503)
        XCTAssertEqual(apiPost.headers["cache-control"], "no-store")
        XCTAssertEqual(String(data: apiPost.body, encoding: .utf8), "{\"detail\":\"Offline edition\"}")
    }
}
