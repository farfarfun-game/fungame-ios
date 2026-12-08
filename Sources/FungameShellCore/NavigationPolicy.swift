import Foundation

public enum NavigationDecision: Equatable {
    /// 在 WebView 内加载。
    case allow
    /// 交给系统(SFSafariViewController / 系统打开)。
    case openExternal
    /// 直接拒绝。
    case block
}

/// 导航限制:配置的服务主机(协议 + 主机 + 端口同源)与 Casdoor HTTPS 登录页(https://id.farfarfun.com:443)
/// 留在 WebView 内;其余 http(s)/mailto/tel 走外部,其余协议与带 userinfo 的主机欺骗 URL 拒绝。
public struct NavigationPolicy {
    public static let casdoorHost = "id.farfarfun.com"
    public let server: ServerAddress

    public init(server: ServerAddress) { self.server = server }

    public func decide(url: URL?, isMainFrame: Bool = true) -> NavigationDecision {
        guard let url, let scheme = url.scheme?.lowercased() else { return .block }
        if url.absoluteString == "about:blank" { return .allow }
        switch scheme {
        case "http", "https":
            // 防止 https://good.com@evil.com 之类的主机欺骗
            if url.user != nil || url.password != nil { return .block }
            if isSameOrigin(url, scheme: scheme) || isCasdoorOrigin(url, scheme: scheme) { return .allow }
            // 子 frame 的跨站请求不应弹出系统浏览器,直接拒绝
            return isMainFrame ? .openExternal : .block
        case "mailto", "tel":
            return isMainFrame ? .openExternal : .block
        default:
            return .block
        }
    }

    private func isSameOrigin(_ url: URL, scheme: String) -> Bool {
        guard let host = url.host?.lowercased(), host == server.host, scheme == server.scheme else { return false }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return port == server.effectivePort
    }

    private func isCasdoorOrigin(_ url: URL, scheme: String) -> Bool {
        guard scheme == "https", let host = url.host?.lowercased(), host == Self.casdoorHost else { return false }
        let port = url.port ?? 443
        return port == 443
    }
}
