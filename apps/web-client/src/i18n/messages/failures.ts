import { defineMessages } from "../define";

export const failures = defineMessages({
  en: {
    "failure.details": "Technical details",
    "failure.retry": "Try again",
    "failure.back": "Back to connect",
    "failure.reload": "Reload page",
    "failure.deviceOffline.title": "The device is offline",
    "failure.deviceOffline.body":
      "{id} can't be reached right now. Check that it is switched on, connected to the internet and running KubeDesk, then try again.",
    "failure.deviceNotFound.title": "Device not found",
    "failure.deviceNotFound.body":
      "No device with the ID {id} is registered on this server. Check the ID for typing mistakes.",
    "failure.wrongPassword.title": "Wrong password",
    "failure.wrongPassword.body":
      "The device did not accept this password. Check it and try again. A one-time password stops working once it has been used or refreshed.",
    "failure.passwordRequired.title": "This device needs a password",
    "failure.passwordRequired.body":
      "{id} only accepts connections with its password. Enter the password shown on the device, or set by its owner, and connect again.",
    "failure.denied.title": "The connection was declined",
    "failure.guestInvalid.title": "Guest link expired or already used",
    "failure.guestInvalid.body":
      "This link is no longer valid. Ask the sender to create a new one.",
    "failure.denied.body":
      "The device refused this connection. Its owner declined it, or the device's access rules do not allow remote control from the browser.",
    "failure.approvalTimeout.title": "Nobody approved the connection",
    "failure.approvalTimeout.body":
      "The device asked for confirmation, but no one accepted it in time. Ask the person at the device to accept the request, then try again.",
    "failure.rateLimited.title": "Too many attempts",
    "failure.rateLimited.body":
      "The device is limiting sign-in attempts. Wait a minute before trying again.",
    "failure.unsupportedAuth.title": "Sign-in method not supported",
    "failure.unsupportedAuth.body":
      "The device does not accept this kind of sign-in from a browser. Ask its owner to enable password access, or to approve connections on the device.",
    "failure.verificationCancelled.title": "Connection cancelled",
    "failure.verificationCancelled.body":
      "You stopped before the device was verified, so nothing was connected.",
    "failure.keyChangeRejected.title": "Connection stopped",
    "failure.keyChangeRejected.body":
      "The device's identity key changed and was not trusted, so the connection was stopped to protect you. Confirm the change with the device's owner before trying again.",
    "failure.timeout.title": "The connection timed out",
    "failure.timeout.body":
      "The device or the server did not answer in time. Check your network connection and try again.",
    "failure.serverUnreachable.title": "Can't reach the server",
    "failure.serverUnreachable.body":
      "This page could not talk to the server. Check your network connection and try again. If it keeps failing, the server may be down.",
    "failure.serverTrust.title": "The server's identity could not be verified",
    "failure.serverTrust.body":
      "The server's key is new over an unprotected address, or it has changed since you last used it. Do not continue; contact the server's administrator.",
    "failure.insecureContext.title": "This page needs https",
    "failure.insecureContext.body":
      "Browsers switch off encryption and video features on pages served over plain http. Open this page over https:// instead (http://localhost works for local testing).",
    "failure.policyBlocked.title": "The server blocks the encryption module",
    "failure.policyBlocked.body":
      "The server's Content-Security-Policy does not allow WebAssembly, which KubeDesk needs for end-to-end encryption. Ask the server's administrator to allow 'wasm-unsafe-eval' for this page.",
    "failure.unsupportedBrowser.title": "This browser can't show the screen",
    "failure.unsupportedBrowser.body":
      "KubeDesk needs the browser's WebCodecs video decoder with a format your device supports (VP9, VP8, AV1 or H.264). Try a current version of Chrome, Edge or Safari.",
    "failure.storage.title": "Browser storage is unavailable",
    "failure.storage.body":
      "KubeDesk keeps this browser's identity key and the keys of devices you trust in IndexedDB, which is blocked here. Allow site data for this page, or leave private browsing.",
    "failure.connectionLost.title": "Connection lost",
    "failure.connectionLost.body":
      "The connection to {id} ended unexpectedly. This is usually a network interruption on either side. Try again.",
    "failure.idleTimeout.title": "Disconnected for inactivity",
    "failure.idleTimeout.body":
      "The device ends sessions after a period without activity, as set by its administrator.",
    "failure.protocol.title": "Something went wrong",
    "failure.protocol.body":
      "The connection failed with an unexpected protocol error. Reload the page and try again; if it keeps happening, report the technical details.",
    "failure.ended.title": "Session ended",
    "failure.ended.body": "The connection to {id} was closed.",
    "failure.unknown.title": "Couldn't connect",
    "failure.unknown.body":
      "The connection failed for an unexpected reason. Try again, and share the technical details if it keeps happening.",
    "notFound.title": "Page not found",
    "notFound.body": "There is nothing at this address.",
    "crash.title": "The page ran into a problem",
    "crash.body":
      "Reload to start over. Your passwords are never stored, so you will need to enter them again.",
  },
  zh: {
    "failure.details": "技术详情",
    "failure.retry": "重试",
    "failure.back": "返回连接页",
    "failure.reload": "刷新页面",
    "failure.deviceOffline.title": "设备不在线",
    "failure.deviceOffline.body":
      "目前无法联系到 {id}。请确认它已开机、已联网并正在运行 KubeDesk，然后重试。",
    "failure.deviceNotFound.title": "找不到该设备",
    "failure.deviceNotFound.body": "这台服务器上没有 ID 为 {id} 的设备，请检查 ID 是否输错。",
    "failure.wrongPassword.title": "口令不正确",
    "failure.wrongPassword.body":
      "设备没有接受这个口令，请检查后重试。一次性口令用过或刷新后就会失效。",
    "failure.passwordRequired.title": "此设备需要口令",
    "failure.passwordRequired.body":
      "{id} 只接受带口令的连接。请输入设备上显示的口令（或设备所有者设置的口令）后重新连接。",
    "failure.denied.title": "连接被拒绝",
    "failure.guestInvalid.title": "访客链接已过期或已使用",
    "failure.guestInvalid.body": "链接已失效，请让对方重新生成。",
    "failure.denied.body":
      "设备拒绝了这次连接：可能是设备那边的人拒绝了，或设备的访问规则不允许从浏览器远程控制。",
    "failure.approvalTimeout.title": "没有人确认这次连接",
    "failure.approvalTimeout.body":
      "设备请求了确认，但没有人及时接受。请让设备旁的人接受请求，然后重试。",
    "failure.rateLimited.title": "尝试次数过多",
    "failure.rateLimited.body": "设备限制了登录尝试频率，请等一分钟再试。",
    "failure.unsupportedAuth.title": "不支持这种登录方式",
    "failure.unsupportedAuth.body":
      "设备不接受浏览器使用这种方式登录。请联系设备所有者开启口令访问，或在设备上确认连接。",
    "failure.verificationCancelled.title": "已取消连接",
    "failure.verificationCancelled.body": "你在核对设备之前停止了操作，所以没有建立连接。",
    "failure.keyChangeRejected.title": "连接已中止",
    "failure.keyChangeRejected.body":
      "设备的身份密钥发生了变化且未被信任，为保护你已中止连接。请先向设备所有者确认变化原因，再重试。",
    "failure.timeout.title": "连接超时",
    "failure.timeout.body": "设备或服务器没有及时响应。请检查网络连接后重试。",
    "failure.serverUnreachable.title": "无法连接到服务器",
    "failure.serverUnreachable.body":
      "页面无法与服务器通信。请检查网络后重试；如果一直失败，可能是服务器出了问题。",
    "failure.serverTrust.title": "无法验证服务器身份",
    "failure.serverTrust.body":
      "服务器的密钥是在不受保护的地址上首次出现，或与上次使用时不同。请不要继续，并联系服务器管理员。",
    "failure.insecureContext.title": "此页面需要 https",
    "failure.insecureContext.body":
      "通过普通 http 打开的页面，浏览器会关闭加密和视频相关功能。请改用 https:// 打开本页（本地测试可用 http://localhost）。",
    "failure.policyBlocked.title": "服务器阻止了加密模块",
    "failure.policyBlocked.body":
      "服务器的 Content-Security-Policy 不允许 WebAssembly，而 KubeDesk 的端到端加密需要它。请让服务器管理员为本页放行 'wasm-unsafe-eval'。",
    "failure.unsupportedBrowser.title": "此浏览器无法显示远程画面",
    "failure.unsupportedBrowser.body":
      "KubeDesk 需要浏览器的 WebCodecs 视频解码器，并且设备支持其中一种格式（VP9、VP8、AV1 或 H.264）。请换用较新版本的 Chrome、Edge 或 Safari。",
    "failure.storage.title": "浏览器存储不可用",
    "failure.storage.body":
      "KubeDesk 把本浏览器的身份密钥和你信任的设备密钥保存在 IndexedDB 中，而这里被禁用了。请允许本页保存站点数据，或退出无痕浏览。",
    "failure.connectionLost.title": "连接已断开",
    "failure.connectionLost.body": "与 {id} 的连接意外中断，通常是任一方的网络出现了波动。请重试。",
    "failure.idleTimeout.title": "因长时间无操作已断开",
    "failure.idleTimeout.body": "设备管理员设置了无操作一段时间后结束会话。",
    "failure.protocol.title": "出了点问题",
    "failure.protocol.body":
      "连接因意外的协议错误而失败。请刷新页面后重试；如果反复出现，请反馈技术详情。",
    "failure.ended.title": "会话已结束",
    "failure.ended.body": "与 {id} 的连接已关闭。",
    "failure.unknown.title": "无法连接",
    "failure.unknown.body": "连接因未知原因失败。请重试；如果反复出现，请反馈技术详情。",
    "notFound.title": "找不到页面",
    "notFound.body": "这个地址下没有内容。",
    "crash.title": "页面遇到了问题",
    "crash.body": "刷新后重新开始。口令不会被保存，需要重新输入。",
  },
});
