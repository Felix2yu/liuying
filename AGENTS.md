# AGENTS.md（留影 / liuying）

跨仓库契约以 `Felix2yu/.github` 为准，尤其是 `docs/code-style.md`、`docs/makefile.md`、
`docs/repo-baseline.md`、`docs/dependabot.md`。本仓是自研 Swift 应用，登记名 `liuying`，`lang=swift`。

## 项目概览

留影是 macOS 菜单栏视频下载器（`Package.swift` 声明 macOS 26+，SwiftPM 6.2 清单）：监听
iPhone 快捷指令写入 iCloud Drive 的 `links.txt`，按链接域名路由到内嵌的 `liuying-engine`（Go 二进制）
或 Downie，下载后建视频库并按编码自动 remux。含主应用、CLI `liuyingctl`、macOS 分享扩展
`LiuYingShareExtension` 与核心库 `LiuYingCore`。无 Docker 镜像：`docker` 目标按 `NO_DOCKER` 豁免；
CI 走 `xcode-27` runner（自建 `.github/workflows/ci.yml`），`ci_exempt` 已登记。

## 目录

- `Package.swift` / `Package.resolved`：四个 target（`LiuYingCore`、`liuying`、`liuyingctl`、`LiuYingShareExtension`）
- `Sources/LiuYingCore/`：路由、链接文件、下载、同步、存储（SQLite）、B 站/小红书/推特解析
- `Sources/liuying/`：菜单栏与主界面；`Sources/liuyingctl/`：CLI
- `Sources/LiuYingShareExtension/`：系统分享扩展（`_NSExtensionMain` 入口，勿改链接参数）
- `Tests/LiuYingCoreTests/`：单元测试
- `build-app.sh`：Release 编译、内嵌 `liuying-engine`、组装并签名 `留影.app`
- `tools/`：图标渲染与 TCC 探针工具
- `.swift-format` / `.editorconfig` / `.gitattributes`：格式基线，由 `Felix2yu/.github` 分发，**禁止手改**
- `Makefile`：统一命令入口

## 命令

```bash
make build        # swift build -Xswiftc -disable-sandbox
make dev          # swift run -Xswiftc -disable-sandbox liuying
make test         # swift test -Xswiftc -disable-sandbox（LiuYingCoreTests）
make lint         # 编译期类型检查（swift build）
make lint-strict  # 追加 xcrun swift-format lint -r --strict Sources Tests
make fmt          # xcrun swift-format format -i -r Sources Tests
make app          # ./build-app.sh（需 liuying-engine 源码，默认 ~/Git/liuying-engine）
make clean        # swift package clean
```

- `-Xswiftc -disable-sandbox` 必需：`@Observable` 宏插件在受限 SwiftPM 沙箱里会失败。
- `build-app.sh` 依赖 Go 与 `liuying-engine`；`ENGINE_SRC=/path/to/liuying-engine` 可覆盖默认路径。
- 统一用 `xcrun swift-format`，不要用 `command -v swift-format` 判空。

## Swift 代码约定

- 缩进 4 空格、行宽 120；`NeverForceUnwrap` / `NeverUseForceTry` / `NeverUseImplicitlyUnwrappedOptionals` 已启用。
- `links.txt` 的写入语义是硬约束：只有引擎确实产出文件且链接来自 `links.txt` 时才删对应行，其余行逐字节保留；
  Downie 是异步入队，不删行。改动前先读 `Sources/LiuYingCore/Links` 与对应测试。
- 跨设备去重键写在 `links.txt` 同目录的 `liuying-known-keys.txt`；不要破坏与 iCloud 同步的兼容性。
- 凭据、Cookie、iCloud 路径不写进仓库与测试；测试用临时目录与假引擎/假响应。
- `.app` 必须保持名字 `留影.app`（TCC 按路径登记）；签名身份见 `build-app.sh`，不要改成 ad-hoc 后声称已修复授权。
- 面向用户的文案用自然中文；错误说明发生了什么、该怎么处理。

## 改动后自查

1. `make build`
2. `make test`
3. 新增/修改的 Swift 文件：`xcrun swift-format lint -r --strict Sources Tests` 不应新增告警
4. 改到 `build-app.sh` / 分享扩展时，`make app` 后检查 `.build/release/留影.app` 的 `Contents/PlugIns` 与内嵌引擎
5. 在 `~/Git/.github` 下跑 `python3 scripts/check-repo-hygiene.py liuying` 与
   `python3 scripts/check-repo-baseline.py liuying` 保持全绿

## 不要做

- 不要手改 `.swift-format` / `.editorconfig` / `.gitattributes`。
- 不要提交 `.build/`、`*.app`、`DerivedData/`、`tools/` 的构建产物与真实 `links.txt` / 下载内容。
- 不要把用户 Cookie、B 站/推特/小红书账号信息、签名证书或 iCloud 个人路径写进仓库。
- 不要删除 `Sources/LiuYingShareExtension/Package.swift` 里的 `-e _NSExtensionMain` 链接参数（删了分享菜单会无反应）。
