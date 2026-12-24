# 积木远程 KubeDesk

[English](README.md) | **简体中文**

积木远程（KubeDesk）是开源的远程桌面，端到端加密。可以控制别人的电脑，也可以让别人控制你的，服务器可以自己搭。

> **0.4.0 新功能：离开电脑，手机上接着用。** 安卓手机可以只打开 Mac 上的一个应用，可以接管别的电脑还开着的会话，也可以同时连着几台电脑来回切换；切出去回个消息，回来自动接上。见[用手机控制](#用手机控制)。
>
> 欢迎加入 QQ 群：929963904 · [在 B 站看一分钟演示](https://www.bilibili.com/video/BV1nukozQE2Q/)

![手机只开一个 Mac 应用：左边是书房的 Mac，右边是手机。整个桌面塞进手机时字很小；从应用列表选“笔记”后，它的窗口移到 Mac 上一块看不见的屏幕，铺满手机。弹出键盘打字时，画面跟着上移，正在写的那一行一直看得见。](docs/media/phone-app-short.webp)

示意动画，不是真机录屏。

<!-- 徽章：仓库公开后，在这里加上 CI、发布版本和许可证的徽章。 -->

![画面匹配窗口：在会话的显示器菜单里打开它，然后拖动你的窗口；停手后，对方 Mac 的屏幕就跟着变成同样大小，没有黑边。](docs/media/match-window-compare.webp)

[![积木远程 KubeDesk 的一分钟宣传片（1:04，有配乐）。点击封面，到官网播放。](docs/media/promo-poster.webp)](https://desk.usekube.com/#promo)

[官网和下载](https://desk.usekube.com/) · [文档](https://desk.usekube.com/docs/) · [自建服务器指南](https://desk.usekube.com/docs/self-hosting/)

## 亮点

### 附近设备

**一套键盘鼠标，用几台电脑。** 最多四台电脑组成一组，按它们在桌上的实际位置排好屏幕。鼠标移过屏幕边缘，就到了旁边那台电脑上，键盘也跟过去；移回来就回来了。只传键盘和鼠标，不传画面，所以几台电脑要在同一个网络里能直接连通。Windows 电脑和 Mac 都能把自己的键鼠交出去；Linux 电脑目前只能接收。Mac 上要给辅助功能权限，要把自己的键鼠交出去，还要给输入监控权限。

![键鼠跨屏：一台 Windows 电脑和一台 Mac 并排，只有一套键盘鼠标。光标从 Windows 屏幕右边出去，进到 Mac 上；在键盘上打的字出现在 Mac 的笔记里，然后光标又回到 Windows。](docs/media/kvm-short.webp)

**把平板或手机当副屏。** Windows 电脑或 Mac 可以把安卓平板、手机，或者另一台装了 KubeDesk 的电脑，当成任意一侧多出来的一块屏。把窗口拖过屏幕边缘，就能在那边接着用：点按是单击，可以拖动，双指滚动。Mac 要 macOS 14 或更高版本，并要在“设置 › 被控端安全”里允许虚拟显示器。Windows 电脑要装 KubeDesk 的虚拟显示驱动，第一次使用时在 App 里安装。安装时会在这台电脑上生成一张证书来给驱动签名，签完马上删掉私钥；移除驱动时，证书也一起删掉。

![平板当副屏：平板显示投屏码，Mac 把它加成右侧的一块屏，窗口拖过边缘到了平板上，再用双指滚动。](docs/media/second-screen-short.webp)

**投屏到旁边的屏幕。** 在要显示画面的设备上打开“接收投屏”，它会显示 6 位投屏码和二维码。在你的电脑上，到“附近设备”里选中它，选一块屏或一个窗口，输入投屏码，对方就全屏显示。对方默认只能看，你允许了才能操作。同一账号的设备、以前允许过的设备，可以设成不用码直接投。

![投屏：笔记本在附近设备里选中会议室大屏，选好窗口，输入大屏上显示的码；大屏全屏显示，翻页时同步翻过去。](docs/media/cast-short.webp)

### 远程应用（预览）

在 Windows 或 Mac 上，把另一台 Mac 的应用当本地窗口用，思路和 Windows 的 RemoteApp 一样，只是用的是 Mac 上的应用，比如登录在那台 Mac 上的微信、浏览器、Claude Code 等等。应用的每个窗口都在你的桌面上单独打开，可以拖动、调整大小，和别的窗口并排放，那台 Mac 自己的屏幕保持原样。被控的电脑必须是 Mac（macOS 14 或更高版本），并要先在“设置 › 被控端安全”里允许虚拟显示器。

安卓手机也能用：一个应用铺满整个手机屏幕，见[用手机控制](#用手机控制)。在电脑上，窗口顶部的控件可以[收成一条细条](https://desk.usekube.com/#remote-app-bar)，不挡标题。

![远程应用：左边是你的 Windows 电脑，右边是它控制的 Mac。打开“浏览器”作为第二个远程应用，它的窗口出现在 Windows 桌面上，挨着“笔记”窗口；在 Mac 上，两个应用都在隐藏的舞台屏上，不在它自己的屏幕上。](docs/media/remote-app-short.webp)

### 画面匹配窗口（macOS 被控，实验性）

控制 Mac 时，不用再对着两条黑边：在会话工具栏的显示器菜单里打开“画面匹配窗口”，拖动窗口改变大小，停下后，远程屏幕就跟着变成同样的大小。

被控的 Mac 会新建一块和窗口一样大的虚拟屏，本机屏幕上的窗口先搬到上面，结束或断开后还原。它只用于被控的 Mac（macOS 14 或更高版本），是实验性功能：被控端要先在“设置 › 被控端安全”里允许，默认关闭，还需要辅助功能权限；使用期间被控端一直有提示，可以随时结束。

![打开“画面匹配窗口”后，远端画面两侧的黑边消失；放大窗口一角，可以看到远端屏幕和窗口边缘严丝合缝。](docs/media/match-window-short.webp)

### 外网管理服务器，必须手机扫码批准

从外网打开服务器的管理后台时，页面上只有二维码，没有密码登录。用已登录管理员账号的 KubeDesk 手机 App 扫码：手机上会显示发起登录的 IP 地址和浏览器信息，并警告“批准后，这个浏览器可以管理整个服务端（30 分钟）”，确认两次才批准，浏览器随后进入后台。二维码两分钟内有效，只能用一次；30 分钟后需要重新扫码。

“外网”指不在服务器允许列表里的地方，默认列表是服务器本机和各种内网。批准的手机要登录着管理员账号，并且是在内网登录，或者用两步验证登录的。这是服务器程序自带的做法，自建的服务器也一样，见自建服务器指南的“管理后台”一节。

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

下面四项是 0.4.0 新加的，手机和电脑都要更新到这个版本。

**只开一个 Mac 应用（预览）。** 在主页的设备菜单里选“打开应用”，或者点会话工具栏里的“应用”，这个应用就按手机屏幕的大小排好，铺满屏幕，动图在本页开头。手机横过来，应用跟着变宽；打字时画面跟着光标移动，光标不会被键盘挡住。对被控 Mac 的要求和上面的“远程应用”一样。

**接管别处还开着的会话。** 别的电脑正在用远程应用或画面匹配窗口时，手机一连上就会提示是谁在用。点“接管”，对方断开，换成你用；不想断开对方，就选“一起使用”。要用那台电脑的固定密码连接，或者手机登录的账号就是它所属的账号（服务器也要 0.4.0），并且有键盘和鼠标权限。

![接管：公司的前台电脑还开着家里 Mac 上的笔记。手机连上这台 Mac，看到前台电脑正在使用；在应用列表里点“笔记”，确认“接管并打开”后，前台电脑上显示会话已结束，笔记在手机上打开。](docs/media/takeover-short.webp)

**同时连几台，点一下就换。** 手机最多同时连 4 台电脑，点会话工具栏里的“切换会话”换一台，长按直接回到上一台。没在看的那几台暂停画面和声音，回到主页也不会断开。

![多台切换：一部横放的手机同时连着一台 MacBook、一台前台电脑和一台服务器。手机正显示 Mac 上的待办；从“切换会话”里换到前台电脑，给送货的点了“签到”，再切回 Mac，待办还停在原来的地方。](docs/media/phone-switch-short.webp)

上面两段是示意动画，不是真机录屏。

**切出去再回来，自动接上。** 手机切到别的应用后连接断了，10 分钟内回到 KubeDesk 就会自动接回，不用再输密码。只认原来那部手机，每次断线只能用一次；对方主动断开的不会接回。[在官网看演示](https://desk.usekube.com/#phone-resume)。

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
- **远程桌面：** 多显示器，可以平铺在一个窗口里，也可以每个显示器单独开窗口。多标签、多窗口；在 Windows 上，标题栏和标签栏合成一条。剪贴板同步文本、图片和文件，另有文件传输。远程音频。隐私模式（Windows），让被控端本地屏幕变黑。会话录像在会话工具栏或[命令行](crates/kd-cli/README.md#assistance-commands)里都能用，保存成普通播放器能直接打开的文件：VP8、VP9、AV1 存成 WebM，H.264、H.265 存成分片 MP4，视频和远程音频保持原来的压缩。锁屏、注销、重启后自动重连。远程终端、端口转发和远程唤醒。
- **系统远程桌面：** 在 Windows 或 Mac 上，可以用系统自带的远程桌面打开“我的设备”里的 Windows 电脑，连接走 KubeDesk 的加密通道，对方不用有公网地址。对方要开着远程桌面，管理员要先在管理后台打开“策略 › 权限 › 端口转发”，它默认是关的；在 Mac 上还要先装微软的 Windows App。[在官网看演示](https://desk.usekube.com/#desktop-rdp)。
- **远程应用的细条：** 远程应用窗口顶部的灵动岛可以换成一条细条，鼠标移上去展开，线路变差时颜色和形状会变。在“设置 › 远程应用”里选。
- **被控提示：** 有人连着这台电脑时，窗口的标签栏里一直有“被控中”，点开能看到是谁、连了多久，也可以断开。
- **控制 Mac（实验性）：** 在被控的 Mac 上新建虚拟显示器，切换过去操作。被控端要先允许，见上面的“画面匹配窗口”。
- **智能体接口（可选）：** 被控端可以选择开放给 AI 智能体操作，用的是 MCP 协议。有人操作时，智能体自动暂停。

## 平台支持

| 平台 | 控制别人的电脑 | 被控制 |
| --- | --- | --- |
| Windows | 桌面 App；可使用 Mac 的远程应用（预览） | 桌面 App |
| macOS（Apple 芯片和 Intel） | 桌面 App；可使用另一台 Mac 的远程应用（预览） | 桌面 App；虚拟显示器和“画面匹配窗口”是实验性功能，远程应用是预览功能 |
| Android | App；可单独打开 Mac 上的一个应用（预览） | 实验性 |
| iOS | 即将推出 | 不支持 |
| Linux 桌面 App（x86_64、arm64） | 桌面 App，X11 和 Wayland 桌面都能用 | GNOME Wayland（经系统的远程桌面授权）和 X11 桌面；装 `.deb` 还带后台服务 |
| Linux 命令行 | 命令行 | X11 桌面和命令行 |
| 浏览器 | 网页控制端，不用安装 | 不支持 |

## 下载

在官网的[下载页](https://desk.usekube.com/download/)获取 Windows、macOS、Android 和 Linux 的安装包。安装前请核对页面上公布的 SHA-256。

桌面版 0.1.0 需要手动安装 0.1.1，之后客户端会自动检查更新。

<!-- GitHub Releases：首个版本发布后，在这里放发布页链接。 -->

### Linux 桌面 App

在 [GitHub Releases](https://github.com/suka233/kubedesk/releases) 页面下载下面的文件，`<版本>` 是版本号。每种都有两个 CPU 架构：`x86_64`（Intel、AMD）和 `aarch64`（arm64）；不确定时在终端运行 `uname -m`：

- `KubeDesk-<版本>-linux-x86_64.deb` 和 `KubeDesk-<版本>-linux-aarch64.deb`：适合 Debian、Ubuntu 及衍生版，带后台服务
- `KubeDesk-<版本>-linux-x86_64.AppImage` 和 `KubeDesk-<版本>-linux-aarch64.AppImage`：适合其他发行版，只有 App

用同一个发布里的 `SHA256SUMS.txt` 核对 SHA-256，然后安装（arm64 的文件名里用 `aarch64`）：

```bash
# .deb 包
sudo apt install ./KubeDesk-<版本>-linux-x86_64.deb

# AppImage：加上可执行权限，直接运行
chmod +x KubeDesk-<版本>-linux-x86_64.AppImage
./KubeDesk-<版本>-linux-x86_64.AppImage
```

Ubuntu 22.04 及以上、deepin 25 等较新的发行版可以用（glibc 2.35 及以上）。

- **控制别人的电脑：** X11 和 Wayland 桌面都能用。
- **被控制：** GNOME Wayland 经系统的远程桌面授权。第一次被连时，GNOME 会弹出“远程桌面”框：勾上“允许远程操作”，点“共享”，以后不会再弹。deepin 等 X11 桌面直接可用。
- **后台服务（只有 `.deb` 带）：** 开机自启，App 关着也能接受连接。设好固定密码就可以无人值守，在 X11 登录界面也能连上、远程登录。AppImage 没有这个服务，App 开着时别人才能连接。
- **登录界面和锁屏（实验性，默认关闭）：** 在设置里打开后，通过 DRM 采集 Wayland 登录界面和 GNOME 锁屏。
- **已知限制：** GNOME Wayland 下，当前键盘布局里没有的字符（比如中文）打不出来；登录界面没有声音。
- **更新：** Linux 版不会自己安装更新。有新版本时，App 会提示，并在浏览器里打开下载页；新包的安装方式和第一次一样。

Linux 命令行是另一个程序 `kubedesk`，见[命令行 README](crates/kd-cli/README.md)。

## 自建服务器

### 快速部署

准备一台装有 Docker 和 Docker Compose 的 Linux 服务器。放行 `443/tcp` 和 `443/udp`。在空目录下载两个文件。

```bash
curl -fLO https://raw.githubusercontent.com/suka233/kubedesk/main/deploy/docker/compose.yaml
curl -fL https://raw.githubusercontent.com/suka233/kubedesk/main/deploy/docker/.env.example -o .env
```

用 `vi .env` 打开配置。把 `KUBEDESK_PUBLIC_URL` 和 `KUBEDESK_ADMIN_EMAIL` 改成你的 HTTPS 地址和管理员邮箱。邮箱最长 64 字节。

- 有域名时，填类似 `https://example.com` 的地址。将域名解析到这台服务器，把 `KUBEDESK_TLS_MODE` 改为 `acme`。公网的 TCP 443 要直接到 KubeDesk，证书会自动申请和续期。
- 只有 IP 时，填类似 `https://192.0.2.10` 的地址，保留 `self-signed`。服务器会生成和续期自签证书。

在私密终端执行下面两条命令。Compose 会从 GHCR 拉取对应架构的镜像。

```bash
docker compose up -d
docker compose exec -T server sh -ec 'kubedesk-server --data-dir /data --public-url "$KUBEDESK_PUBLIC_URL" admin create --username "$KUBEDESK_ADMIN_EMAIL" --generate-password'
```

保存输出中的管理员邮箱和密码。打开一次性登录链接进入后台。链接 15 分钟内可用一次。域名模式要等证书签出后再打开。只有 IP 时，浏览器会提示证书不受信任，确认地址是你自己的服务器后点继续。

0.1.2 及以后的 App 和命令行通过服务器身份确认自签证书，无需导入证书。首次连接时，用 `docker compose exec -T server kubedesk-server --data-dir /data key show` 查看服务器指纹，与客户端提示核对后再信任。

可以在 `.env` 中把 `KUBEDESK_VERSION` 设为具体版本，例如 `0.1.2`。

### 使用已有证书

先拉取镜像。从源码构建的步骤见下方自建服务器指南。

```bash
IMAGE=ghcr.io/suka233/kubedesk-server:latest
docker pull "$IMAGE"
```

**创建管理员。** 把 `SERVER_HOST` 和 `ADMIN_EMAIL` 改成实际地址和邮箱。如果只开放 TCP，把 `UDP_PORT` 留空。用 `docker volume inspect "$DATA_VOLUME"` 确认卷名未被占用，在私密终端初始化新卷。

```bash
SERVER_HOST=example.com
TCP_PORT=443
UDP_PORT=443
PUBLISH_IP=
ADMIN_EMAIL=admin@example.com
ADMIN_CIDRS=
CONTAINER=kubedesk-server
DATA_VOLUME=kubedesk-data
DATA_MOUNT="type=volume,source=$DATA_VOLUME,target=/data"

BIND_PREFIX=${PUBLISH_IP:+$PUBLISH_IP:}
PUBLIC_URL="https://$SERVER_HOST"
if [ "$TCP_PORT" != 443 ]; then PUBLIC_URL="$PUBLIC_URL:$TCP_PORT"; fi
PUBLIC_QUIC="$SERVER_HOST:${UDP_PORT:-$TCP_PORT}"
QUIC_PUBLISH=()
if [ -n "$UDP_PORT" ]; then QUIC_PUBLISH=(--publish "${BIND_PREFIX}${UDP_PORT}:8080/udp"); fi
ADMIN_ALLOWLIST=()
if [ -n "$ADMIN_CIDRS" ]; then ADMIN_ALLOWLIST=(--admin-allowlist "$ADMIN_CIDRS"); fi
```

```bash
docker volume create "$DATA_VOLUME"
set +x
set +a
unset ADMIN_PASSWORD
ADMIN_PASSWORD=$(openssl rand -hex 32)
printf '%s\n' "$ADMIN_PASSWORD" | docker run --rm -i --pull never --network none \
  --mount "$DATA_MOUNT" "$IMAGE" \
  --data-dir /data admin create --username "$ADMIN_EMAIL"
```

看到 `Administrator created` 后，在私密终端运行 `printf 'Save this administrator password: %s\n' "$ADMIN_PASSWORD" >/dev/tty`，保存密码，再运行 `unset ADMIN_PASSWORD`。

**用证书启动。** 将 `CERT_DIR` 改成含 `fullchain.pem` 和 `private-key.pem` 的绝对路径，确保容器的 UID 和 GID `65532` 能读取这两个文件。读取检查通过后再执行启动命令。

```bash
CERT_DIR=/path/to/certs
```

```bash
docker run --rm --pull never --network none \
  --mount "type=bind,source=$CERT_DIR,target=/certs,readonly" \
  --entrypoint sh "$IMAGE" -ec \
  'test -r /certs/fullchain.pem && test -r /certs/private-key.pem && echo "TLS files readable"'
```

```bash
docker run -d --pull never --name "$CONTAINER" --restart unless-stopped \
  --cap-drop ALL --security-opt no-new-privileges:true \
  --publish "${BIND_PREFIX}${TCP_PORT}:8080/tcp" "${QUIC_PUBLISH[@]}" \
  --mount "$DATA_MOUNT" \
  --mount "type=bind,source=$CERT_DIR,target=/certs,readonly" \
  "$IMAGE" --data-dir /data --http-listen 0.0.0.0:8080 --web-root /opt/web \
  --public-url "$PUBLIC_URL" --public-quic-address "$PUBLIC_QUIC" \
  --tls-cert /certs/fullchain.pem --tls-key /certs/private-key.pem "${ADMIN_ALLOWLIST[@]}"
```

在私密终端生成一次性登录链接，再用浏览器打开。

```bash
docker exec "$CONTAINER" kubedesk-server --data-dir /data --public-url "$PUBLIC_URL" \
  admin login-link --username "$ADMIN_EMAIL"
```

想交给代理部署，可以复制这句话。

> 请按 [https://raw.githubusercontent.com/suka233/kubedesk/main/docs/deploy-with-an-agent.md](https://raw.githubusercontent.com/suka233/kubedesk/main/docs/deploy-with-an-agent.md) 在我的服务器上部署并验证 KubeDesk，修改前先向我确认部署信息。

[自建服务器指南](https://desk.usekube.com/docs/self-hosting/)涵盖反向代理、自签证书信任、客户端连接、备份和升级。服务器参数见[服务器 README](crates/kd-server/README.md)。[Compose 示例](deploy/docker/compose.example.yaml)用于通过明文 HTTP 试用。

## 从源码构建

### 仓库结构

| 目录 | 内容 |
| --- | --- |
| `crates/` | Rust 核心：协议、加密、传输、会话功能、SDK，以及服务器（`kd-server`）、命令行（`kd-cli`）和 App 用的原生桥接（`kd-flutter`） |
| `apps/desktop/` | macOS、Windows 和 Linux 的 Flutter 桌面 App |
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

## 致谢

感谢 [LINUX DO](https://linux.do/) 社区。

## 许可证

KubeDesk 使用两种许可证：

- 服务器（[`crates/kd-server`](crates/kd-server)）和服务器管理后台（[`apps/web-admin`](apps/web-admin)）使用 [GNU Affero General Public License v3.0 only](crates/kd-server/LICENSE)（AGPL-3.0）。
- 其余部分，包括桌面、手机和网页客户端、SDK 和协议相关的 crate，使用 [Apache License 2.0](LICENSE)。

带有自己 `LICENSE` 文件的目录适用该许可证，其他文件适用根目录的 [`LICENSE`](LICENSE)。Apache 许可的部分除测试外不依赖 AGPL 许可的部分，`just license-boundary` 会检查这一点。

“KubeDesk”名称和标志不在这两种许可证的范围内，见[商标规则](TRADEMARKS.md)（英文）。贡献代码需要先同意[贡献者许可协议](CLA.md)（英文）。
