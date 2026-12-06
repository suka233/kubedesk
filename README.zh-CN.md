# 积木远程 KubeDesk

[English](README.md) | **简体中文**

积木远程（KubeDesk）是开源的远程桌面，端到端加密。可以控制别人的电脑，也可以让别人控制你的，服务器可以自己搭。

<!-- 徽章：仓库公开后，在这里加上 CI、发布版本和许可证的徽章。 -->

![KubeDesk 连接一台电脑：输入 ID，对方允许，远程桌面打开。](docs/media/hero-short.gif)

[![积木远程 KubeDesk 的一分钟宣传片（1:04，有配乐）。点击封面，到官网播放。](docs/media/promo-poster.webp)](https://desk.usekube.com/#promo)

[官网和下载](https://desk.usekube.com/) · [文档](https://desk.usekube.com/docs/) · [自建服务器指南](https://desk.usekube.com/docs/self-hosting/)

## 亮点

### 画面匹配窗口（macOS 被控，实验性）

控制 Mac 时，不用再对着两条黑边：在会话工具栏的显示器菜单里打开“画面匹配窗口”，拖动窗口改变大小，停下后，远程屏幕就跟着变成同样的大小。

被控的 Mac 会新建一块和窗口一样大的虚拟屏，本机屏幕上的窗口先搬到上面，结束或断开后还原。它只用于被控的 Mac（macOS 14 或更高版本），是实验性功能：被控端要先在“设置 › 被控端安全”里允许，默认关闭，还需要辅助功能权限；使用期间被控端一直有提示，可以随时结束。

![打开“画面匹配窗口”后，远端画面两侧的黑边消失；放大窗口一角，可以看到远端屏幕和窗口边缘严丝合缝。](docs/media/match-window-short.webp)

### 外网管理服务器，必须手机扫码批准

从外网打开服务器的管理后台时，页面上只有二维码，没有密码登录。用已登录管理员账号的 KubeDesk 手机 App 扫码：手机上会显示发起登录的 IP 地址和浏览器信息，并警告“批准后，这个浏览器可以管理整个服务端（30 分钟）”，确认两次才批准，浏览器随后进入后台。二维码两分钟内有效，只能用一次；30 分钟后需要重新扫码。

“外网”指不在服务器允许列表里的地方，默认列表是服务器本机和各种内网。批准的手机要登录着管理员账号，并且是在内网登录，或者用两步验证登录的。这是服务器程序自带的做法，自建的服务器也一样，见自建服务器指南的“管理员登录”一节。

![从外网打开管理后台，页面只有二维码；手机 App 扫码，确认来源 IP 和浏览器，批准后浏览器才进入后台。](docs/media/admin-qr-short.webp)

### 多人同时连一台电脑

几个人可以同时连同一台电脑，每人有头像和不同颜色的指针。同一时间只有一人操作，控制权可以随时交接。批注、群聊和语音通话是共享的。

![第二个人加入远程桌面会话，请求控制权并画上批注。每个人有自己颜色的指针。](docs/media/collaboration-short.webp)

### 端到端加密

服务器和中继只转发加密数据，看不到屏幕上的内容。每台设备有自己的身份密钥，对方换了密钥会警告。桌面 App、手机 App 和浏览器网页控制端用的是同一套加密。

![KubeDesk 的桌面 App、手机 App 和网页控制端并排。](docs/media/platforms.png)

### 第一次连接前的防诈骗提醒

从没连过的设备请求控制时，被控端会先弹出防诈骗提醒，“允许”要等 5 秒才能点。控制还需要一次性密码、固定密码或者在被控端本机确认；权限可以逐项开关，也可以只给“仅查看”。

![防诈骗提醒窗口：“允许”按钮倒数 5 秒后才能点击。](docs/media/scam-warning.gif)

### 用手机控制

手机 App 有触控板和直接触控两种模式，双指可以移动画面。工作区可以只显示单个窗口并放大。

![手机 App 控制电脑：触控板模式、直接触控模式和工作区。](docs/media/mobile-touch.gif)

**拇指够得着的滚动条。** 触控板模式下，单指在画面上拖只是移动光标，页面不会跑。要滚动，从屏幕右边的滚动条上起手：一甩带惯性，滚的是光标所在的窗口；两端的箭头轻点滚一小格，长按连续滚，越滚越快。

![手机横屏控制电脑：单指在画面上拖，光标移动，页面不滚；在右边的滚动条上一甩，长文档带着惯性滚过好几屏；再轻点和长按下箭头，分别滚一小格和连续滚动。](docs/media/mobile-scrollbar-short.webp)

### 可以自建

服务器是一个程序，或者一个 Docker 镜像，包含连接、中继、接口、管理后台和网页控制端，客户端只填一个地址。管理后台可以管理和批准设备、查看和断开会话、设置策略、查看审计记录、配置 webhook。

![服务器管理后台的设备页，有一台设备在等待批准。](docs/media/admin-console.png)

## 真实运行的录屏

这是一段真实录屏，不是界面效果图。左边是浏览器里运行的网页控制端，右边是被控端自己的屏幕，两边同时录下来，并排放在一起。设备名、ID 和桌面内容都是演示用的虚构数据。

![真实录屏：左边是网页控制端，右边是被控端自己的屏幕。点开一个窗口、输入文字、拖动窗口，右边的屏幕同步变化。](docs/media/remote-live.gif)

## 更多功能

- **连接：** 自动选择局域网直连、打洞直连或中继。局域网发现可以找出本地网络里的电脑。默认用 QUIC，不通时退回 WebSocket。
- **远程桌面：** 多显示器，可以平铺在一个窗口里，也可以每个显示器单独开窗口。多标签、多窗口。剪贴板同步文本、图片和文件，另有文件传输。远程音频。隐私模式（Windows），让被控端本地屏幕变黑。会话录像在会话工具栏或[命令行](crates/kd-cli/README.md#assistance-commands)里都能用，保存成普通播放器能直接打开的文件：VP8、VP9、AV1 存成 WebM，H.264、H.265 存成分片 MP4，视频和远程音频保持原来的压缩。锁屏、注销、重启后自动重连。远程终端、端口转发和远程唤醒。
- **控制 Mac（实验性）：** 在被控的 Mac 上新建虚拟显示器，切换过去操作。被控端要先允许，见上面的“画面匹配窗口”。
- **智能体接口（可选）：** 被控端可以选择开放给 AI 智能体操作，用的是 MCP 协议。有人操作时，智能体自动暂停。

## 平台支持

| 平台 | 控制别人的电脑 | 被控制 |
| --- | --- | --- |
| Windows | 桌面 App | 桌面 App |
| macOS（Apple 芯片） | 桌面 App | 桌面 App；虚拟显示器和“画面匹配窗口”是实验性功能 |
| Android | App | 实验性 |
| iOS | 即将推出 | 不支持 |
| Linux | 命令行 | X11 桌面和命令行 |
| 浏览器 | 网页控制端，不用安装 | 不支持 |

## 下载

在官网的[下载页](https://desk.usekube.com/download/)获取 Windows、macOS 和 Android 的安装包。安装前请核对页面上公布的 SHA-256。

<!-- GitHub Releases：首个版本发布后，在这里放发布页链接。 -->

## 自建服务器

需要一台装了 Docker 的 Linux 服务器，一个解析到它的域名和这个域名的 TLS 证书（`fullchain.pem` 和 `private-key.pem`），并放行 443/tcp 和 443/udp。在本仓库根目录构建镜像，然后启动：

```sh
docker build --platform linux/amd64 -f deploy/docker/Dockerfile -t kubedesk-server:latest .
```

```sh
docker run -d --name kubedesk-server --restart unless-stopped \
  --cap-drop ALL --security-opt no-new-privileges:true \
  -p 443:8080/tcp -p 443:8080/udp \
  -v kubedesk-data:/data -v /path/to/certs:/certs:ro \
  -e KD_BOOTSTRAP_ADMIN='admin:replace-with-a-long-password' \
  kubedesk-server:latest \
  --data-dir /data --http-listen 0.0.0.0:8080 --web-root /opt/web \
  --public-url https://example.com --public-quic-address example.com:443 \
  --tls-cert /certs/fullchain.pem --tls-key /certs/private-key.pem
```

把 `example.com` 换成你的域名，`/path/to/certs` 换成放证书的目录，管理员密码换成一个很长的密码。`KD_BOOTSTRAP_ADMIN` 只在默认租户还没有任何用户时才会创建管理员；之后要去掉这个变量，就重建容器，启动命令里不再写那一行（数据卷会保留你的账号）。

如果证书是自签的，每个客户端都要先信任它，否则在显示服务器指纹之前就会被拒绝。先用 `curl --cacert` 检查，再把同一份证书导入客户端电脑的系统信任库（指南里写了基于 Debian 的 Linux 的做法）：

```sh
curl -fsS --cacert /path/to/certs/fullchain.pem https://example.com/healthz
curl -fsS --cacert /path/to/certs/fullchain.pem https://example.com/.well-known/kubedesk
```

然后在 App 里把服务器地址填成 `example.com`，核对 App 显示的指纹和 `docker exec kubedesk-server kubedesk-server --data-dir /data key show` 输出的是否一致，再继续。

`deploy/docker/compose.example.yaml` 是一份用来试用服务器的 Compose 示例。它用明文 HTTP，除非设了 `KD_BOOTSTRAP_ADMIN`，否则不会创建管理员；要用 HTTPS，请用上面的命令或指南。

[自建服务器指南](https://desk.usekube.com/docs/self-hosting/)还讲了放在反向代理后面、管理后台和它的登录方式、备份，以及用本地镜像升级。服务器自己的参数见 [`crates/kd-server`](crates/kd-server/README.md)。

## 从源码构建

### 仓库结构

| 目录 | 内容 |
| --- | --- |
| `crates/` | Rust 核心：协议、加密、传输、会话功能、SDK，以及服务器（`kd-server`）、命令行（`kd-cli`）和 App 用的原生桥接（`kd-flutter`） |
| `apps/desktop/` | macOS 和 Windows 的 Flutter 桌面 App |
| `apps/mobile/` | Android 和 iOS 的 Flutter App |
| `apps/web-client/` | 浏览器网页控制端 |
| `apps/web-admin/` | 服务器管理后台 |
| `flutter_packages/` | 共用的 Flutter 包：连接 Rust 核心的桥接、纹理渲染和界面组件库 |
| `packages/` | TypeScript 浏览器 SDK（`web-sdk`）和接口客户端 |
| `config/` | 品牌和构建渠道的配置模板 |
| `deploy/` | 服务器的 Docker 镜像和 Compose 示例，Windows 安装包 |
| `docs/` | 架构和接口文档 |
| `tools/` | 开发工具：演示素材、发布、网络模拟、Linux 和 macOS 辅助脚本 |
| `examples/` | SDK 示例 |

### 工具链

用 rustup 安装 Rust，另需 Node.js 24、pnpm 11.15.0、just 1.59.0 和 cargo-deny 0.20.2。Rust 工具链文件会选定 Rust 1.94.1，并安装 rustfmt、Clippy 以及 Windows 和 WebAssembly 目标。Flutter App 需要 Flutter SDK（3.44.x），原生构建还需要 Cargo、pkg-config、libvpx 和 dav1d；各平台的细节见 [`apps/desktop`](apps/desktop/README.md) 和 [`apps/mobile`](apps/mobile/README.md)。

在仓库根目录运行全部本地检查：

```sh
just ci
```

它会检查 Rust 的格式、Clippy、测试、依赖的安全公告和许可证、两种许可证之间的边界，TypeScript 的 lint、类型、测试和生产依赖许可证，以及 Flutter 的分析和测试。TypeScript 依赖按 `pnpm-lock.yaml` 安装。

### 构建和运行

```sh
cargo build --workspace
cargo run -p kd-server -- --data-dir data --http-listen 127.0.0.1:8080 --public-url http://127.0.0.1:8080
cargo run -p kd-cli --bin kubedesk -- --help
just wasm
```

App 在各自目录里运行，例如 `cd apps/desktop && flutter run -d macos`、`flutter run -d windows`，或者在 `apps/mobile` 里 `flutter run -d <设备>`。`just build-windows` 用 cargo-xwin 交叉编译 `x86_64-pc-windows-msvc`。运行 `just --list` 查看全部命令。

上面的截图和录屏由 [`tools/media`](tools/media/README.md) 里的工具从 App 生成。

模块职责见[架构文档](docs/architecture.md)，贡献流程见 [Contributing](CONTRIBUTING.md)（英文）。

## 许可证

KubeDesk 使用两种许可证：

- 服务器（[`crates/kd-server`](crates/kd-server)）和服务器管理后台（[`apps/web-admin`](apps/web-admin)）使用 [GNU Affero General Public License v3.0 only](crates/kd-server/LICENSE)（AGPL-3.0）。
- 其余部分，包括桌面、手机和网页客户端、SDK 和协议相关的 crate，使用 [Apache License 2.0](LICENSE)。

带有自己 `LICENSE` 文件的目录适用该许可证，其他文件适用根目录的 [`LICENSE`](LICENSE)。Apache 许可的部分除测试外不依赖 AGPL 许可的部分，`just license-boundary` 会检查这一点。

“KubeDesk”名称和标志不在这两种许可证的范围内，见[商标规则](TRADEMARKS.md)（英文）。贡献代码需要先同意[贡献者许可协议](CLA.md)（英文）。
