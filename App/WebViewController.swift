import UIKit
import WebKit
import SafariServices
import FungameShellCore

/// WebView 壳控制器：
/// - `bundleUI == false, offlineOnly == false`（cloud）：直接加载云端 `FUNGAME_SERVER_ADDRESS`；
/// - `bundleUI == true, offlineOnly == false`（bundled）：启动 loopback `LocalBundleServer` 托管 `WebAssets/` 并反向代理 `/api/*`，
///   同时在 Casdoor OIDC 登录与回调之间无缝切换并同步 `WKHTTPCookieStore`；
/// - `offlineOnly == true`（offline）：启动离线模式 `LocalBundleServer`，直接加载 `http://127.0.0.1:<port>/offline`，
///   不访问云端 API，不做云端 Cookie 同步与 OIDC 跳转。
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let bundleUI: Bool
    private let offlineOnly: Bool
    private let policy: NavigationPolicy?
    private let localServer: LocalBundleServer?
    private let startURL: URL?
    private let configError: String?
    private var webView: WKWebView!
    private let fallback = UIStackView()
    private let fallbackLabel = UILabel()

    init(rawAddress: String, bundleUI: Bool = false, offlineOnly: Bool = false) {
        let effectiveBundleUI = bundleUI || offlineOnly
        self.bundleUI = effectiveBundleUI
        self.offlineOnly = offlineOnly

        let parsedServer: ServerAddress?
        switch ServerAddress.parse(rawAddress) {
        case .success(let server):
            parsedServer = server
        case .failure:
            parsedServer = offlineOnly ? ServerAddress(scheme: "https", host: "offline.local") : nil
        }

        if let server = parsedServer {
            if effectiveBundleUI {
                if let webDir = Bundle.main.url(forResource: "WebAssets", withExtension: nil) {
                    let serverInstance = LocalBundleServer(
                        distDir: webDir,
                        upstreamServer: server,
                        offlineOnly: offlineOnly
                    )
                    do {
                        let localOrigin = try serverInstance.start()
                        self.localServer = serverInstance
                        self.policy = NavigationPolicy(
                            server: server,
                            bundledOrigin: localOrigin,
                            offlineOnly: offlineOnly
                        )
                        self.startURL = offlineOnly
                            ? localOrigin.url.appendingPathComponent("offline")
                            : localOrigin.url
                        self.configError = nil
                    } catch {
                        serverInstance.stop()
                        self.localServer = nil
                        self.policy = nil
                        self.startURL = nil
                        self.configError = "本地静态服务启动失败:\(error.localizedDescription)"
                    }
                } else {
                    self.localServer = nil
                    self.policy = nil
                    self.startURL = nil
                    self.configError = "未找到内置 WebAssets 目录，请重新构建本地 UI 版本。"
                }
            } else {
                self.localServer = nil
                self.policy = NavigationPolicy(server: server)
                self.startURL = server.url
                self.configError = nil
            }
        } else {
            self.policy = nil
            self.localServer = nil
            self.startURL = nil
            self.configError = "服务器地址配置无效:\"\(rawAddress)\"\n请检查 FUNGAME_SERVER_ADDRESS。"
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        localServer?.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        view.addSubview(webView)

        fallbackLabel.numberOfLines = 0
        fallbackLabel.textAlignment = .center
        let retry = UIButton(type: .system)
        retry.setTitle("重试", for: .normal)
        retry.addTarget(self, action: #selector(load), for: .touchUpInside)
        fallback.axis = .vertical
        fallback.spacing = 16
        fallback.alignment = .center
        fallback.addArrangedSubview(fallbackLabel)
        fallback.addArrangedSubview(retry)
        fallback.isHidden = true
        fallback.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fallback)
        NSLayoutConstraint.activate([
            fallback.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            fallback.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            fallback.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        load()
    }

    @objc private func load() {
        guard let startURL else { showFallback(configError ?? "配置无效", canRetry: false); return }
        fallback.isHidden = true
        webView.isHidden = false
        if bundleUI, !offlineOnly, let localServer {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                DispatchQueue.main.async {
                    localServer.importCookies(cookies)
                    self?.webView.load(URLRequest(url: startURL))
                }
            }
        } else {
            webView.load(URLRequest(url: startURL))
        }
    }

    private func showFallback(_ message: String, canRetry: Bool = true) {
        fallbackLabel.text = message
        fallback.arrangedSubviews.last?.isHidden = !canRetry
        fallback.isHidden = false
        webView.isHidden = true
    }

    // MARK: 导航限制与 OIDC 切换

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isMain = action.targetFrame?.isMainFrame ?? true
        let url = action.request.url

        if !offlineOnly, let oidcURL = policy?.oidcLoginRedirectURL(for: url) {
            decisionHandler(.cancel)
            webView.load(URLRequest(url: oidcURL))
            return
        }

        if !offlineOnly, isMain, let returnURL = policy?.bundledReturnURL(for: url) {
            decisionHandler(.cancel)
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                DispatchQueue.main.async {
                    self?.localServer?.importCookies(cookies)
                    self?.webView.load(URLRequest(url: returnURL))
                }
            }
            return
        }

        switch policy?.decide(url: url, isMainFrame: isMain) ?? .block {
        case .allow: decisionHandler(.allow)
        case .block: decisionHandler(.cancel)
        case .openExternal:
            decisionHandler(.cancel)
            if let url { openExternally(url) }
        }
    }

    /// target=_blank / window.open:同源则在当前 WebView 加载,否则走外部。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        if !offlineOnly, let oidcURL = policy?.oidcLoginRedirectURL(for: url) {
            webView.load(URLRequest(url: oidcURL))
            return nil
        }
        if !offlineOnly, let returnURL = policy?.bundledReturnURL(for: url) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                DispatchQueue.main.async {
                    self?.localServer?.importCookies(cookies)
                    self?.webView.load(URLRequest(url: returnURL))
                }
            }
            return nil
        }
        switch policy?.decide(url: url, isMainFrame: true) ?? .block {
        case .allow: webView.load(action.request)
        case .openExternal: openExternally(url)
        case .block: break
        }
        return nil
    }

    private func openExternally(_ url: URL) {
        if url.scheme == "http" || url.scheme == "https" {
            present(SFSafariViewController(url: url), animated: true)
        } else {
            UIApplication.shared.open(url)
        }
    }

    // MARK: 失败与崩溃兜底

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error)
    }
    private func handleLoadError(_ error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }  // 被导航策略取消,不是故障
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }  // 策略改写重定向导致的帧中断
        showFallback("无法连接到服务器\n\(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()  // WebContent 进程被系统回收/崩溃后重载
    }
}
