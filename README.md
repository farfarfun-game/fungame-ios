# FunGame iOS Client (`fungame-ios`)

FunGame iOS 客户端基于原生 Swift 5.9 + `WKWebView` + `Network.framework` 构建，提供三个独立的 Xcode Target / 发布变体，覆盖云端在线、本地 UI 加速、以及完全离线体验三种场景。

## 三个发布变体

| 变体 | Scheme / Target | Bundle ID | 显示名称 | `FungameBundleUI` | `FungameOfflineOnly` | 架构说明 |
| --- | --- | --- | --- | :---: | :---: | --- |
| **云端版 (`cloud`)** | `FungameShellCloud` | `com.farfarfun.fungame` | `FunGame 云端版` | `NO` | `NO` | 纯轻量化 WKWebView 壳，零内置前端资源，直连 `FUNGAME_SERVER_ADDRESS`（默认 `https://fungame.farfarfun.com/`）与 Casdoor OIDC 登录。 |
| **本地 UI 版 (`bundled`)** | `FungameShellBundled` | `com.farfarfun.fungame.bundled` | `FunGame 本地UI版` | `YES` | `NO` | 内置编译后的 `WebAssets/`（HTML/JS/CSS/Wasm/离线 JSON），通过纯 Swift `LocalBundleServer`（仅监听 `127.0.0.1` 随机端口）0ms 托管静态资源，并将 `/api/*` 透明反向代理到云端 API；自动完成 Casdoor OIDC 登录跳转与 `WKHTTPCookieStore` 会话同步。 |
| **完全离线版 (`offline`)** | `FungameShellOffline` | `com.farfarfun.fungame.offline` | `FunGame 离线版` | `YES` | `YES` | 完全离线体验版（类似 Steam 离线体验版），内置完整前端与离线活动包；直达 `http://127.0.0.1:<port>/offline`，在 `index.html` 的 `<head>` 同步注入 `window.__FUNGAME_OFFLINE__=true;`，阻断云端/Casdoor 导航，并对 `/api/*` 返回 `503 Service Unavailable`（`Cache-Control: no-store`），零云端依赖。 |

## 工程结构

- `Sources/FungameShellCore/`：无 UIKit 依赖的纯 Swift 核心模块（支持 macOS `swift test` 直接测试）
  - `ServerAddress.swift`：服务器地址解析与同源归一化
  - `NavigationPolicy.swift`：同源 / `bundledOrigin` / Casdoor / 离线模式导航策略与 OIDC URL 改写
  - `LocalBundleServer.swift`：零依赖 loopback HTTP/1.1 静态服务、SPA 回退、`/api/*` 反向代理与离线标记注入
- `App/`：iOS 应用入口（`AppDelegate.swift`、`WebViewController.swift`、`Info.plist`、`Assets.xcassets`）
- `WebAssets/`：供 `FungameShellBundled` 与 `FungameShellOffline` 打包的前端构建产物目录（仓库仅跟踪 `.gitkeep`，发布时从 `fungame-core-releases` 下载 `fungame-web-dist.tar.gz` 解压）
- `Tests/FungameShellCoreTests/`：地址解析、导航策略、路由/Cookie 处理及 loopback HTTP/代理/离线 E2E 单元测试
- `project.yml`：XcodeGen 工程配置（自动生成三套 Target 与 Scheme）

## 本地开发与构建（macOS + Xcode 15/16）

```bash
# 1. 运行 Swift Package 单元测试（无需真机或 Simulator）
swift test

# 2. 准备 WebAssets（构建 Bundled / Offline 时需要，可从 fungame-web/dist 复制）
mkdir -p WebAssets
# cp -R ../fungame-web/dist/* WebAssets/

# 3. 生成 Xcode 工程
brew install xcodegen
xcodegen generate

# 4. 分别构建三个变体（iOS Simulator）
xcodebuild -project FungameShell.xcodeproj -scheme FungameShellCloud   -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
xcodebuild -project FungameShell.xcodeproj -scheme FungameShellBundled -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
xcodebuild -project FungameShell.xcodeproj -scheme FungameShellOffline -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

## 签名与发布说明

- 默认配置在 `Config.xcconfig` 中关闭签名（`CODE_SIGNING_ALLOWED = NO`），无证书即可构建 Simulator `.app` 预览包。
- 正式签名配置请参考 `TODO-signing.md`。GitHub Actions 发布流水线支持通过 Secrets 配置 `IOS_CERT_P12_BASE64`、`IOS_CERT_PASSWORD`、`IOS_TEAM_ID`、`IOS_PROVISION_PROFILE_BASE64`、`IOS_BUNDLED_PROVISION_PROFILE_BASE64` 与 `IOS_OFFLINE_PROVISION_PROFILE_BASE64`，自动产出三套签名 `.ipa`（未配置对应证书时自动降级产出 Simulator `.zip` 预览包）。
