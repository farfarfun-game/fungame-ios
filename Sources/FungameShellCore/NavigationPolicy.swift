import Foundation

public enum NavigationDecision: Equatable, Sendable {
    /// 在 WebView 内加载。
    case allow
    /// 交给系统(SFSafariViewController / 系统打开)。
    case openExternal
    /// 直接拒绝。
    case block
}

/// 导航限制:配置的服务主机(协议 + 主机 + 端口同源)、可选本地打包 UI 源(127.0.0.1:<port>)
/// 与 Casdoor HTTPS 登录页(https://id.farfarfun.com:443)留在 WebView 内;
/// 当 `offlineOnly == true` 时仅放行本地 `bundledOrigin`,阻断云端、Casdoor 及外部跳转;
/// 其余 http(s)/mailto/tel 走外部,其余协议与带 userinfo 的主机欺骗 URL 拒绝。
public struct NavigationPolicy: Sendable {
    public static let casdoorHost = "id.farfarfun.com"
    public let server: ServerAddress
    public let bundledOrigin: ServerAddress?
    public let offlineOnly: Bool

    public init(server: ServerAddress, bundledOrigin: ServerAddress? = nil, offlineOnly: Bool = false) {
        self.server = server
        self.bundledOrigin = bundledOrigin
        self.offlineOnly = offlineOnly
    }

    public func decide(url: URL?, isMainFrame: Bool = true) -> NavigationDecision {
        guard let url, let scheme = url.scheme?.lowercased() else { return .block }
        if url.absoluteString == "about:blank" { return .allow }

        if offlineOnly {
            switch scheme {
            case "http", "https":
                if url.user != nil || url.password != nil { return .block }
                return isBundledOrigin(url, scheme: scheme) ? .allow : .block
            default:
                return .block
            }
        }

        switch scheme {
        case "http", "https":
            // 防止 https://good.com@evil.com 之类的主机欺骗
            if url.user != nil || url.password != nil { return .block }
            if matchesOrigin(url, scheme: scheme, origin: server)
                || isBundledOrigin(url, scheme: scheme)
                || isCasdoorOrigin(url, scheme: scheme) {
                return .allow
            }
            // 子 frame 的跨站请求不应弹出系统浏览器,直接拒绝
            return isMainFrame ? .openExternal : .block
        case "mailto", "tel":
            return isMainFrame ? .openExternal : .block
        default:
            return .block
        }
    }

    /// 本地 UI 发起 `/api/auth/oidc/login` 时,改写为云端同路径(保留查询参数),
    /// 让 OIDC 登录与回调在云端主域名原生完成。离线版始终返回 nil。
    public func oidcLoginRedirectURL(for url: URL?) -> URL? {
        guard !offlineOnly,
              let bundledOrigin,
              let url,
              let scheme = url.scheme?.lowercased(),
              url.user == nil,
              url.password == nil,
              matchesOrigin(url, scheme: scheme, origin: bundledOrigin),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path == "/api/auth/oidc/login" else {
            return nil
        }
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        return components.url
    }

    /// 云端完成 OIDC 回调并跳转回页面路由(非 `/api`、非 `/api/*`)时,
    /// 将该页面 URL 映射回本地 `bundledOrigin`,无缝返回内置 UI。离线版始终返回 nil。
    public func bundledReturnURL(for cloudURL: URL?) -> URL? {
        guard !offlineOnly,
              let bundledOrigin,
              let cloudURL,
              let scheme = cloudURL.scheme?.lowercased(),
              cloudURL.user == nil,
              cloudURL.password == nil,
              matchesOrigin(cloudURL, scheme: scheme, origin: server),
              var components = URLComponents(url: cloudURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let path = components.path
        if path == "/api" || path.hasPrefix("/api/") {
            return nil
        }
        components.scheme = bundledOrigin.scheme
        components.host = bundledOrigin.host
        components.port = bundledOrigin.port
        if components.path.isEmpty {
            components.path = "/"
        }
        return components.url
    }

    private func isBundledOrigin(_ url: URL, scheme: String) -> Bool {
        guard let bundledOrigin else { return false }
        return matchesOrigin(url, scheme: scheme, origin: bundledOrigin)
    }

    private func matchesOrigin(_ url: URL, scheme: String, origin: ServerAddress) -> Bool {
        guard let host = url.host?.lowercased(), host == origin.host, scheme == origin.scheme else { return false }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return port == origin.effectivePort
    }

    private func isCasdoorOrigin(_ url: URL, scheme: String) -> Bool {
        guard scheme == "https", let host = url.host?.lowercased(), host == Self.casdoorHost else { return false }
        let port = url.port ?? 443
        return port == 443
    }
}
