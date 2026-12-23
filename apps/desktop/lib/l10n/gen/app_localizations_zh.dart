// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get signInTitle => '登录';

  @override
  String get signInAction => '登录';

  @override
  String get signInBusy => '正在登录…';

  @override
  String get signInServerLabel => '服务器';

  @override
  String get signInServerNote => '这是设置里的服务器。如果不是你的服务器，请到设置里更换。';

  @override
  String get signInNoAccountNote => '没有账号？KubeDesk 服务器不提供自助注册，账号由服务器管理员创建。不登录也能用 ID 和密码连接。';

  @override
  String get signInNoServerTitle => '请先设置服务器';

  @override
  String get signInNoServerBody => '登录需要先填写服务器地址。';

  @override
  String get signInOpenSettings => '打开设置';

  @override
  String get signInHttpTitle => '当前连接未使用 https';

  @override
  String get signInHttpBody => '仅限局域网或组网内使用。';

  @override
  String get signInUsername => '用户名';

  @override
  String get signInPassword => '密码';

  @override
  String get signInCodeTitle => '输入验证码';

  @override
  String signInCodeBody(String user) {
    return '$user 已开启两步验证。请打开验证器应用，输入 6 位验证码。';
  }

  @override
  String get signInCodeLabel => '验证码';

  @override
  String get signInCodeVerify => '验证';

  @override
  String get signInCodeBusy => '正在验证…';

  @override
  String get signInErrorCredentialsTitle => '账号或密码错误';

  @override
  String get signInErrorCredentialsBody => '请检查后重试。';

  @override
  String get signInErrorCodeTitle => '验证码不正确或已过期';

  @override
  String get signInErrorCodeBody => '请输入验证器应用里当前的 6 位验证码。';

  @override
  String get signInErrorNetworkTitle => '无法连接服务器';

  @override
  String get signInErrorNetworkBody => '请检查网络连接，以及设置里的服务器地址。';

  @override
  String get signInErrorInsecureTitle => '拒绝通过 http 明文登录';

  @override
  String get signInErrorInsecureBody => '这台服务器不在局域网或组网内。请改用 https 地址。';

  @override
  String get signInChangeServer => '到设置里更换服务器';

  @override
  String get signInErrorForbiddenTitle => '这个账号不能在这里登录';

  @override
  String get signInErrorForbiddenBody => '请联系服务器管理员开通权限。';

  @override
  String get signInErrorUnknownTitle => '无法登录';

  @override
  String signInErrorUnknownBody(String code) {
    return '出了点问题（$code），请重试。';
  }

  @override
  String get accountSectionTitle => '账号';

  @override
  String get accountRestoring => '正在恢复账号…';

  @override
  String get accountSignedOutTitle => '未登录';

  @override
  String get accountSignedOutHint => '账号由服务器管理员创建。登录后可以在主页看到你的设备和地址簿，也可以创建访客链接。';

  @override
  String get accountAdminPill => '管理员';

  @override
  String get accountTotpPill => '已开启两步验证';

  @override
  String get accountSignOutAction => '退出登录';

  @override
  String get accountSigningOut => '正在退出…';

  @override
  String accountSignedInToast(String name) {
    return '已登录：$name';
  }

  @override
  String get accountSignedOutToast => '已退出登录';

  @override
  String get accountSignOutFailed => '无法退出登录，请检查网络后重试。';

  @override
  String get accountMenuSettings => '账号设置';

  @override
  String accountMenuTooltip(String name) {
    return '账号：$name';
  }

  @override
  String get signInCaptchaLabel => '图形验证码';

  @override
  String get signInCaptchaHint => '不区分大小写。';

  @override
  String get signInCaptchaRefresh => '换一张';

  @override
  String get signInCaptchaImageLabel => '验证码图片，点按换一张。';

  @override
  String get signInCaptchaLoadFailed => '验证码图片加载失败';

  @override
  String get signInCaptchaNeededTitle => '请输入图形验证码';

  @override
  String get signInCaptchaNeededBody => '多次登录失败，请输入图中的字符后继续。';

  @override
  String get signInCaptchaWrongTitle => '验证码不对';

  @override
  String get signInCaptchaWrongBody => '已换了一张新图，请重新输入。';

  @override
  String get signInLockedTitle => '尝试次数过多';

  @override
  String signInLockedBody(String wait) {
    return '请在 $wait 后再试。';
  }

  @override
  String get signInLockedStatus => '尝试次数过多，登录暂时被暂停。';

  @override
  String get signInLockEnded => '等待结束，可以再试一次了。';

  @override
  String signInWaitSeconds(int n) {
    return '$n 秒';
  }

  @override
  String signInWaitMinutes(int minutes, String seconds) {
    return '$minutes 分 $seconds 秒';
  }

  @override
  String get recentLoginsTitle => '最近登录';

  @override
  String get recentLoginsHint => '这个账号最近的登录记录，最新的在前。';

  @override
  String get recentLoginsOpen => '查看';

  @override
  String get recentLoginsEmpty => '还没有登录记录';

  @override
  String get recentLoginsFailed => '无法加载登录记录';

  @override
  String get recentLoginsUnknownDevice => '未知设备';

  @override
  String get recentLoginsIpUnknown => 'IP 未知';

  @override
  String get loginResultSuccess => '成功';

  @override
  String get loginResultFailure => '失败';

  @override
  String get loginResultCaptchaRequired => '需要验证码';

  @override
  String get loginResultLocked => '冷却';

  @override
  String get loginResultQrApproved => '扫码批准';

  @override
  String get loginResultQrDenied => '扫码拒绝';

  @override
  String get loginResultTotpFailed => '两步验证失败';

  @override
  String get loginMethodPassword => '密码';

  @override
  String get loginMethodTotp => '两步验证';

  @override
  String get loginMethodQr => '扫码';

  @override
  String get loginMethodRefresh => '刷新';

  @override
  String get loginMethodExternal => '外部身份源';

  @override
  String get twoStepTitle => '两步验证';

  @override
  String get twoStepRowOff => '登录时，除了密码，还要输入验证器应用里的验证码。';

  @override
  String get twoStepRowOn => '已开启。登录时需要密码，再加验证器应用里的验证码。';

  @override
  String get twoStepEnableAction => '开启';

  @override
  String get twoStepDisableAction => '关闭';

  @override
  String get twoStepOffTitle => '尚未开启两步验证';

  @override
  String get twoStepOffBody => '开启两步验证后，才能在外网用手机批准管理登录。';

  @override
  String get twoStepOffAction => '立即开启';

  @override
  String get twoStepAgainTitle => '请重新登录以完成设置';

  @override
  String get twoStepAgainBody => '请退出后用「密码 + 验证码」重新登录，之后才能在外网用手机批准管理登录。';

  @override
  String get twoStepAgainAction => '现在重新登录';

  @override
  String get twoStepSetupTitle => '开启两步验证';

  @override
  String get twoStepSetupPreparing => '正在向服务器申请密钥…';

  @override
  String get twoStepSetupFailedTitle => '无法开始设置';

  @override
  String get twoStepStepAdd => '添加到验证器应用';

  @override
  String get twoStepStepConfirm => '输入验证码确认';

  @override
  String get twoStepScanBody =>
      '用验证器应用（如 Google Authenticator、Microsoft Authenticator、1Password）扫描二维码。';

  @override
  String get twoStepManualHint => '无法扫码？在验证器应用里选择「手动输入密钥」，填入这串密钥。';

  @override
  String get twoStepKeyLabel => '密钥';

  @override
  String get twoStepKeyCopy => '复制密钥';

  @override
  String get twoStepKeyCopied => '密钥已复制';

  @override
  String get twoStepQrLabel => '验证器应用的二维码';

  @override
  String get twoStepCodeHint => '验证器应用里当前显示的 6 位数字。';

  @override
  String get twoStepConfirmAction => '确认开启';

  @override
  String get twoStepConfirmBusy => '正在开启…';

  @override
  String get twoStepNewKey => '重新生成密钥';

  @override
  String get twoStepDoneTitle => '已开启';

  @override
  String get twoStepDoneAgainBody => '请退出后用「密码 + 验证码」重新登录，之后才能在外网用手机批准管理登录。';

  @override
  String get twoStepDonePlainBody => '之后登录时，除了密码，还要输入验证器应用里的 6 位验证码。';

  @override
  String get twoStepDoneLater => '稍后';

  @override
  String get twoStepDisableTitle => '关闭两步验证';

  @override
  String get twoStepDisableBody => '关闭后，登录只需要密码，账号会更容易被盗用。';

  @override
  String get twoStepDisableAdminTitle => '手机批准将停用';

  @override
  String get twoStepDisableAdminBody => '你是管理员，关闭后也不能再在外网用手机批准管理登录。';

  @override
  String get twoStepDisableCodeHint => '输入验证器应用里当前的验证码来确认。';

  @override
  String get twoStepDisableConfirm => '确认关闭';

  @override
  String get twoStepDisableBusy => '正在关闭…';

  @override
  String get twoStepDisabledToast => '已关闭两步验证';

  @override
  String get twoStepErrorCodeTitle => '验证码不对';

  @override
  String get twoStepErrorCodeBody => '请输入验证器应用里当前的 6 位验证码。如果这组码刚用过，请等下一组再试。';

  @override
  String get twoStepErrorExpiredTitle => '密钥已过期';

  @override
  String get twoStepErrorExpiredBody => '密钥只在 10 分钟内有效。请重新生成，并在验证器应用里重新添加。';

  @override
  String get twoStepErrorRateTitle => '尝试次数过多';

  @override
  String get twoStepErrorRateBody => '请等几分钟再试。';

  @override
  String get twoStepErrorAlreadyOnTitle => '已经开启';

  @override
  String get twoStepErrorAlreadyOnBody => '这个账号已经开启了两步验证。';

  @override
  String get twoStepErrorNotOnTitle => '两步验证并未开启';

  @override
  String get twoStepErrorNotOnBody => '没有需要关闭的内容。';

  @override
  String get twoStepErrorSignedOutTitle => '登录已失效';

  @override
  String get twoStepErrorSignedOutBody => '请重新登录后再试。';

  @override
  String get twoStepErrorNetworkTitle => '无法连接服务器';

  @override
  String get twoStepErrorNetworkBody => '请检查网络连接后重试。';

  @override
  String get twoStepErrorUntrustedTitle => '当前网络不能开启两步验证';

  @override
  String get twoStepErrorUntrustedBody => '管理员账号要在家里或公司内网开启两步验证，或者请服务器管理员放行一次。';

  @override
  String get twoStepErrorOtherTitle => '出了点问题';

  @override
  String twoStepErrorOtherBody(String code) {
    return '请重试。（$code）';
  }

  @override
  String get myDevicesTab => '我的设备';

  @override
  String get addressBookTab => '地址簿';

  @override
  String get myDevicesSignedOutLead => '不登录也能用 ID 连接。';

  @override
  String get myDevicesSignedOutNote => '账号由服务器管理员创建，登录后同步设备列表。';

  @override
  String get myDevicesRefreshing => '正在刷新…';

  @override
  String get myDevicesLoading => '正在加载你的设备…';

  @override
  String get myDevicesErrorTitle => '无法加载设备列表';

  @override
  String get myDevicesErrorBody => '请检查与服务器的连接，然后重试。';

  @override
  String get myDevicesEmptyTitle => '还没有设备';

  @override
  String get myDevicesEmptyBody => '与这个账号关联的设备会显示在这里。';

  @override
  String get myDevicesThisComputer => '本机';

  @override
  String get myDevicesThisComputerTip => '这就是你正在使用的这台电脑。';

  @override
  String get myDevicesOnline => '在线';

  @override
  String get myDevicesOffline => '离线';

  @override
  String get myDevicesOfflineTip => '设备离线';

  @override
  String myDevicesLastSeen(String time) {
    return '上次在线：$time';
  }

  @override
  String get myDevicesConnect => '连接';

  @override
  String myDevicesShowAll(int count) {
    return '显示全部 $count 项';
  }

  @override
  String get myDevicesShowLess => '收起';

  @override
  String get addressBookSelect => '选择地址簿';

  @override
  String get addressBookNew => '新建地址簿';

  @override
  String get addressBookNameLabel => '名称';

  @override
  String get addressBookNameHint => '例如：办公室';

  @override
  String get addressBookNameRequired => '请输入名称。';

  @override
  String get addressBookCreate => '创建';

  @override
  String get addressBookDelete => '删除这个地址簿';

  @override
  String addressBookDeleteTitle(String name) {
    return '删除「$name」？';
  }

  @override
  String get addressBookDeleteBody => '地址簿及其中的条目会从你的账号中移除，设备本身不受影响。';

  @override
  String get addressBookNoBooksTitle => '还没有地址簿';

  @override
  String get addressBookNoBooksBody => '把常用的设备放在一起，之后一键连接。';

  @override
  String get addressBookCreateFirst => '创建地址簿';

  @override
  String get addressBookEmptyTitle => '这个地址簿里还没有设备';

  @override
  String get addressBookEmptyBody => '添加设备 ID，方便以后连接。';

  @override
  String get addressBookLoadErrorTitle => '无法加载地址簿';

  @override
  String get addressBookAddDevice => '添加设备';

  @override
  String get addressBookAddAction => '添加';

  @override
  String get addressBookEditTitle => '编辑设备';

  @override
  String get addressBookEdit => '编辑';

  @override
  String get addressBookRemove => '移除';

  @override
  String addressBookRemoveTitle(String name) {
    return '移除「$name」？';
  }

  @override
  String get addressBookRemoveBody => '仅从这个地址簿中移除，设备本身不受影响。';

  @override
  String get addressBookMore => '更多操作';

  @override
  String get addressBookConnect => '连接';

  @override
  String get addressBookDeviceIdLabel => '设备 ID';

  @override
  String get addressBookDeviceIdRequired => '请输入设备 ID。';

  @override
  String get addressBookAliasLabel => '别名（可选）';

  @override
  String get addressBookTagsLabel => '标签（可选）';

  @override
  String get addressBookTagsHint => '用逗号分隔，例如：办公，Windows';

  @override
  String get addressBookNoteLabel => '备注（可选）';

  @override
  String get addressBookNoPasswords => '地址簿不会保存任何密码。';

  @override
  String get addressBookExists => '这台设备已经在这个地址簿里了。';

  @override
  String get addressBookInvalid => '请检查填写的内容后重试。';

  @override
  String get addressBookFailed => '无法更新地址簿，请重试。';

  @override
  String get annotateEntry => '批注';

  @override
  String get annotateEntryHint => '在对方的屏幕上画，指给对方看';

  @override
  String get annotateExit => '关闭批注';

  @override
  String get annotateExitHint => '你画的笔迹会消失，鼠标恢复为操作对方的电脑';

  @override
  String get annotateUnavailable => '对方这边暂时不能批注，请稍后再试。';

  @override
  String get annotateBarLabel => '批注工具';

  @override
  String get annotateToolPen => '画笔';

  @override
  String get annotateToolHighlighter => '荧光笔';

  @override
  String get annotateToolArrow => '箭头';

  @override
  String get annotateToolRectangle => '矩形';

  @override
  String get annotateToolEraser => '橡皮擦';

  @override
  String get annotateToolEraserHint => '碰到的整条笔画都会擦掉';

  @override
  String get annotateClear => '清空白板';

  @override
  String get annotateClearHint => '清掉对方屏幕上的所有笔迹，包括别人画的';

  @override
  String get annotateClearMenu => '清空笔迹';

  @override
  String get annotateClearMenuHint => '清掉你画的，或者清掉所有人画的';

  @override
  String get annotateClearMine => '清空我的笔迹';

  @override
  String get annotateClearMineHint => '只擦掉你画的，别人的保留';

  @override
  String get annotateClearAll => '清空全部笔迹';

  @override
  String get annotateClearAllHint => '擦掉所有人的笔迹，包括别人画的';

  @override
  String annotateClearAllOther(String name) {
    return '只有操作者 $name 和本机可以清空全部';
  }

  @override
  String get annotateClearAllLocal => '本机正在操作，只有本机可以清空全部';

  @override
  String get annotateClearAllIdle => '现在没人操作，获取控制后才能清空全部';

  @override
  String get annotateColorMine => '我的颜色';

  @override
  String get annotateColorRed => '红色';

  @override
  String get annotateColorYellow => '黄色';

  @override
  String get annotateColorGreen => '绿色';

  @override
  String get annotateColorBlue => '蓝色';

  @override
  String get annotateColorWhite => '白色';

  @override
  String get annotateWidthThin => '细';

  @override
  String get annotateWidthMedium => '中';

  @override
  String get annotateWidthThick => '粗';

  @override
  String annotateFade(int seconds) {
    return '$seconds 秒后淡出';
  }

  @override
  String annotateFadeHint(int seconds) {
    return '笔迹画完 $seconds 秒后自动消失';
  }

  @override
  String get annotateCloseLabel => '关闭';

  @override
  String get annotateCloseTip => '关闭批注并清掉你画的笔迹（Esc）';

  @override
  String get annotateNoticeCleared => '对方清空了白板，批注已关闭。';

  @override
  String get annotateNoticeClosed => '对方关闭了批注，这边也已关闭。';

  @override
  String get annotateNoticeRevoked => '对方收回了批注权限，批注已关闭。';

  @override
  String get annotateNoticeFailed => '笔迹没能发送给对方，对方可能看不到。';

  @override
  String get annotateNoticeClearDenied => '只有正在操作的人和本机可以清空全部笔迹。';

  @override
  String get annotateNoticeDismiss => '知道了';

  @override
  String inkClearedAll(String name) {
    return '$name 清空了全部笔迹';
  }

  @override
  String hostAnnotationTitle(String name) {
    return '$name 正在批注';
  }

  @override
  String hostAnnotationTitleMany(String name, int others) {
    return '$name 和另外 $others 人正在批注';
  }

  @override
  String get hostAnnotationHint => '批注的笔迹显示在这块屏幕上，点击会穿过笔迹。';

  @override
  String get hostAnnotationClear => '清空所有人的笔迹';

  @override
  String get hostAnnotationClearHint => '清掉屏幕上所有人的笔迹，大家仍可继续画。';

  @override
  String get hostAnnotationClearShort => '清空全部';

  @override
  String get hostAnnotationClose => '关闭批注';

  @override
  String get hostAnnotationCloseShort => '关闭批注';

  @override
  String get hostAnnotationCloseHint => '清掉所有人的笔迹，并停止现有连接的批注。新的连接会重新授权。';

  @override
  String get hostAnnotationFailed => '没有成功，请再试一次。';

  @override
  String appFilesDropCount(int count) {
    return '松开以传送 $count 项';
  }

  @override
  String get appFilesDropDenied => '拖入需要远程输入、文件和剪贴板权限。';

  @override
  String appFilesDropMissing(String missing) {
    return '对方没有开放$missing，所以不能把文件拖到这里。';
  }

  @override
  String get appFilesDropJoin => '、';

  @override
  String get appFilesUploading => '正在传送文件…';

  @override
  String get appFilesPasted => '已向远程应用粘贴文件。';

  @override
  String get appFilesDropFailed => '无法粘贴拖入的文件。';

  @override
  String get appWindowFrontmost => '最前面';

  @override
  String get appWindowUntitled => '未命名窗口';

  @override
  String get windowPickerTitle => '选择要打开的窗口';

  @override
  String windowPickerIntro(String app) {
    return '选择要在这台电脑上打开的「$app」窗口。没选的窗口留在对方电脑上，不会被挪动。';
  }

  @override
  String get windowPickerNewWindow => '新开一个窗口';

  @override
  String get windowPickerNewWindowHint => '在对方电脑上新建，不动对方已有的窗口。';

  @override
  String get windowPickerExisting => '对方电脑上的窗口（可多选）';

  @override
  String get windowPickerRemember => '记住我的选择';

  @override
  String get windowPickerOpen => '打开';

  @override
  String get windowPickerEmptyTitle => '没有可以打开的窗口';

  @override
  String get windowPickerEmptyBody => '这个应用在对方电脑上没有打开的窗口。';

  @override
  String appWindowOpeningLabel(String app) {
    return '正在打开 $app 的窗口';
  }

  @override
  String get appWindowOpeningSlow => '对方电脑响应较慢，正在等待画面…';

  @override
  String get appWindowOpeningFailed => '没能打开这个窗口';

  @override
  String get appIslandNewWindow => '新开一个窗口';

  @override
  String get appIslandNewWindowHint => '在对方电脑上新建一个窗口并带到这里，不动它已有的窗口。';

  @override
  String appIslandOtherWindows(int count) {
    return '其他窗口（$count）';
  }

  @override
  String appWindowOpenFailed(String reason) {
    return '没能打开窗口：$reason';
  }

  @override
  String get appWindowOpeningMore => '正在打开窗口…';

  @override
  String get appWindowFailNotFound => '找不到这个窗口';

  @override
  String get appWindowFailCapture => '对方电脑无法采集这个窗口的画面';

  @override
  String get appWindowFailEncode => '对方电脑无法编码这个窗口的画面';

  @override
  String get appWindowFailDecode => '这个窗口的画面无法解码';

  @override
  String get appWindowFailTexture => '这个窗口的画面无法显示';

  @override
  String get appWindowFailUnavailable => '这个窗口的画面暂时不可用';

  @override
  String get appIslandLabel => '窗口控制';

  @override
  String appIslandStatusSharp(int fps) {
    return '$fps 帧 · 清晰';
  }

  @override
  String appIslandStatusBackground(int fps) {
    return '$fps 帧 · 后台';
  }

  @override
  String appIslandStatusHidden(int fps) {
    return '$fps 帧 · 隐藏';
  }

  @override
  String get appIslandStatusWaiting => '等待画面';

  @override
  String get appIslandStatusNoPicture => '没有画面';

  @override
  String get appIslandStatusPoor => '线路较差';

  @override
  String get appIslandStatusReconnecting => '正在重连…';

  @override
  String get appIslandStatusLost => '已断开';

  @override
  String get appIslandHintMove => '按住可移动窗口，点击展开';

  @override
  String get appIslandHintClick => '点击展开';

  @override
  String get appIslandHintMaximize => '按住可移动窗口，双击最大化';

  @override
  String get appIslandHintRestore => '按住可移动窗口，双击还原';

  @override
  String get appIslandMore => '更多';

  @override
  String get appIslandMoreHint => '按 Ctrl+Alt+Shift+T 可以用键盘打开这个菜单。';

  @override
  String get appIslandCloseHint => '只关闭这个窗口，应用在对方电脑上继续运行。';

  @override
  String get appIslandRefresh => '刷新画面';

  @override
  String get appIslandRefreshHint => '请对方电脑把整个画面重新发送一次。';

  @override
  String get appIslandStyle => '灵动岛样式';

  @override
  String get appIslandStyleCapsule => '胶囊';

  @override
  String get appIslandStyleBar => '细条';

  @override
  String get appIslandPosition => '灵动岛位置';

  @override
  String get appIslandDockLeft => '靠左';

  @override
  String get appIslandDockCenter => '居中';

  @override
  String get appIslandDockRight => '靠右';

  @override
  String appIslandCloseAll(String app) {
    return '关闭 $app 的所有窗口';
  }

  @override
  String get appIslandCloseAllHint => '关闭这个应用在这台电脑上的所有窗口。应用在对方电脑上继续运行，它的窗口会回到对方的屏幕上。';

  @override
  String appIslandQuit(String app) {
    return '退出 $app';
  }

  @override
  String get appIslandQuitHint => '让对方电脑上的应用真正退出，和在那边按 Cmd+Q 一样。有未保存的内容时，应用会自己询问。';

  @override
  String appIslandMeasuredFps(int fps) {
    return '实际 $fps 帧/秒';
  }

  @override
  String get sessionPermView => '查看屏幕';

  @override
  String get sessionPermInput => '键盘和鼠标';

  @override
  String get sessionPermClipboardRead => '读取剪贴板';

  @override
  String get sessionPermClipboardWrite => '写入剪贴板';

  @override
  String get sessionPermFileRead => '读取文件';

  @override
  String get sessionPermFileWrite => '写入文件';

  @override
  String get sessionPermAnnotation => '批注';

  @override
  String get sessionPermAudio => '声音';

  @override
  String get sessionPermRestart => '锁屏、注销、重启';

  @override
  String get sessionPermPrivacy => '隐私模式';

  @override
  String get sessionPermChat => '聊天';

  @override
  String get sessionPermTerminal => '终端';

  @override
  String get sessionPermTunnel => '端口转发';

  @override
  String get cameraMenuEntry => '查看摄像头';

  @override
  String get cameraMenuEntryHint => '在单独的标签页里查看对方电脑的摄像头。';

  @override
  String get cameraMenuEntryOpen => '摄像头已经在单独的标签页里打开，点按可以切换过去。';

  @override
  String cameraTabTitle(String name) {
    return '摄像头 · $name';
  }

  @override
  String cameraDeviceFallback(int number) {
    return '摄像头 $number';
  }

  @override
  String cameraPickerTitle(String name) {
    return '$name 的摄像头';
  }

  @override
  String get cameraPickerIntro => '选择要查看的摄像头。每次打开都需要对方同意。只有画面，没有声音；要说话请用语音通话。';

  @override
  String get cameraPickerLoading => '正在查询对方的摄像头…';

  @override
  String get cameraPickerEmptyTitle => '没有找到摄像头';

  @override
  String get cameraPickerEmptyBody => '对方这台电脑没有可用的摄像头，或者摄像头没有接上。';

  @override
  String get cameraPickerError => '没能列出对方电脑的摄像头。';

  @override
  String get cameraPickerPolicy => '对方电脑的管理员策略不允许查看摄像头。';

  @override
  String cameraResolutionUpTo(String size) {
    return '最高 $size';
  }

  @override
  String get cameraRequestFailed => '没能发出查看摄像头的请求。';

  @override
  String get cameraPageSwitch => '切换摄像头';

  @override
  String get cameraPageClose => '关闭摄像头';

  @override
  String get cameraPageLive => '对方电脑的摄像头';

  @override
  String get cameraPageRequesting => '正在发出请求…';

  @override
  String cameraPageWaiting(String name) {
    return '等待 $name 同意…';
  }

  @override
  String get cameraPageWaitingHint => '对方的屏幕上会弹出确认。30 秒没有回应就会自动取消。';

  @override
  String get cameraPageStarting => '正在打开摄像头…';

  @override
  String get cameraPageStartingHint => '如果对方的系统询问 KubeDesk 能否使用摄像头，需要对方在那边选择允许。';

  @override
  String get cameraPageNoPicture => '等待第一帧画面…';

  @override
  String get cameraPageClosedTitle => '摄像头已关闭';

  @override
  String get cameraPageClosedBody => '重新选择一个摄像头就可以再看，需要对方再次同意。';

  @override
  String get cameraPageChoose => '选择摄像头';

  @override
  String get cameraPageAskAgain => '重新请求';

  @override
  String get cameraPageEndedTitle => '连接已结束';

  @override
  String get cameraPageEndedBody => '无法再查看对方的摄像头，可以关闭这个标签页。';

  @override
  String get cameraFailDeniedTitle => '对方拒绝了';

  @override
  String cameraFailDeniedBody(String name) {
    return '$name 没有同意让你查看摄像头。';
  }

  @override
  String get cameraFailPermissionTitle => '对方没有给 KubeDesk 摄像头权限';

  @override
  String cameraFailPermissionBody(String name) {
    return '$name 的系统还没有允许 KubeDesk 使用摄像头。请对方在系统设置里允许（macOS：隐私与安全性 > 摄像头；Windows：设置 > 隐私和安全性 > 相机），然后再请求一次。';
  }

  @override
  String get cameraFailBusyTitle => '摄像头被别的程序占用';

  @override
  String get cameraFailBusyBody => '请对方关闭正在使用摄像头的程序（比如视频会议），然后再请求一次。';

  @override
  String get cameraFailRevokedTitle => '对方关掉了摄像头';

  @override
  String cameraFailRevokedBody(String name) {
    return '$name 在自己的电脑上关闭了摄像头，或收回了权限。再次查看需要对方重新同意。';
  }

  @override
  String get cameraFailNotFoundTitle => '找不到这个摄像头';

  @override
  String get cameraFailNotFoundBody => '它可能被拔掉或停用了，换一个摄像头试试。';

  @override
  String get cameraFailPolicyTitle => '摄像头被管理员策略禁用';

  @override
  String cameraFailPolicyBody(String name) {
    return '$name 的管理员策略不允许查看摄像头。';
  }

  @override
  String get cameraFailTimeoutTitle => '对方没有回应';

  @override
  String cameraFailTimeoutBody(String name) {
    return '$name 没有及时回应。等对方在电脑前时再请求一次。';
  }

  @override
  String get cameraFailUnavailableTitle => '现在无法查看摄像头';

  @override
  String get cameraFailUnavailableBody => '连接发生了变化，或者对方暂时不支持。';

  @override
  String get cameraFailTitle => '摄像头出错了';

  @override
  String get cameraFailBody => '对方电脑打开摄像头时出了问题。可以重试，或者换一个摄像头。';

  @override
  String get chatEmptyTitle => '还没有消息';

  @override
  String get chatEmptyBody => '在这里发送的消息只有本次会话的对方能看到。';

  @override
  String get chatComposerHint => '输入消息…';

  @override
  String get chatComposerShortcut => '回车发送，Shift+回车换行';

  @override
  String get chatSend => '发送';

  @override
  String get chatToday => '今天';

  @override
  String get chatYesterday => '昨天';

  @override
  String get chatNewMessages => '有新消息';

  @override
  String get chatSendFailed => '消息没有发出，请重试。';

  @override
  String get chatFromYou => '我';

  @override
  String chatIncomingPreview(String name, String text) {
    return '$name：$text';
  }

  @override
  String get chatIncomingOpen => '打开聊天';

  @override
  String get chatGroupTitle => '群聊';

  @override
  String chatGroupLabel(int count) {
    return '群聊，$count 人';
  }

  @override
  String get chatGroupEmptyBody => '这里的消息会发给所有连着这台电脑的人。';

  @override
  String get chatBeforeJoin => '你加入之前的消息不会显示';

  @override
  String get chatRateLimited => '发送太快了，请稍后再发';

  @override
  String get collabButtonLabel => '参与者';

  @override
  String collabButtonTip(int count) {
    return '参与者：$count 人\n第一个头像是你';
  }

  @override
  String collabPanelTitle(int count) {
    return '协作 $count 人';
  }

  @override
  String get collabYouTag => '你';

  @override
  String get collabRoleOperating => '正在操作';

  @override
  String get collabRoleLocked => '已锁定控制';

  @override
  String get collabRoleViewing => '观看';

  @override
  String get collabRoleLocal => '本机';

  @override
  String get collabRoleLocalOperating => '本机正在操作';

  @override
  String get collabRoleAgent => '智能体';

  @override
  String get collabRoleAgentOperating => '智能体正在操作';

  @override
  String get collabRoleRequesting => '正在请求控制';

  @override
  String collabAvatarLabel(String name, String role) {
    return '$name，$role';
  }

  @override
  String collabStackLabel(String names) {
    return '参与者：$names';
  }

  @override
  String collabStackMore(int count) {
    return '以及另外 $count 人';
  }

  @override
  String collabStatusOperating(String name) {
    return '$name 正在操作';
  }

  @override
  String collabStatusLocked(String name) {
    return '$name 锁定了控制';
  }

  @override
  String get collabStatusLocal => '本机正在操作';

  @override
  String get collabMineLocked => '你锁定了控制';

  @override
  String get collabLockMine => '锁定我的控制';

  @override
  String get collabUnlockMine => '解锁';

  @override
  String get collabGiveBack => '交还控制';

  @override
  String get collabRequest => '请求控制';

  @override
  String get collabTakeControl => '获取控制';

  @override
  String get collabCancelRequest => '取消';

  @override
  String collabWaiting(String name) {
    return '等待 $name 同意…';
  }

  @override
  String get collabHintMineAuto => '你正在操作。你停手片刻后，别人点击即可接手。';

  @override
  String get collabHintMineLocked => '你的控制已锁定，其他人只能向你请求。';

  @override
  String get collabHintOperatorAuto => '对方停手后，点击画面即可接手。';

  @override
  String collabHintLocked(String name) {
    return '$name 锁定了控制，需要对方同意后才能操作。';
  }

  @override
  String get collabHintLocal => '本机正在操作，远程操作已暂停，本机停手后自动恢复。';

  @override
  String get collabHintIdle => '现在没有人在操作。';

  @override
  String get collabHintNoInput => '你可以观看和指示，不能操作。';

  @override
  String get collabActionFailed => '操作没有成功，请重试。';

  @override
  String collabRequestCard(String name) {
    return '$name 请求控制';
  }

  @override
  String get collabRequestCardHint => '同意后，你将不再操作。';

  @override
  String get collabAllow => '同意';

  @override
  String get collabDecline => '拒绝';

  @override
  String collabRequestRejected(String name) {
    return '$name 拒绝了你的请求';
  }

  @override
  String get collabYouAreOperating => '你现在可以操作了';

  @override
  String collabJoinedOne(String name) {
    return '$name 加入了';
  }

  @override
  String collabJoinedTwo(String first, String second) {
    return '$first、$second 加入了';
  }

  @override
  String collabJoinedMany(String first, String second, int rest) {
    return '$first、$second 和另外 $rest 人加入了';
  }

  @override
  String collabLeftOne(String name) {
    return '$name 离开了';
  }

  @override
  String collabLeftTwo(String first, String second) {
    return '$first、$second 离开了';
  }

  @override
  String collabLeftMany(String first, String second, int rest) {
    return '$first、$second 和另外 $rest 人离开了';
  }

  @override
  String collabBlockedOperating(String name) {
    return '$name 正在操作，停手后点击即可接手';
  }

  @override
  String get collabBlockedLocal => '本机正在操作，停手后点击即可接手';

  @override
  String collabBlockedLocked(String name) {
    return '$name 锁定了控制';
  }

  @override
  String get collabBlockedWaiting => '已发出请求';

  @override
  String collabPointerOnDisplay(String name, int number) {
    return '$name 在显示器 $number';
  }

  @override
  String get collabCursorOwnerLocal => '本机';

  @override
  String get collabRestrictedWhy => '多人协作时由正在操作的人使用';

  @override
  String collabPowerOthers(int count) {
    return '这会断开其他 $count 人的连接。';
  }

  @override
  String collabActionMatchWindow(String name) {
    return '$name 调整了画面匹配';
  }

  @override
  String collabActionVirtualDisplay(String name) {
    return '$name 调整了虚拟显示器';
  }

  @override
  String collabActionSwitchDirection(String name) {
    return '$name 互换了控制方向';
  }

  @override
  String collabActionLockScreen(String name) {
    return '$name 锁定了屏幕';
  }

  @override
  String collabActionLogout(String name) {
    return '$name 注销了这台电脑';
  }

  @override
  String collabActionRestart(String name) {
    return '$name 重启了这台电脑';
  }

  @override
  String get hostCollabReclaim => '收回';

  @override
  String get hostCollabReclaimTip => '把控制权收回到这台电脑';

  @override
  String get hostCollabUnlock => '解锁';

  @override
  String get hostCollabUnlockTip => '解除锁定，对方停手后别人可以接手';

  @override
  String get hostCollabTransfer => '转交控制';

  @override
  String hostCollabTransferTip(String name) {
    return '把控制权转交给 $name';
  }

  @override
  String get hostCollabTransferNoInput => '这个人没有操作权限';

  @override
  String get hostCollabActionFailed => '操作没有成功，请重试。';

  @override
  String hostCollabOnlineOne(String name) {
    return '已有 $name 在控制这台电脑';
  }

  @override
  String hostCollabOnlineTwo(String first, String second) {
    return '已有 $first、$second 在控制这台电脑';
  }

  @override
  String hostCollabOnlineMany(String first, String second, int rest) {
    return '已有 $first、$second 和另外 $rest 人在控制这台电脑';
  }

  @override
  String get hostCollabOnlineHint => '新连上的人会先看到画面和其他人的指针，正在操作的人停手后才能接手。你随时可以在控制窗口里收回控制。';

  @override
  String get collabPlatformCli => '命令行';

  @override
  String get collabYouFirst => '第一个头像是你';

  @override
  String get collabPanelTitleName => '协作';

  @override
  String collabPanelCount(int count) {
    return '$count 人';
  }

  @override
  String hostCollabStatusOperating(String name) {
    return '$name 正在操作';
  }

  @override
  String hostCollabStatusLocked(String name) {
    return '$name 锁定了控制';
  }

  @override
  String get hostCollabStatusLocal => '本机正在操作';

  @override
  String get hostCollabStatusIdle => '暂无人操作';

  @override
  String hostCollabCount(int count) {
    return '共 $count 人';
  }

  @override
  String collabInUse(String name, String what) {
    return '$name 正在使用：$what';
  }

  @override
  String collabInUseSomeone(String what) {
    return '有人正在使用：$what';
  }

  @override
  String collabUseApps(int count, String apps) {
    return '远程应用 $apps';
  }

  @override
  String get collabUseMatch => '画面匹配窗口';

  @override
  String collabUsing(String what) {
    return '在用$what';
  }

  @override
  String get collabInUseHint => '接管会断开对方，这台电脑的窗口和显示器会恢复原样。';

  @override
  String get collabInUseNotAllowed => '要接管，请用固定密码连接，或登录这台电脑所属的账号。';

  @override
  String get collabActionTakeOver => '接管';

  @override
  String collabActionTakeOverFrom(String name) {
    return '从 $name 接管';
  }

  @override
  String get collabActionUseTogether => '一起使用';

  @override
  String get collabActionDisconnect => '断开';

  @override
  String collabActionDisconnectFor(String name) {
    return '断开 $name';
  }

  @override
  String collabDisconnectTitle(String name) {
    return '断开 $name？';
  }

  @override
  String collabTakeOverTitle(String name) {
    return '从 $name 接管？';
  }

  @override
  String get collabDisconnectBody => '对方会立刻断开，也不会自动重连。如果对方在用远程应用或画面匹配窗口，这台电脑的窗口和显示器会恢复原样。';

  @override
  String sessionEndedByParticipant(String name) {
    return '$name 也在控制这台电脑，断开了你的连接。';
  }

  @override
  String get sessionEndedByParticipantHint => '还需要用这台电脑的话，可以重新连接。';

  @override
  String hostEndByParticipant(String by, String name) {
    return '$by 断开了 $name 的连接。';
  }

  @override
  String get appName => 'KubeDesk';

  @override
  String get actionCancel => '取消';

  @override
  String get actionOk => '确定';

  @override
  String get actionClose => '关闭';

  @override
  String get actionSave => '保存';

  @override
  String get actionRetry => '重试';

  @override
  String get startupFailedTitle => '无法启动';

  @override
  String get startupFailedBody => '应用没有完成启动。请重试；如果仍然失败，请退出后重新打开应用。';

  @override
  String get actionContinue => '继续';

  @override
  String get actionBack => '上一步';

  @override
  String get actionDelete => '删除';

  @override
  String get actionRename => '重命名';

  @override
  String get actionCopy => '复制';

  @override
  String get actionCopied => '已复制';

  @override
  String get actionRefresh => '刷新';

  @override
  String get actionShow => '显示';

  @override
  String get actionHide => '隐藏';

  @override
  String get actionDone => '完成';

  @override
  String get actionDisconnect => '断开连接';

  @override
  String get platformWindows => 'Windows';

  @override
  String get platformMacos => 'macOS';

  @override
  String get platformLinux => 'Linux';

  @override
  String get platformAndroid => 'Android';

  @override
  String get platformIos => 'iOS';

  @override
  String get platformWeb => '网页';

  @override
  String get platformUnknown => '未知系统';

  @override
  String get permissionView => '查看屏幕';

  @override
  String get permissionInput => '键盘和鼠标';

  @override
  String get permissionClipboard => '剪贴板';

  @override
  String get permissionFile => '文件传输';

  @override
  String get permissionAudio => '音频';

  @override
  String get permissionVoice => '语音通话';

  @override
  String get permissionCamera => '摄像头';

  @override
  String get permissionTerminal => '终端';

  @override
  String get permissionTunnel => '端口转发';

  @override
  String get permissionRestart => '重启设备';

  @override
  String get permissionAgent => '智能体访问';

  @override
  String connectProgressTitle(String id) {
    return '正在连接 $id';
  }

  @override
  String get connectStageConnecting => '正在联系服务器和对方设备…';

  @override
  String get connectStageAuthenticating => '正在验证身份…';

  @override
  String get connectStageWaiting => '等待对方确认…';

  @override
  String get connectStageWaitingHint => '请让对方在那台电脑上点击「允许」。';

  @override
  String get connectOpenServerSettings => '打开服务器设置';

  @override
  String get connectOfflineTitle => '对方设备不在线';

  @override
  String connectOfflineBody(String id) {
    return '服务器目前联系不上 $id。';
  }

  @override
  String get connectOfflineHint => '请确认它已开机、未休眠且已联网，然后重试。';

  @override
  String get connectNotFoundTitle => '找不到该设备';

  @override
  String connectNotFoundBody(String id) {
    return '没有使用 ID $id 的设备。';
  }

  @override
  String get connectNotFoundHint => '请检查 ID 是否输错。ID 可包含字母、数字、连字符和下划线。';

  @override
  String get connectWrongPasswordTitle => '需要输入密码';

  @override
  String get connectWrongPasswordRetryTitle => '密码不正确';

  @override
  String connectWrongPasswordBody(String id) {
    return '请输入 $id 的密码以继续。';
  }

  @override
  String get connectWrongPasswordHint => '可以使用对方的一次性密码或固定密码。';

  @override
  String get connectPasswordLabel => '密码';

  @override
  String get connectPasswordRejected => '密码没有通过验证，请检查后重试。';

  @override
  String get connectPasswordShow => '显示密码';

  @override
  String get connectPasswordHide => '隐藏密码';

  @override
  String get connectRejectedTitle => '对方拒绝了连接';

  @override
  String connectRejectedBody(String id) {
    return '$id 的使用者拒绝了这次连接请求。';
  }

  @override
  String get connectRejectedHint => '请联系对方，请其允许后再重试。';

  @override
  String get connectPendingApprovalTitle => '这台设备还没被管理员批准';

  @override
  String get connectPendingApprovalBody => '服务器开启了设备审批，这台设备批准前不能被连接。';

  @override
  String get connectPendingApprovalHint => '请管理员在管理端批准它，或把设备注册方式改为开放。';

  @override
  String get connectTimeoutTitle => '对方没有响应';

  @override
  String connectTimeoutBody(String id) {
    return '$id 没有在规定时间内响应。';
  }

  @override
  String get connectTimeoutHint => '请确认设备未休眠，并且现场有人可以确认连接，然后重试。';

  @override
  String get connectPeerKeyChangedTitle => '设备身份发生了变化';

  @override
  String connectPeerKeyChangedBody(String id) {
    return '$id 的安全密钥与你上次连接时不同。可能是该设备重装了系统，也可能有人在冒充它。';
  }

  @override
  String get connectPeerKeyChangedHint => '请先通过其他渠道（例如电话）向设备所有者核实，再决定是否连接。';

  @override
  String get connectPeerKeyChangedConfirm => '我已通过可信渠道核实了新的设备身份';

  @override
  String get connectPeerKeyChangedAnyway => '仍然连接';

  @override
  String get connectServerKeyTitle => '服务器身份与已信任的不一致';

  @override
  String get connectServerKeyBody => '服务器提供的密钥与你之前信任的不同。继续连接可能让冒充者截获你的连接。';

  @override
  String get connectServerKeyHint => '请不要继续。到设置中核对服务器地址，并向管理员确认密钥是否被更换。';

  @override
  String get connectRateLimitedTitle => '尝试次数过多';

  @override
  String connectRateLimitedBody(String id) {
    return '服务器正在限制对 $id 的连接尝试。';
  }

  @override
  String get connectRateLimitedHint => '请过一段时间再试。如果一直这样，请联系服务器管理员。';

  @override
  String get connectBlockedTitle => '已被服务器停用';

  @override
  String connectBlockedBody(String id) {
    return '这台设备、所在网络或对方设备 $id 已被服务器停用，无法建立连接。';
  }

  @override
  String get connectBlockedHint => '如有疑问，请联系服务器管理员。';

  @override
  String get connectNetworkTitle => '网络出现问题';

  @override
  String connectNetworkBody(String id) {
    return '与服务器或 $id 之间的连接中断了。';
  }

  @override
  String get connectNetworkHint => '请检查网络连接和服务器地址，然后重试。';

  @override
  String get connectUnknownTitle => '无法连接';

  @override
  String connectUnknownBody(String code) {
    return '发生了意外错误（代码：$code）。';
  }

  @override
  String get connectUnknownHint => '请重试。如果问题持续出现，请到设置中检查服务器地址。';

  @override
  String get connectSwitchToPassword => '改用密码';

  @override
  String get connectRememberPassword => '记住这台设备的密码';

  @override
  String get connectRememberPasswordHint => '只会记住固定密码，保存在本机';

  @override
  String connectPasswordRemembered(String name) {
    return '已记住 $name 的密码';
  }

  @override
  String get connectSavedPasswordRejected => '保存的密码已失效，已改为请对方确认';

  @override
  String get connectSavedPasswordRejectedAsk => '保存的密码已失效，请重新输入密码';

  @override
  String get forgetPasswordAction => '忘记密码';

  @override
  String forgetPasswordTitle(String name) {
    return '忘记 $name 的已保存密码？';
  }

  @override
  String get forgetPasswordBody => '下次连接时需要重新输入密码，或请对方确认。';

  @override
  String get forgetPasswordDone => '已忘记';

  @override
  String get forgetPasswordFailed => '没能忘记密码，请重试';

  @override
  String get connectLinuxWaylandSignInTitle => '无法远控对方的登录界面';

  @override
  String get connectLinuxWaylandSignInBody => '对方停在 Wayland 登录界面，现在无法远控。';

  @override
  String get connectLinuxWaylandSignInHint => '请在对方电脑上登录后重试；或请对方管理员在 KubeDesk 设置里开启「登录界面和锁屏的屏幕采集」。';

  @override
  String get connectLinuxTextConsoleTitle => '对方停在文本控制台';

  @override
  String get connectLinuxTextConsoleBody => '对方电脑处于文本控制台（TTY），不是图形桌面。';

  @override
  String get connectLinuxTextConsoleHint => '请切换回图形桌面后重试。';

  @override
  String get connectLinuxNoGraphicalSessionTitle => '对方没有可用的桌面';

  @override
  String get connectLinuxNoGraphicalSessionBody => '对方电脑没有可用的图形桌面。';

  @override
  String get connectLinuxNoGraphicalSessionHint => '请在对方电脑上登录桌面后重试。';

  @override
  String get connectLinuxDesktopHelperPendingTitle => '对方桌面正在准备';

  @override
  String get connectLinuxDesktopHelperPendingBody => '对方桌面正在准备，暂时还不能远控。';

  @override
  String get connectLinuxDesktopHelperPendingHint => '请稍等片刻后重试。';

  @override
  String get connectLinuxConfirmationUnavailableTitle => '没有人能确认这次连接';

  @override
  String get connectLinuxConfirmationUnavailableBody => '对方电脑锁屏或停在登录界面，没有人能确认这次连接。';

  @override
  String get connectLinuxConfirmationUnavailableHint => '请用固定密码连接，或请对方解锁后重试。';

  @override
  String connectTabPasswordWhy(String peer) {
    return '$peer 用密码确认你有权连接。密码只用于这一次验证，不会以明文发送。';
  }

  @override
  String get connectTabPasswordRetry => '请检查有没有输错，再试一次。一次性密码可能已经更新，拿不准时请向对方要一个最新的。';

  @override
  String connectTabKeyWhat(String product, String peer) {
    return '$product 会记住你连过的每台设备的安全密钥，就像记住一张身份证。这一次 $peer 给出的密钥和上次不一样。';
  }

  @override
  String get connectTabKeyReasonsTitle => '可能的原因';

  @override
  String connectTabKeyReasonCommon(String product) {
    return '最常见：对方重装了系统，或重置了 $product。';
  }

  @override
  String get connectTabKeyReasonDanger => '少见但严重：有人冒充这台设备，想窥探你的操作。';

  @override
  String get connectTabKeyHowTitle => '怎么判断';

  @override
  String get connectTabKeyHow => '用电话或当面联系对方，不要通过这条连接，问问这台设备最近有没有重装或重置过。对方说不准，就不要连接。';

  @override
  String get connectTabCloseTab => '关闭标签';

  @override
  String get connectTabDetails => '技术详情';

  @override
  String get connectTabDetailsHint => '求助时附上这些信息，更容易查清原因。';

  @override
  String get connectTabDetailCode => '错误代码';

  @override
  String get connectTabDetailReason => '原因代码';

  @override
  String get connectTabDetailMessage => '详细信息';

  @override
  String get connectTabDetailCopy => '复制详情';

  @override
  String get connectTabSasTitle => '核对安全码';

  @override
  String connectTabSasHint(String peer) {
    return '$peer 的授权窗口里也会显示一个安全码，两边必须完全一致。不一致说明连接可能被窃听，请取消。';
  }

  @override
  String get connectBoxListLabel => '匹配的设备';

  @override
  String get connectBoxSourceId => 'ID';

  @override
  String get connectBoxSourceAlias => '别名';

  @override
  String get connectBoxSourceBook => '地址簿';

  @override
  String get connectBoxSourceMine => '我的设备';

  @override
  String get connectBoxSourceRecent => '最近';

  @override
  String connectBoxCount(int count) {
    return '$count 个匹配的设备';
  }

  @override
  String get connectBoxKeys => '↑↓ 选择 · ↵ 连接';

  @override
  String get connectBoxChooseOne => '有多台设备匹配，请选一台。';

  @override
  String get connectBoxPickOne => '没有完全匹配的设备，请选择你要连的那台。';

  @override
  String get connectBoxNoMatchId => '没有匹配的设备，回车将按你输入的 ID 连接。';

  @override
  String get connectBoxNoMatchName => '没有匹配的设备。';

  @override
  String connectBoxNotFound(String name) {
    return '找不到名为「$name」的设备。请检查名称，或直接输入设备 ID。';
  }

  @override
  String get recentSetAlias => '设置别名…';

  @override
  String get recentEditAlias => '修改别名…';

  @override
  String get recentAliasTitle => '别名';

  @override
  String get recentAliasLabel => '别名';

  @override
  String recentAliasHelper(String name, String id) {
    return '只保存在这台电脑上，留空即清除。设备：$name · $id';
  }

  @override
  String get recentAliasSaved => '别名已保存';

  @override
  String get recentAliasCleared => '已清除别名';

  @override
  String get recentAliasFailed => '无法保存别名，请重试。';

  @override
  String get recentAliasInvalid => '这个别名不能使用。';

  @override
  String get recentPinAction => '置顶';

  @override
  String get recentUnpinAction => '取消置顶';

  @override
  String get recentPinned => '已置顶';

  @override
  String get recentPinFailed => '无法更改置顶，请重试。';

  @override
  String get recentGone => '这条记录已经不在列表里了。';

  @override
  String get recentAddToBook => '加入地址簿…';

  @override
  String get addToBookTitle => '加入地址簿';

  @override
  String get addToBookChoose => '加入哪个地址簿？';

  @override
  String get addToBookNew => '新建地址簿';

  @override
  String get addToBookNewName => '新地址簿的名称';

  @override
  String get addToBookAlready => '已在该地址簿中';

  @override
  String get addToBookCreateAndAdd => '创建并加入';

  @override
  String addToBookDone(String book) {
    return '已加入地址簿「$book」，可在主页的“地址簿”里找到。';
  }

  @override
  String get addToBookLoadFailed => '无法加载你的地址簿。';

  @override
  String get addToBookSignInTitle => '登录后才能使用地址簿';

  @override
  String get addToBookSignInBody => '地址簿保存在你的账号里，登录后可以在每台设备上使用。';

  @override
  String get addToBookSignIn => '登录…';

  @override
  String get addToBookSignedOut => '登录已失效，请重新登录后再使用地址簿。';

  @override
  String get bookFromRecent => '从最近连接添加…';

  @override
  String get bookPickerTitle => '从最近连接添加';

  @override
  String bookPickerSubtitle(String book) {
    return '加入「$book」';
  }

  @override
  String get bookPickerEmptyTitle => '没有可添加的设备';

  @override
  String get bookPickerEmptyBody => '最近连接过的设备都已经在这个地址簿里了。';

  @override
  String get bookPickerNoRecentBody => '连接过的设备会出现在这里，可以直接添加。';

  @override
  String get bookPickerSelectAll => '全选';

  @override
  String bookPickerSelected(int count) {
    return '已选 $count 台';
  }

  @override
  String bookPickerAdd(int count) {
    return '添加 $count 台';
  }

  @override
  String get bookPickerAlready => '已在地址簿中';

  @override
  String get bookPickerAdded => '已添加';

  @override
  String get bookPickerFailed => '添加失败';

  @override
  String bookPickerDone(int count) {
    return '已添加 $count 台设备';
  }

  @override
  String bookPickerPartial(int added, int failed) {
    return '已添加 $added 台，$failed 台失败。可以再选中失败的重试。';
  }

  @override
  String get controlSwitchEntry => '互换控制方向';

  @override
  String get controlSwitchEntryHint => '让对方来控制这台电脑，你变成被控方。';

  @override
  String get controlSwitchChecking => '正在检查…';

  @override
  String get controlSwitchWhyPeerUnsupported => '对方的系统或版本不支持互换控制方向。';

  @override
  String get controlSwitchWhyHostUnavailable => '这台电脑的被控功能没有运行，对方无法反过来控制你。请先开启被控。';

  @override
  String get controlSwitchWhyUnsupportedPlatform => '只有 macOS 和 Windows 桌面版支持互换控制方向。';

  @override
  String get controlSwitchWhyBusy => '互换请求正在进行中。';

  @override
  String get controlSwitchWhyUnavailable => '现在无法互换控制方向。';

  @override
  String controlSwitchWaiting(String name) {
    return '等待 $name 同意互换，期间可以继续操作。';
  }

  @override
  String controlSwitchConnecting(String name) {
    return '$name 已同意，正在建立新连接…';
  }

  @override
  String controlSwitchDeclined(String name) {
    return '$name 拒绝了互换。当前连接没有变化。';
  }

  @override
  String controlSwitchTimedOut(String name) {
    return '$name 没有及时回应，互换已取消。当前连接没有变化。';
  }

  @override
  String get controlSwitchFailed => '没能建立新连接。当前连接没有变化，请稍后再试。';

  @override
  String get controlSwitchRequestFailed => '没能发出互换请求，当前连接没有变化。';

  @override
  String controlSwitchDone(String name) {
    return '已互换：现在由 $name 控制这台电脑。这个窗口会自动关闭。';
  }

  @override
  String controlSwitchNowController(String name) {
    return '现在由你控制 $name 的电脑。';
  }

  @override
  String get controlSwitchWindowTitle => '互换控制方向';

  @override
  String get controlSwitchHeadline => '对方想让你来控制他的电脑';

  @override
  String get controlSwitchFieldName => '名称';

  @override
  String get controlSwitchIntro => '对方请求互换：现在是对方在控制这台电脑，同意后改为由你来控制对方的电脑。';

  @override
  String get controlSwitchStepSee => '你将能看到并操作对方的电脑：画面、键盘、鼠标和剪贴板。';

  @override
  String get controlSwitchStepEnd => '对方对这台电脑的控制会随之结束，当前连接在新连接建立后自动关闭。';

  @override
  String get controlSwitchStepMore => '文件、声音等其他权限，可以在新连接里按平时的方式申请。';

  @override
  String get controlSwitchAgree => '同意并开始控制';

  @override
  String controlSwitchConnectingTitle(String name) {
    return '正在连接 $name…';
  }

  @override
  String get controlSwitchConnectingBody => '新会话会自动打开。在那之前，这台电脑保持原来的状态。';

  @override
  String get controlSwitchFailedTitle => '没能开始控制';

  @override
  String get controlSwitchFailedBody => '这台电脑仍然保持原来的连接。';

  @override
  String get controlSwitchFailedReasonTimeout => '请求已超时。';

  @override
  String get controlSwitchFailedReasonCredential => '新连接用的一次性凭据已过期或被拒绝。';

  @override
  String get controlSwitchFailedReasonConnection => '没能连上对方的电脑。';

  @override
  String get controlSwitchFailedReasonOther => '现在无法互换控制方向。';

  @override
  String get deviceClaimAction => '把这台电脑加入我的设备';

  @override
  String get deviceClaimAdded => '已把这台电脑加入我的设备';

  @override
  String get deviceClaimOwnedByAnother => '这台电脑在另一个账号下，需要管理员处理';

  @override
  String get deviceClaimPending => '暂时连不上服务器，连上后会自动加入';

  @override
  String get deviceClaimServiceUnavailable => '这台电脑由后台服务托管，请在电脑前登录后再加入';

  @override
  String get deviceClaimUnsupported => '这台电脑的后台服务版本较旧，还不能加入，更新后再试';

  @override
  String get deviceClaimDifferentServer => '后台服务连接的是另一台服务器，和这个账号不一致';

  @override
  String get deviceClaimFailed => '没能把这台电脑加入我的设备';

  @override
  String get myDevicesRemove => '从我的设备移除';

  @override
  String myDevicesRemoveTitle(String name) {
    return '把「$name」从我的设备移除？';
  }

  @override
  String get myDevicesRemoveBody =>
      '从我的设备移除后，这台设备不会被删除，也不会断开，只是不再显示在你的列表里。之后在那台设备上重新登录或手动加入，可以再加回来。';

  @override
  String get myDevicesRemoved => '已从我的设备移除';

  @override
  String get myDevicesRemoveFailed => '没能移除，请重试';

  @override
  String get myDevicesControlOnly => '只能控制别的设备';

  @override
  String get filesPaneLocal => '本机';

  @override
  String filesPaneRemote(String name) {
    return '远端 · $name';
  }

  @override
  String get filesPaneLocalShort => '本机';

  @override
  String get filesPaneRemoteShort => '远端';

  @override
  String get filesColName => '名称';

  @override
  String get filesColSize => '大小';

  @override
  String get filesColModified => '修改时间';

  @override
  String get filesUp => '上一级';

  @override
  String get filesRefresh => '刷新';

  @override
  String get filesNewFolder => '新建文件夹';

  @override
  String get filesRename => '重命名';

  @override
  String get filesDelete => '删除';

  @override
  String get filesOpen => '打开';

  @override
  String get filesEditPath => '编辑路径';

  @override
  String get filesPathField => '文件夹路径';

  @override
  String filesItemsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 项',
      zero: '空',
    );
    return '$_temp0';
  }

  @override
  String filesSelectedCount(int count) {
    return '已选 $count 项';
  }

  @override
  String get filesEmptyFolder => '此文件夹为空';

  @override
  String get filesLoading => '正在加载…';

  @override
  String get filesErrorTitleNotFound => '找不到此文件夹';

  @override
  String get filesErrorBodyNotFound => '它可能已被移动或删除。';

  @override
  String get filesErrorTitleConnection => '连接出现问题';

  @override
  String get filesErrorBodyConnection => '请检查与远端设备的连接后重试。';

  @override
  String get filesErrorTitleGeneric => '无法打开此文件夹';

  @override
  String get filesErrorBodyGeneric => '读取文件夹时出错了。';

  @override
  String get filesUpload => '上传';

  @override
  String get filesUploadTooltip => '把所选项目上传到远端当前文件夹';

  @override
  String get filesDownload => '下载';

  @override
  String get filesDownloadTooltip => '把所选项目下载到本机当前文件夹';

  @override
  String get filesDropToUpload => '松开以上传到此文件夹';

  @override
  String get filesDropToDownload => '松开以下载到此文件夹';

  @override
  String filesDragItems(int count) {
    return '$count 项';
  }

  @override
  String get filesNewFolderTitle => '新建文件夹';

  @override
  String get filesNewFolderDefault => '新建文件夹';

  @override
  String get filesNewFolderCreate => '创建';

  @override
  String get filesNameLabel => '名称';

  @override
  String get filesRenameTitle => '重命名';

  @override
  String get filesNameInvalid => '请输入不含斜杠的名称。';

  @override
  String get filesNameExists => '已存在同名项目。';

  @override
  String filesDeleteTitle(int count) {
    return '删除 $count 项？';
  }

  @override
  String get filesDeleteBody => '所选项目将在远端设备上被永久删除，无法恢复。';

  @override
  String get filesOpFailed => '操作没有成功，请检查连接后重试。';

  @override
  String get filesOpDismiss => '知道了';

  @override
  String get filesTransfers => '传输队列';

  @override
  String get filesTransfersEmpty => '还没有传输任务';

  @override
  String get filesTransfersEmptyHint => '选中项目后点击“上传”或“下载”，也可以直接拖到另一侧。';

  @override
  String get filesClearFinished => '清除已结束';

  @override
  String get filesExpandTransfers => '展开传输队列';

  @override
  String get filesCollapseTransfers => '收起传输队列';

  @override
  String filesJobTo(String path) {
    return '到 $path';
  }

  @override
  String filesJobProgress(String done, String total) {
    return '$done / $total';
  }

  @override
  String filesJobEta(String time) {
    return '剩余 $time';
  }

  @override
  String filesDurationS(int s) {
    return '$s 秒';
  }

  @override
  String filesDurationMS(int m, int s) {
    return '$m 分 $s 秒';
  }

  @override
  String filesDurationHM(int h, int m) {
    return '$h 小时 $m 分';
  }

  @override
  String get filesStateQueued => '排队中';

  @override
  String get filesStateRunning => '传输中';

  @override
  String get filesStatePaused => '已暂停';

  @override
  String get filesStateDone => '已完成';

  @override
  String get filesStateFailed => '失败';

  @override
  String get filesStateConflict => '待处理冲突';

  @override
  String get filesJobUploading => '上传';

  @override
  String get filesJobDownloading => '下载';

  @override
  String get filesPause => '暂停';

  @override
  String get filesResume => '继续';

  @override
  String get filesCancelJob => '取消传输';

  @override
  String get filesResolve => '处理冲突';

  @override
  String get filesJobErrorNotFound => '找不到文件或文件夹。';

  @override
  String get filesJobErrorConnection => '连接已中断。';

  @override
  String get filesJobErrorGeneric => '传输未能完成。';

  @override
  String get filesConflictTitle => '文件已存在';

  @override
  String filesConflictBody(String name) {
    return '目标文件夹里已经有“$name”。';
  }

  @override
  String get filesConflictExisting => '现有文件';

  @override
  String get filesConflictIncoming => '传入的文件';

  @override
  String get filesConflictNewer => '较新';

  @override
  String get filesConflictOverwrite => '覆盖';

  @override
  String get filesConflictSkip => '跳过';

  @override
  String get filesConflictKeepBoth => '保留两者';

  @override
  String get filesConflictHint => '“保留两者”会用新名称保存传入的文件。';

  @override
  String get filesConflictApplyAll => '对其余冲突都这样处理';

  @override
  String get followTitle => '跟随操作者';

  @override
  String followStatusFollowing(String name) {
    return '正在跟随 $name';
  }

  @override
  String get followStatusLocal => '正在跟随本机';

  @override
  String get followStatusIdle => '没人操作时，画面保持不动';

  @override
  String get followStatusMine => '你在操作，所以不跟随';

  @override
  String get followStatusPaused => '已暂停，你手动调整了画面';

  @override
  String get followStatusOff => '关闭后，画面不会自动切换';

  @override
  String get followResumeShort => '恢复';

  @override
  String followSwitched(String name, int number) {
    return '跟随 $name 到显示器 $number';
  }

  @override
  String followPausedPill(String name) {
    return '已暂停跟随 $name';
  }

  @override
  String get followResume => '恢复跟随';

  @override
  String get homeThisDevice => '本机';

  @override
  String get homeServerOnline => '服务器已连接';

  @override
  String get homeServerConnecting => '正在重新连接…';

  @override
  String get homeServerOffline => '未连接服务器';

  @override
  String get homeServerNotSet => '未设置服务器';

  @override
  String get homeServerError => '连不上服务器';

  @override
  String get homeServerSettings => '服务器设置';

  @override
  String get homeYourId => '本机 ID';

  @override
  String get homeIdCopy => '复制 ID';

  @override
  String get homeIdCopied => 'ID 已复制';

  @override
  String get homeIdMissing => '尚未注册';

  @override
  String get homeIdMissingHint => '连接服务器后，本机会获得一个 ID。';

  @override
  String get homeIdRegistering => '正在注册…';

  @override
  String get homeOtpLabel => '一次性密码';

  @override
  String get homeOtpHelp => '把它告诉要连接本机的人。刷新后，旧密码立即失效。';

  @override
  String get homeOtpShow => '显示密码';

  @override
  String get homeOtpHide => '隐藏密码';

  @override
  String get homeOtpRefresh => '生成新密码';

  @override
  String get homeOtpCopy => '复制密码';

  @override
  String get homeOtpCopied => '密码已复制';

  @override
  String get homeFixedPassword => '固定密码';

  @override
  String get homeFixedPasswordSet => '已设置';

  @override
  String get homeFixedPasswordNotSet => '未设置';

  @override
  String get homeFixedPasswordSetUp => '设置';

  @override
  String get homeFixedPasswordChange => '修改';

  @override
  String get homeFingerprint => '设备指纹';

  @override
  String get homeFingerprintCopy => '复制指纹';

  @override
  String get homePermissionTitle => '需要系统权限';

  @override
  String get homePermissionBody => '请授予「屏幕录制」和「辅助功能」权限，这台电脑才能被远程查看和控制。';

  @override
  String get homePermissionAction => '去授权';

  @override
  String get homeConnectTitle => '连接到远程设备';

  @override
  String get homeConnectSubtitle => '输入对方设备上显示的 ID，或你保存过的名称。';

  @override
  String get homeConnectHint => '对方 ID 或设备名';

  @override
  String get homeConnectButton => '连接';

  @override
  String get homeConnectClear => '清除';

  @override
  String get homeOptionsTitle => '连接选项';

  @override
  String get homeOptionViewOnly => '仅查看';

  @override
  String get homeOptionViewOnlyTip => '只看屏幕，不发送键盘和鼠标操作。';

  @override
  String get homeOptionPath => '连接路径';

  @override
  String get homePathAuto => '自动';

  @override
  String get homePathDirect => '直连';

  @override
  String get homePathRelay => '中继';

  @override
  String get homePathTip => '自动：选择最佳路径，并在可能时升级；直连：只尝试点对点连接；中继：始终经服务器转发。';

  @override
  String get homeEnterHint => '按 Enter 键连接';

  @override
  String get homeRecentTitle => '最近连接';

  @override
  String get homeRecentEmptyTitle => '还没有连接记录';

  @override
  String get homeRecentEmptyBody => '你连接过的设备会显示在这里。';

  @override
  String get homeRecentConnect => '连接';

  @override
  String get homeRecentConnectViewOnly => '连接（仅查看）';

  @override
  String get homeRecentFill => '填入 ID';

  @override
  String get homeRecentRemove => '从列表中移除';

  @override
  String get homeRecentMore => '更多操作';

  @override
  String get homeRecentOnline => '在线';

  @override
  String get homeRecentOffline => '离线';

  @override
  String get homeTimeNow => '刚刚';

  @override
  String homeTimeMinutes(int count) {
    return '$count 分钟前';
  }

  @override
  String homeTimeHours(int count) {
    return '$count 小时前';
  }

  @override
  String get homeTimeYesterday => '昨天';

  @override
  String homeTimeDays(int count) {
    return '$count 天前';
  }

  @override
  String get homeSettingsTooltip => '设置';

  @override
  String get privacyNoticeTitle => '默认服务器与隐私';

  @override
  String get privacyNoticeBody =>
      '使用默认服务器时，连接所需的元数据（设备 ID、IP 地址等）会经过项目运营的公共服务器。你可以在设置中换成自己的服务器，也可以关闭自动检查更新。';

  @override
  String get privacyNoticeDismiss => '知道了';

  @override
  String get homeLanTitle => '本地网络中的设备';

  @override
  String get homeLanScan => '扫描';

  @override
  String get homeLanScanAgain => '重新扫描';

  @override
  String get homeLanScanning => '正在扫描…';

  @override
  String get homeLanScanningHint => '正在查找本地网络中的电脑…';

  @override
  String get homeLanIdleHint => '扫描一下，找出本地网络中可以连接的电脑。';

  @override
  String get homeLanEmptyTitle => '没有发现设备';

  @override
  String get homeLanEmptyBody => '其他电脑需要在设置里打开「在局域网中可见」。';

  @override
  String get homeLanErrorTitle => '无法扫描网络';

  @override
  String get homeLanErrorBody => '请确认这台电脑已接入本地网络，然后重试。';

  @override
  String get homeLanUnsupportedBody => '这台电脑不支持扫描本地网络中的设备。';

  @override
  String get homeLanConnect => '连接';

  @override
  String homeLanMoreAddresses(int count) {
    return '另有 $count 个';
  }

  @override
  String get homeLanFingerprintTip => '指纹仅供参考，连接时才会验证。';

  @override
  String get homeWakeAction => '唤醒（局域网唤醒）';

  @override
  String get homeWakeSending => '正在发送唤醒信号…';

  @override
  String homeWakeSent(String name) {
    return '已向 $name 发送唤醒信号，它可能需要一分钟左右才会上线。';
  }

  @override
  String homeWakeNotFoundTitle(String name) {
    return '无法唤醒 $name';
  }

  @override
  String get homeWakeNotFoundBody => '还不知道它的网络地址。请先成功连接它一次，之后就可以唤醒了。';

  @override
  String homeWakeFailed(String name) {
    return '无法向 $name 发送唤醒信号，请检查网络后重试。';
  }

  @override
  String get homeGuestLinkHint => '访客链接：你将以访客身份加入，对方仍需确认。';

  @override
  String get homeGuestOptionsIgnored => '访客链接不使用这些连接选项。';

  @override
  String get connectGuestRejectedExtra => '链接可能已过期，或已被使用过。';

  @override
  String get connectGuestFallbackLabel => '访客链接';

  @override
  String get hostWindowTitle => '收到连接请求';

  @override
  String hostRequestHeadline(String name) {
    return '$name 请求控制这台电脑';
  }

  @override
  String get hostFieldName => '名称';

  @override
  String get hostFieldId => 'ID';

  @override
  String get hostFieldFingerprint => '设备指纹';

  @override
  String get hostSasLabel => '安全码';

  @override
  String get hostSasHint => '确认对方看到的是同一个码。如果不一致，请拒绝。';

  @override
  String get hostPermissionsTitle => '授予权限';

  @override
  String get hostPermissionLocked => '建立连接所必需';

  @override
  String hostCountdown(int seconds) {
    return '$seconds 秒后自动拒绝';
  }

  @override
  String get hostReject => '拒绝';

  @override
  String get hostAllow => '允许';

  @override
  String hostAllowLocked(int seconds) {
    return '允许（$seconds）';
  }

  @override
  String get hostScamTitle => '防诈骗提醒';

  @override
  String get hostScamBody =>
      '这是一台从没连过你电脑的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点\"拒绝\"。';

  @override
  String hostBannerOne(String name) {
    return '$name 正在控制这台电脑';
  }

  @override
  String hostBannerMany(String name, int count) {
    return '$name 等 $count 个其他会话正在控制这台电脑';
  }

  @override
  String get hostPillLabel => '被控中';

  @override
  String hostPillLabelMany(int count) {
    return '被控中 · $count 人';
  }

  @override
  String hostConnectedFor(String duration) {
    return '已连接 $duration';
  }

  @override
  String hostBannerDisconnectName(String name) {
    return '断开 $name';
  }

  @override
  String get hostBannerSessions => '查看会话';

  @override
  String hostAgentCountdown(int seconds) {
    return '$seconds 秒后自动拒绝';
  }

  @override
  String get hostAgentCountdownExpired => '已超时，请求已被拒绝。';

  @override
  String get hostSessionsTitle => '正在控制这台电脑';

  @override
  String hostSessionsSince(String time, String elapsed) {
    return '$time 起，已持续 $elapsed';
  }

  @override
  String hostSessionsSummary(int allowed, int total) {
    return '已开启 $allowed/$total 项权限';
  }

  @override
  String get hostSessionsShowPermissions => '显示权限';

  @override
  String get hostSessionsHidePermissions => '收起权限';

  @override
  String get hostSessionsPermissionsHint => '关闭某一项即可立即收窄权限；只能重新打开你最初批准过的项目。';

  @override
  String get hostSessionsOutsideApproved => '不在你最初批准的范围内';

  @override
  String get hostSessionsChangeFailed => '无法修改这项权限，请重试。';

  @override
  String get settingsAssistSection => '发现与智能体';

  @override
  String get settingsAssistLan => '在局域网中可见';

  @override
  String get settingsAssistLanHint => '同一网络中的其他 KubeDesk 设备可以发现这台电脑；连接时仍需要密码或你的确认。';

  @override
  String get settingsAssistLanFailed => '无法更改局域网可见性。';

  @override
  String get settingsAssistAgent => '允许 AI 智能体使用这台电脑';

  @override
  String get settingsAssistAgentHint => '默认关闭。智能体通过认证过的会话连接，敏感操作需要你逐个确认。';

  @override
  String get settingsAssistAgentOff => '已关闭智能体访问，所有智能体会话已断开。';

  @override
  String get settingsAssistAgentFailed => '无法更改智能体访问设置，请重试。';

  @override
  String get settingsAssistActivityTitle => '智能体最近活动';

  @override
  String get settingsAssistActivityEmpty => '还没有智能体活动';

  @override
  String get settingsAssistActivityAllowed => '已允许';

  @override
  String get settingsAssistActivityDenied => '已拒绝';

  @override
  String get hostAgentPaused => '检测到本机有人操作，智能体的鼠标键盘已暂停';

  @override
  String get hostAgentRiskTitle => '允许 AI 智能体使用这台电脑？';

  @override
  String get hostAgentRiskIntro => '智能体是替他人在这台电脑上工作的程序，通常由 AI 模型驱动。开启之前请了解：';

  @override
  String get hostAgentRiskSee => '它能看到你的屏幕和屏幕上的全部内容。';

  @override
  String get hostAgentRiskAct => '它可以在你允许的范围内移动鼠标、输入文字、运行命令和传输文件。';

  @override
  String get hostAgentRiskConfirm => '每个敏感操作都会逐个请你确认。';

  @override
  String get hostAgentRiskPause => '你自己操作电脑时，智能体的鼠标键盘会自动暂停。';

  @override
  String get hostAgentRiskOff => '你可以随时关闭，关闭后所有智能体会话会立即断开。';

  @override
  String get hostAgentRiskAllow => '允许智能体访问';

  @override
  String get hostAgentWindowTitle => '智能体确认';

  @override
  String hostAgentHeadline(String agent) {
    return '$agent 请求你的确认';
  }

  @override
  String get hostAgentFieldAction => '操作';

  @override
  String get hostAgentFieldDetails => '详情';

  @override
  String get hostAgentFieldRequested => '发起时间';

  @override
  String get hostAgentNoDetails => '没有附带详情。';

  @override
  String get hostAgentWarning => '只允许你认得的操作。智能体会等你回答，超时后请求会被自动拒绝。';

  @override
  String get hostAgentDeny => '拒绝';

  @override
  String get hostAgentAllow => '允许';

  @override
  String get hostShareRowTitle => '邀请访客';

  @override
  String get hostShareRowHint => '生成权限受限的一次性链接';

  @override
  String get hostShareRowButton => '生成链接';

  @override
  String get hostShareTitle => '邀请访客';

  @override
  String get hostShareIntro => '访客在 KubeDesk 中打开链接，你仍需要在这台电脑上确认连接。';

  @override
  String get hostShareAccess => '访客可以做什么';

  @override
  String get hostShareValidity => '链接有效期';

  @override
  String get hostShareFiveMinutes => '5 分钟';

  @override
  String get hostShareFifteenMinutes => '15 分钟';

  @override
  String get hostShareOneHour => '1 小时';

  @override
  String get hostShareCreate => '生成链接';

  @override
  String get hostShareCreating => '正在生成…';

  @override
  String get hostShareLink => '访客链接';

  @override
  String get hostShareCopyLink => '复制链接';

  @override
  String get hostShareQrLabel => '访客链接的二维码';

  @override
  String hostShareExpiresAt(String time) {
    return '$time 过期';
  }

  @override
  String hostShareRemaining(String remaining) {
    return '剩余 $remaining';
  }

  @override
  String get hostShareExpired => '这个链接已过期';

  @override
  String get hostShareOnce => '链接只能使用一次，连接时你仍需要确认。';

  @override
  String get hostShareAnother => '再生成一个';

  @override
  String get hostShareGrants => '已授予的访问权限';

  @override
  String get hostShareSignInTitle => '需要先登录';

  @override
  String get hostShareSignInBody => '生成访客链接需要先登录服务器上的账号。';

  @override
  String get hostShareSignInAction => '登录';

  @override
  String get hostShareFailedTitle => '无法生成链接';

  @override
  String get hostShareFailedBody => '请检查与服务器的连接，然后重试。';

  @override
  String hostAppViewTitle(String app) {
    return '远程应用使用中：$app';
  }

  @override
  String hostAppViewBody(String name, int width, int height) {
    return '$name 正在单独使用这个应用（$width×$height）。它的窗口已经搬到虚拟屏上，结束后会还原。';
  }

  @override
  String hostAppViewSlim(String app, int width, int height, String name) {
    return '远程应用使用中：$app（$width×$height）· $name';
  }

  @override
  String get hostAppViewEnd => '结束';

  @override
  String get hostAppViewEndFailed => '没能结束远程应用，请再试一次。';

  @override
  String get hostCameraWindowTitle => '摄像头请求';

  @override
  String get hostCameraHeadline => '对方将看到你的摄像头画面';

  @override
  String get hostCameraFieldName => '请求方';

  @override
  String get hostCameraFieldCamera => '摄像头';

  @override
  String get hostCameraIntro => '同意后，对方会一直看到这个摄像头拍到的画面，直到你或对方关闭它。';

  @override
  String get hostCameraStepPicture => '对方只能看到画面，听不到声音；说话要另外发起语音通话。';

  @override
  String get hostCameraStepVisible => '摄像头开着时，「正在被控制」面板会一直显示提示，你可以一键关闭；摄像头的指示灯也会亮起。';

  @override
  String get hostCameraStepAsk => '每次查看都要重新请求，这次同意不代表下次也同意。';

  @override
  String get hostCameraAllow => '允许查看';

  @override
  String get hostCameraStartingTitle => '正在打开摄像头…';

  @override
  String get hostCameraStartingBody => '如果系统询问 KubeDesk 能否使用摄像头，请选择允许。';

  @override
  String get hostCameraFailedTitle => '没能打开摄像头';

  @override
  String get hostCameraFailedPermission => '系统没有允许 KubeDesk 使用摄像头，请先在系统设置里允许。';

  @override
  String get hostCameraFailedBusy => '摄像头正被别的程序占用。关闭那个程序后，请对方再试一次。';

  @override
  String get hostCameraFailedNotFound => '找不到这个摄像头了。';

  @override
  String get hostCameraFailedOther => '打开摄像头时出了问题。';

  @override
  String get hostCameraFailedNote => '对方没有看到任何画面。';

  @override
  String get hostCameraOpenSettings => '打开摄像头设置';

  @override
  String get hostCameraNoteTitle => '你的摄像头正开着';

  @override
  String hostCameraNoteViewedBy(String name) {
    return '$name 正在看着它拍到的画面。';
  }

  @override
  String hostCameraNoteStarting(String name) {
    return '正在为 $name 打开摄像头…';
  }

  @override
  String hostCameraNoteSlim(String name) {
    return '$name 正在看你的摄像头';
  }

  @override
  String hostCameraNoteWhich(String camera) {
    return '摄像头：$camera';
  }

  @override
  String get hostCameraClose => '关闭摄像头';

  @override
  String get hostCameraCloseFailed => '没能关闭摄像头，可以断开这个会话来停止。';

  @override
  String get settingsHostSecCameraTitle => '无人值守时允许查看摄像头';

  @override
  String get settingsHostSecCameraHint =>
      '开启：无人在场确认就连进来的人（固定密码、受信任的设备等）可以直接打开这台电脑的摄像头，看到周围的环境，不会弹出确认。关闭（默认）：每次摄像头请求都需要在场的人同意。无论开关，摄像头开着时「正在被控制」面板都会显示提示，并可以一键关闭。';

  @override
  String get hostElevateWindowTitle => '管理员权限请求';

  @override
  String hostElevateHeadline(String name) {
    return '$name 请求管理员权限';
  }

  @override
  String get hostElevateIntro => '对方想在这台电脑上使用管理员权限。';

  @override
  String get hostElevateStepUac => '同意后，Windows 会弹出管理员确认（UAC），需要你在本机确认；标准账户还要由你输入管理员的密码。';

  @override
  String get hostElevateStepScope => '对方将能操作管理员窗口、UAC 弹窗和锁屏界面。';

  @override
  String get hostElevateStepRestore => '你点「结束管理员模式」或退出应用后，这台电脑会自动恢复为普通模式。';

  @override
  String get hostAdminModeTitle => '管理员模式';

  @override
  String get hostAdminModeHint => '对方可以操作管理员窗口、UAC 弹窗和锁屏。';

  @override
  String get hostAdminModeEnd => '结束管理员模式';

  @override
  String get hostAdminModeEndFailed => '没能结束管理员模式，请重试。';

  @override
  String hostEndIdle(String name) {
    return '$name 长时间没有操作，已自动断开。';
  }

  @override
  String hostEndIdleMinutes(String name, int minutes) {
    return '$name 超过 $minutes 分钟没有操作，已自动断开。';
  }

  @override
  String hostEndPolicy(String name) {
    return '$name 的连接被管理员策略结束。';
  }

  @override
  String hostEndEndedHere(String name) {
    return '你已断开 $name 的连接。';
  }

  @override
  String hostEndShutdown(String name) {
    return 'KubeDesk 已退出，$name 的连接随之结束。';
  }

  @override
  String hostEndControllerLeft(String name) {
    return '$name 结束了连接。';
  }

  @override
  String hostEndNetwork(String name) {
    return '与 $name 的连接中断了（网络问题）。';
  }

  @override
  String hostEndProtocol(String name) {
    return '与 $name 的连接因协议错误而结束。';
  }

  @override
  String hostEndAuth(String name) {
    return '与 $name 的连接因认证失败而结束。';
  }

  @override
  String hostEndPermission(String name) {
    return '与 $name 的连接因权限被拒绝而结束。';
  }

  @override
  String hostEndInternal(String name) {
    return '与 $name 的连接因内部错误而结束。';
  }

  @override
  String hostEndOther(String name) {
    return '与 $name 的连接已结束。';
  }

  @override
  String get hostEndDismiss => '关闭提示';

  @override
  String get hostRejectIp => '有连接不在 IP 白名单里，已拒绝。';

  @override
  String hostRejectIpFrom(String address) {
    return '来自 $address 的连接不在 IP 白名单里，已拒绝。';
  }

  @override
  String get hostRejectLimit => '有连接已被拒绝：同时连接的数量已达上限。';

  @override
  String hostRejectLimitFrom(String address) {
    return '来自 $address 的连接已被拒绝：同时连接的数量已达上限。';
  }

  @override
  String get hostRejectDenied => '有连接请求已被拒绝：被拒绝，或不符合本机的策略。';

  @override
  String hostRejectDeniedFrom(String address) {
    return '来自 $address 的连接请求已被拒绝：被拒绝，或不符合本机的策略。';
  }

  @override
  String get hostRejectTimeout => '有连接请求因无人确认超时，已拒绝。';

  @override
  String hostRejectTimeoutFrom(String address) {
    return '来自 $address 的连接请求因无人确认超时，已拒绝。';
  }

  @override
  String get hostRejectAuth => '有连接认证失败，已拒绝。';

  @override
  String hostRejectAuthFrom(String address) {
    return '来自 $address 的连接认证失败，已拒绝。';
  }

  @override
  String hostRejectAuthMany(int count) {
    return '已连续 $count 次有连接认证失败，均已拒绝。';
  }

  @override
  String hostRejectAuthManyFrom(String address, int count) {
    return '来自 $address 的连接已连续 $count 次认证失败，均已拒绝。';
  }

  @override
  String get hostRejectOther => '有连接已被拒绝。';

  @override
  String hostRejectOtherFrom(String address) {
    return '来自 $address 的连接已被拒绝。';
  }

  @override
  String get hostPanelWindowTitle => '正在被控制';

  @override
  String get hostPanelExpand => '展开，查看和调整权限';

  @override
  String get hostPanelCollapse => '收起';

  @override
  String get hostPanelAllowedTitle => '对方现在可以';

  @override
  String get hostPanelShow => '显示控制窗口';

  @override
  String get hostPanelPermissionShort => '缺少系统权限，展开查看';

  @override
  String get hostPanelNeedsScreenRecording => '这台电脑没有允许屏幕录制，对方看不到画面。';

  @override
  String get hostPanelNeedsAccessibility => '这台电脑没有允许辅助功能，对方只能看，不能用键盘和鼠标。';

  @override
  String get hostPanelOpenSettings => '打开设置';

  @override
  String get hostPanelSourceUser => '你已允许';

  @override
  String get hostPanelSourceAuto => '自动允许：无人值守访问';

  @override
  String get hostPanelSourceAutoTip => '这次连接没有经过你的确认：对方用了无人值守密码，或符合管理员策略。';

  @override
  String get hostPathDirect => '直连';

  @override
  String get hostPathRelay => '经中继';

  @override
  String hostTrafficLine(String sent, String received) {
    return '流量（约）：↑ $sent  ↓ $received';
  }

  @override
  String get hostTrafficHint => '本次会话中这台电脑发出（↑）和收到（↓）的数据量。按加密后的应用层数据统计，不含连接本身的封装开销，所以只是约数。';

  @override
  String get hostActivityInput => '正在操作键盘和鼠标';

  @override
  String get hostActivityClipboard => '正在使用剪贴板';

  @override
  String get hostActivityFile => '正在传输文件';

  @override
  String get hostActivityTerminal => '正在使用终端';

  @override
  String get hostPanelTabPermissions => '权限';

  @override
  String get hostPanelTabChat => '聊天';

  @override
  String hostWorkspaceAdjusted(String title) {
    return '「$title」已调整为手机比例，断开后会还原';
  }

  @override
  String hostWorkspaceAdjustedShort(String title) {
    return '「$title」已调整为手机比例，断开后会还原';
  }

  @override
  String hostWorkspaceVirtual(String title) {
    return '正在使用虚拟屏承载手机工作区，「$title」断开后会还原';
  }

  @override
  String get hostWorkspaceVirtualShort => '正在使用虚拟屏承载手机工作区，断开后会还原';

  @override
  String get hostWorkspaceAnyWindow => '一个窗口';

  @override
  String get hostPanelOutsideNote => '灰色项不在本次批准范围内，对方需要重新连接并申请。';

  @override
  String hostSessionsSummaryMax(int allowed, int max) {
    return '已开启 $allowed 项，本次最多批准 $max 项';
  }

  @override
  String hostSessionsSummaryPlain(int allowed) {
    return '已开启 $allowed 项';
  }

  @override
  String hostChatOpen(String name) {
    return '和 $name 聊天';
  }

  @override
  String get hostChatClose => '收起聊天';

  @override
  String hostChatUnread(int count) {
    return '$count 条新消息';
  }

  @override
  String get hostChatEmpty => '还没有消息。可以跟正在控制这台电脑的人打个招呼。';

  @override
  String get hostBackendService => '由后台服务托管（登录界面、管理员窗口、无人值守都可用）';

  @override
  String get deviceUnnamed => '未命名设备';

  @override
  String deviceUnnamedPlatform(String platform) {
    return '$platform 设备';
  }

  @override
  String get hostChatGroupEmpty => '还没有消息。可以和正在控制这台电脑的所有人打个招呼。';

  @override
  String get hostChatGroupHint => '和所有控制这台电脑的人聊天';

  @override
  String get hostChatGroupOpen => '打开群聊';

  @override
  String get hostServiceReadOnlyDifferentUser => '密码只对在这台电脑前登录的账号显示';

  @override
  String get hostServiceReadOnlyVacantConsole => '控制台没人登录时，只有本机管理员能查看密码';

  @override
  String get hostServiceReadOnlyUnavailable => '控制面板暂时不可用';

  @override
  String get hostServiceSessionSelectable => '别人连进来时，可以选择进入你这个远程桌面会话';

  @override
  String get hostServiceInfoTitle => '后台服务与远程桌面';

  @override
  String get hostServiceInfoServiceHeading => '后台服务';

  @override
  String get hostServiceInfoService => '这台电脑由后台服务托管。ID 和设备名对每个登录的账号都一样，也不是秘密。';

  @override
  String get hostServiceInfoPasswordHeading => '谁能看到密码';

  @override
  String get hostServiceInfoPassword => '一次性密码和固定密码只对在电脑前（控制台）登录的账号显示。电脑前没人登录时，只有本机管理员能看到。';

  @override
  String get hostServiceInfoSessionHeading => '别人怎么选会话';

  @override
  String get hostServiceInfoSession => '别人连进来并通过验证后，可以选择进入哪个已登录的会话：电脑前的桌面，或者某个远程桌面会话。';

  @override
  String get hostSupportExperimentalTag => '实验性';

  @override
  String get hostSupportExperimentalBody => '只有 App 开着时才能被连接。不支持无人值守，也不能操作锁屏和登录界面。';

  @override
  String get hostSupportServiceBody => '后台服务随系统启动，App 关着也能被连接。无人值守在设置里开启。';

  @override
  String get hostSupportServiceStoppedBody => '后台服务已安装，但没有运行。现在只有 App 开着时才能被连接。';

  @override
  String get hostSupportConsentOnce => '第一次被连接时，系统会弹窗让你选择共享的屏幕并允许控制，之后不再询问。';

  @override
  String get hostSupportConsentEachTime => '每次有新的连接，系统都会弹窗请你确认共享，需要有人在电脑前点允许。';

  @override
  String get hostSupportViewOnly => '这台电脑的桌面门户只能共享画面，对方只能看，不能操作。';

  @override
  String get hostSupportUnavailableTitle => '这台电脑暂时不能被远程控制';

  @override
  String get hostSupportWaylandBody => '当前是 Wayland 会话，共享屏幕需要桌面门户，目前还不支持。仍然可以控制其他设备。';

  @override
  String get hostSupportWaylandHow => '想被控制：注销后，在登录界面选择 X11（Xorg）会话。';

  @override
  String get hostSupportNoDisplayBody => '没有找到显示器。仍然可以控制其他设备。';

  @override
  String get hostSupportPortalBody => '当前是 Wayland 会话，缺少共享屏幕所需的桌面门户。仍然可以控制其他设备。';

  @override
  String get hostSupportPortalInstall =>
      '想被控制：安装 xdg-desktop-portal-gnome（GNOME）或 xdg-desktop-portal-kde（KDE），然后重启本 App。';

  @override
  String get hostSupportPortalOrX11 => '也可以注销后，在登录界面选择 X11（Xorg）会话。';

  @override
  String get hostSupportSettingsNote => '密码、确认方式等被控制相关的设置，等这台电脑可以被控制后再显示在这里。';

  @override
  String get settingsHostSecRemoteVirtualTitle => '允许控制端和副屏使用虚拟显示器（实验性）';

  @override
  String get settingsHostSecRemoteVirtualTitleWindows => '允许控制端和副屏使用虚拟显示器';

  @override
  String get settingsHostSecRemoteVirtualHintWindows =>
      '开启后，你允许控制这台电脑的控制端可以添加虚拟显示器、让画面匹配它的窗口，其他设备也可以当这台电脑的副屏。需要虚拟显示驱动，可以在下面一行里安装。默认关闭。';

  @override
  String get settingsHostSecRemoteVirtualHint =>
      '开启后，你允许控制这台电脑的桌面控制端在这里使用虚拟显示器：可以添加一块虚拟显示器并在上面操作，也可以让画面匹配它的窗口——这台电脑会建一块和控制端窗口一样大的虚拟主屏，本机屏幕上的窗口会先搬到这块虚拟屏上，结束后还原。\n还可以挑这台电脑上的一个应用，在自己的窗口里单独使用（远程应用）：这个应用的窗口会搬到一块单独的虚拟屏上，菜单栏和 Dock 仍留在这台电脑的屏幕上，结束后窗口还原。\n虚拟屏上的操作，坐在这台电脑前的人看不到。使用期间，控制窗口会一直提示，并且可以随时结束。\n画面匹配窗口还需要「辅助功能」权限，用来搬动窗口。远程应用同样需要它，另外还要「屏幕录制」权限。\n把其他设备当作这台电脑的副屏时也用这个开关：会在主屏旁边加一块虚拟屏，显示在那台设备上。\n它依赖 macOS 的私有接口，系统升级后可能失效。默认关闭。';

  @override
  String get settingsHostSecMatchRestoreTitle => '画面匹配期间一键恢复';

  @override
  String settingsHostSecMatchRestoreHint(String shortcut) {
    return '画面匹配期间，按 $shortcut，或点本机实体屏上的「立即恢复」，可以马上结束匹配，把屏幕和窗口还原。';
  }

  @override
  String hostVirtualDisplayTitle(int width, int height) {
    return '虚拟显示器使用中 $width×$height';
  }

  @override
  String hostVirtualDisplayBody(String name) {
    return '$name 添加了这块虚拟显示器，上面的操作在这台电脑的屏幕上看不到。';
  }

  @override
  String hostVirtualDisplaySlim(int width, int height, String name) {
    return '虚拟显示器使用中 $width×$height · $name';
  }

  @override
  String get hostVirtualDisplayRemove => '移除';

  @override
  String get hostVirtualDisplayRemoveFailed => '没能移除虚拟显示器，请再试一次。';

  @override
  String hostMatchWindowTitle(int width, int height) {
    return '画面匹配窗口使用中 $width×$height';
  }

  @override
  String hostMatchWindowBody(String name) {
    return '$name 正让屏幕匹配自己的窗口。本机的窗口已搬到虚拟屏上，结束后会还原。';
  }

  @override
  String hostMatchWindowSlim(int width, int height, String name) {
    return '画面匹配窗口使用中 $width×$height · $name';
  }

  @override
  String get hostMatchWindowEnd => '结束';

  @override
  String get hostMatchWindowEndFailed => '没能结束画面匹配窗口，请再试一次。';

  @override
  String get hostVoiceGroupTitle => '语音';

  @override
  String hostVoiceGroupCount(int count) {
    return '$count 人';
  }

  @override
  String hostVoiceGroupLabel(String count) {
    return '语音，$count';
  }

  @override
  String hostVoiceGroupRowLabel(String name, String status) {
    return '$name，$status';
  }

  @override
  String get hostVoiceGroupTalking => '正在说话';

  @override
  String get hostVoiceGroupInCall => '在语音中';

  @override
  String get hostVoiceGroupMuted => '已静音';

  @override
  String get hostVoiceGroupLocalIn => '本机在语音中';

  @override
  String get hostVoiceGroupLocalOut => '远程参与者之间正在通话，本机未加入';

  @override
  String get hostVoiceGroupJoin => '加入';

  @override
  String get hostVoiceGroupJoinLabel => '加入语音';

  @override
  String get hostVoiceGroupLeave => '退出语音';

  @override
  String hostVoiceGroupMuteSomeone(String name) {
    return '静音 $name';
  }

  @override
  String hostVoiceGroupAlreadyMuted(String name) {
    return '$name 已静音，对方可以自己取消静音';
  }

  @override
  String get hostVoiceGroupJoinEnded => '这次通话已经结束';

  @override
  String get hostVoiceGroupJoinUnavailable => '本机的音频设备现在无法使用';

  @override
  String hostVoiceGroupMore(int count) {
    return '另外 $count 人';
  }

  @override
  String get installPortableNote => '免安装运行：注销、重启后连不上，也不能操作 UAC 窗口和登录界面。';

  @override
  String get installAction => '安装到这台电脑';

  @override
  String get installActionShort => '安装…';

  @override
  String get installReinstall => '重新安装…';

  @override
  String get installedNoServiceHint => '已安装，但没有启用无人值守服务。重新安装并打开「无人值守服务」即可启用。';

  @override
  String get installDialogTitle => '安装 KubeDesk';

  @override
  String get installIntro => '安装到这台电脑后：';

  @override
  String get installBenefitStartup => '开机自动运行';

  @override
  String get installBenefitLock => '锁屏和登录界面也能控制';

  @override
  String get installBenefitUac => '能操作 UAC 管理员确认窗口';

  @override
  String get installBenefitShortcut => '开始菜单快捷方式';

  @override
  String get installBenefitNeedsService => '需要服务';

  @override
  String get installOptionsTitle => '选项';

  @override
  String get installOptionShortcut => '桌面快捷方式';

  @override
  String get installOptionShortcutHint => '在桌面放一个 KubeDesk 图标。';

  @override
  String get installOptionService => '无人值守服务';

  @override
  String get installOptionServiceHint => '开机就运行，随时都能连上这台电脑，锁屏时也可以。';

  @override
  String get installNoteUac => '安装时 Windows 会弹出一次管理员确认。';

  @override
  String get installNoteId => '设备 ID 保持不变；如果这台电脑以前装过服务，就沿用当时的 ID。';

  @override
  String get installNoteFirewall => '安装后会自动添加防火墙规则，不再弹防火墙提示。';

  @override
  String get installNotePrivacy => '安装后会继续使用你现在选的服务器，自动检查更新可以在设置中关闭。';

  @override
  String get installButton => '安装';

  @override
  String get installStepElevating => '等待管理员确认';

  @override
  String get installStepElevatingHint => 'Windows 的确认窗口可能被其他窗口挡住，请在任务栏里找一下。';

  @override
  String get installStepCopying => '复制文件';

  @override
  String get installStepService => '安装服务';

  @override
  String get installStepDone => '完成';

  @override
  String installStepState(String step, String state) {
    String _temp0 = intl.Intl.selectLogic(
      state,
      {
        'done': '已完成',
        'active': '进行中',
        'other': '等待中',
      },
    );
    return '$step，$_temp0';
  }

  @override
  String get installKeepOpen => '安装期间请保持 KubeDesk 开着。';

  @override
  String get installDoneTitle => '安装完成';

  @override
  String get installDoneBody => '请从安装位置重新打开 KubeDesk。这个窗口会关闭，并打开已安装的版本。';

  @override
  String get installRelaunch => '从安装位置重新打开';

  @override
  String get installRelaunching => '正在重新打开…';

  @override
  String get installLater => '稍后';

  @override
  String get installFailedTitle => '安装没有完成';

  @override
  String get installRelaunchFailedTitle => '没能重新打开 KubeDesk';

  @override
  String get installBusyTitle => '还有进行中的会话';

  @override
  String get installBusyBody => '请先结束正在进行的会话，再重试。';

  @override
  String get installLauncherMissingTitle => '这里无法安装';

  @override
  String get installLauncherMissingBody => '这份 App 不是从单文件启动器运行的（例如开发构建），不能在 App 里安装。';

  @override
  String get uninstallTileTitle => '卸载 KubeDesk';

  @override
  String get uninstallTileHint => '把程序和后台服务从这台电脑移除。默认保留设备身份和设置。';

  @override
  String get uninstallTileButton => '卸载…';

  @override
  String get uninstallDialogTitle => '卸载 KubeDesk？';

  @override
  String get uninstallBodyRemoves => '程序、开始菜单和桌面快捷方式，以及后台服务，都会从这台电脑移除。';

  @override
  String get uninstallBodyKeeps => '默认保留设备身份和设置，以后重新安装，这台电脑还是同一个设备 ID。';

  @override
  String get uninstallBodyExit => '卸载期间 KubeDesk 会退出，Windows 会弹出一次管理员确认。';

  @override
  String get uninstallButton => '卸载';

  @override
  String get uninstallWorking => '正在卸载…';

  @override
  String get uninstallDoneTitle => '已卸载';

  @override
  String get uninstallDoneBody => 'KubeDesk 已移除，设备身份和设置已保留。';

  @override
  String get uninstallFailedTitle => '卸载没有完成';

  @override
  String get installCancel => '取消安装';

  @override
  String get installCancelling => '正在取消…';

  @override
  String get installCancelTooLate => '安装已经开始，现在不能取消了。';

  @override
  String get installTimeoutElevatingTitle => '等待管理员确认超时';

  @override
  String get installTimeoutElevatingBody =>
      '没有在规定时间内确认 Windows 的管理员提示，所以没有做任何更改。请重试，并在任务栏里找一下确认窗口。';

  @override
  String get installTimeoutSetupTitle => '耗时比预期长';

  @override
  String get installTimeoutSetupBody => '安装程序没有及时回报，可能仍在后台进行。这个窗口会跟着它的状态变化。';

  @override
  String get installStalledWait => '可以先关闭这个窗口。等安装程序停下来之后才能重试。';

  @override
  String get installDetails => '详细信息';

  @override
  String get installDetailsHide => '收起详细信息';

  @override
  String get installDetailsNote => '安装程序返回的原文（英文）：';

  @override
  String get installReasonUnsupportedWindows => '这个版本的 Windows 不受支持。';

  @override
  String get installReasonInvalidDirectory => '安装目录不可用。请确认它存在，并且有写入权限。';

  @override
  String get installReasonRuntimeMissing => '这台电脑缺少应用需要的运行库。';

  @override
  String get installReasonRegistry => 'Windows 没有接受应用的注册信息。';

  @override
  String get installReasonFilesInUse => '有些文件正在被占用，无法写入或删除。请关闭其他在用 KubeDesk 的程序后重试。';

  @override
  String get installReasonServiceStop => '后台服务没能停止。';

  @override
  String get installReasonServiceInstall => '后台服务没能安装。';

  @override
  String get installReasonServiceStart => '后台服务已安装，但没能启动。';

  @override
  String get installReasonServiceRemove => '后台服务没能移除。';

  @override
  String get installReasonFirewall => '防火墙规则没能设置好。';

  @override
  String get installReasonShortcuts => '快捷方式没能处理好。';

  @override
  String get installReasonBusy => '安装程序还在忙别的步骤，请稍后再试。';

  @override
  String get installReasonAppExit => '已安装的 KubeDesk 没有及时退出。请手动关闭后重试。';

  @override
  String get installReasonUnknown => '安装程序因为未说明的原因停止了。';

  @override
  String installerOfferNewerTitle(String product, String version) {
    return '安装 $product $version？';
  }

  @override
  String get installerOfferInstalledLabel => '已安装';

  @override
  String get installerOfferNewLabel => '新版本';

  @override
  String get installerOfferThisInstallerLabel => '这个安装包';

  @override
  String installerOfferVersionsNewer(String installed, String version) {
    return '已安装 $installed，新版本 $version';
  }

  @override
  String installerOfferVersionsOlder(String installed, String version) {
    return '已安装 $installed，这个安装包 $version';
  }

  @override
  String get installerOfferStepAdmin => '需要管理员授权，Windows 会弹出确认窗口';

  @override
  String installerOfferStepClose(String product) {
    return '会关闭这台电脑上所有用户正在运行的 $product，后台服务也会短暂重启';
  }

  @override
  String get installerOfferStepReopen => '装好后自动重新打开';

  @override
  String installerOfferFile(String name) {
    return '安装包文件：$name';
  }

  @override
  String get installerOfferLater => '稍后';

  @override
  String get installerOfferInstall => '安装';

  @override
  String get installerOfferRetry => '重试';

  @override
  String get installerOfferPreparing => '正在准备安装…';

  @override
  String get installerOfferBusyTitle => '先结束正在进行的远程会话';

  @override
  String installerOfferBusyBody(String product) {
    return '安装会关闭 $product，连着的会话会中断。结束它们之后，再点“安装”。';
  }

  @override
  String get installerOfferFailedTitle => '没能开始安装';

  @override
  String get installerOfferFailedBody => '再试一次。如果还是不行，过一会儿重新打开安装包。';

  @override
  String installerOfferFailedWith(String error) {
    return '没能开始安装：$error';
  }

  @override
  String get installerOfferOlderTitle => '要退回旧版本吗？';

  @override
  String installerOfferOlderLead(String version, String installed) {
    return '这个安装包（$version）比已安装的版本（$installed）旧。';
  }

  @override
  String get installerOfferOlderNote => '旧版本可能读不了新版本保存的设置。装完后，自动更新还会提示有新版本。';

  @override
  String get installerOfferKeep => '保留当前版本';

  @override
  String get installerOfferInstallOlder => '安装旧版本';

  @override
  String installerOfferSame(String version) {
    return '已安装这个版本（$version）';
  }

  @override
  String get installerOfferReinstall => '重新安装';

  @override
  String get installerOfferReinstallBusy => '先结束正在进行的远程会话，再重新安装。';

  @override
  String get installerOfferUnrecognized => '无法识别这个安装包';

  @override
  String installerOutcomeSucceeded(String product, String version) {
    return '已更新到 $product $version';
  }

  @override
  String installerOutcomeCancelled(String version) {
    return '没有安装 $version：已取消管理员授权。想安装时再打开一次安装包即可。';
  }

  @override
  String installerOutcomeFailed(String version) {
    return '没有安装 $version';
  }

  @override
  String installerOutcomeFailedWith(String version, String error) {
    return '没有安装 $version：$error';
  }

  @override
  String get kvmSwitchTitle => '共用键盘和鼠标';

  @override
  String get kvmSwitchBody => '打开后，几台电脑可以共用一套键盘和鼠标：鼠标移到屏幕边缘，就会到相邻的那台电脑上。';

  @override
  String get kvmOffNote => '关闭时，这台电脑不会拦截自己的键盘鼠标，也不接收别人的输入。';

  @override
  String get kvmStatusIdle => '空闲';

  @override
  String kvmStatusSending(String name) {
    return '输入交给了 $name';
  }

  @override
  String kvmStatusReceiving(String name) {
    return '正在接收 $name 的输入';
  }

  @override
  String get kvmPeerUnknown => '另一台设备';

  @override
  String get kvmCaptureOnlyTitle => '这个系统只能接收';

  @override
  String get kvmCaptureOnlyBody => '这台电脑可以接收其他电脑的键盘鼠标，但暂时不能把自己的键盘鼠标交给它们。';

  @override
  String get kvmMembersTitle => '组内设备';

  @override
  String get kvmMemberThis => '这台电脑';

  @override
  String get kvmMemberOffline => '离线';

  @override
  String get kvmMemberDirect => '直连';

  @override
  String get kvmMemberRelay => '仅中继';

  @override
  String get kvmMemberRelayTip => '目前只有中继路径，键鼠跨屏需要直连。';

  @override
  String get kvmHandTo => '交给它';

  @override
  String kvmHandToTip(String name) {
    return '把键盘和鼠标交给 $name';
  }

  @override
  String get kvmTakeBack => '拿回';

  @override
  String kvmRemove(String name) {
    return '移除 $name';
  }

  @override
  String get kvmMembersEmptyTitle => '还没有加入其他设备';

  @override
  String get kvmMembersEmptyBody => '在下面选一台设备发出邀请，对方同意后会出现在这里。那台电脑也要打开键鼠跨屏。';

  @override
  String get kvmCandidatesTitle => '可以邀请的设备';

  @override
  String get kvmCandidatesNone => '现在没有可以邀请的电脑。请在另一台电脑上也打开键鼠跨屏，并确认两台在同一个局域网。';

  @override
  String get kvmInvite => '邀请';

  @override
  String get kvmInvited => '等待对方同意…';

  @override
  String get kvmInviteAgain => '重新邀请';

  @override
  String get kvmSameAccount => '同一账号';

  @override
  String get kvmGroupFullNote => '一个分组最多 4 台设备。先移除一台，再邀请新的。';

  @override
  String get kvmLayoutTitle => '排列';

  @override
  String get kvmLayoutBody => '像系统的显示器排列一样，把屏幕拖到它们实际摆放的位置。松手后会吸附到相邻的边；鼠标碰到相邻的边，就会到那台设备上。';

  @override
  String get kvmLayoutKeyboard => '用键盘：选中一块屏，按空格拿起，用方向键移动，再按空格放下，Esc 取消。';

  @override
  String get kvmLayoutThis => '本机';

  @override
  String kvmLayoutScreen(int n) {
    return '屏 $n';
  }

  @override
  String kvmLayoutScreenLabel(String name, String screen, int width, int height) {
    return '$name，$screen，$width × $height';
  }

  @override
  String get kvmLayoutAuto => '自动排成一排';

  @override
  String get kvmLayoutFloating => '屏幕不能孤零零地放着，要紧挨着另一块屏。';

  @override
  String get kvmLayoutDisconnected => '这样放会让部分屏幕和其他屏幕断开。每块屏都要和其他屏幕连在一起。';

  @override
  String get kvmLayoutNoRoom => '那里放不下，已放回原处。';

  @override
  String get kvmLayoutSplit => '有些屏幕还没有和其他屏幕连在一起，请把它们拖到别的屏幕旁边。';

  @override
  String get kvmLayoutPickedUp => '已拿起。用方向键移动，空格放下。';

  @override
  String get kvmSettingsTitle => '设置';

  @override
  String get kvmHotkeyTitle => '紧急释放快捷键';

  @override
  String get kvmHotkeyBody => '键盘鼠标在别的设备上时，按它可以立刻拿回来。';

  @override
  String get kvmHotkeyRecord => '录制新的';

  @override
  String get kvmHotkeyRecording => '请按下新的组合键…';

  @override
  String get kvmHotkeyNeedsModifier => '要包含 Ctrl、Alt、Shift 或 Cmd 中的至少一个，再加一个其他的键。';

  @override
  String get kvmHotkeyKeyUnsupported => '这个键不能用，换一个。';

  @override
  String get kvmHotkeyRejected => '这个快捷键不能用，换一个。';

  @override
  String get kvmModifierTitle => '按住 Shift 才切换';

  @override
  String get kvmModifierBody => '鼠标要在按住 Shift 时碰到屏幕边缘才会到下一台设备上，避免不小心移出去。';

  @override
  String get kvmTranslateTitle => '按字符对应按键';

  @override
  String get kvmTranslateBody =>
      '关：按按键的位置对应（适合快捷键和游戏）。开：可打印的键按打出的字符对应，两台电脑的键盘布局不同时更准。需要死键或输入法组合时，请关掉。';

  @override
  String kvmSwapTitle(String name) {
    return '和 $name 对调 Ctrl 和 Command';
  }

  @override
  String get kvmSwapBody => 'Windows 的 Ctrl 键在 Mac 上当 Command 用，两边复制粘贴的手感一致。';

  @override
  String get kvmLeave => '退出分组';

  @override
  String get kvmLeaveBody => '这台电脑不再和组里的设备共用键盘鼠标。';

  @override
  String get kvmLeaveConfirmTitle => '退出分组？';

  @override
  String get kvmLeaveConfirmBody => '退出后，要再次被邀请才能加入。';

  @override
  String kvmRemoveConfirmTitle(String name) {
    return '移除 $name？';
  }

  @override
  String kvmRemoveConfirmBody(String name) {
    return '$name 不再和这台电脑共用键盘鼠标，要加回来需要再次邀请。';
  }

  @override
  String get kvmRemoveConfirm => '移除';

  @override
  String get kvmPermAccessTitle => '需要「辅助功能」权限';

  @override
  String get kvmPermAccessBody => '键鼠跨屏要控制键盘和鼠标。请在「系统设置 > 隐私与安全性 > 辅助功能」里打开 KubeDesk。';

  @override
  String get kvmPermInputTitle => '需要「输入监控」权限';

  @override
  String get kvmPermInputBody =>
      '这台 Mac 可以接收其他电脑的键鼠操作。要从这台 Mac 切到其他电脑，请在「系统设置 > 隐私与安全性 > 输入监控」里打开 KubeDesk。';

  @override
  String get kvmPermBothTitle => '需要两项系统权限';

  @override
  String get kvmPermBothBody => '请在「系统设置 > 隐私与安全性」里，给 KubeDesk 同时打开「辅助功能」和「输入监控」。';

  @override
  String get kvmPermOpenAccess => '打开辅助功能设置';

  @override
  String get kvmPermOpenInput => '打开输入监控设置';

  @override
  String get kvmPermRestartHint => '授权后如果这里没有变化，请退出并重新打开 KubeDesk。';

  @override
  String get kvmPermOpenFailed => '没能打开系统设置，请手动打开。';

  @override
  String get kvmSecureTitle => '某个应用正在输入密码';

  @override
  String get kvmSecureBody => '暂时不能把键盘交给其他设备。密码输入结束后会自动恢复。';

  @override
  String get kvmElevatedTitle => '前台是以管理员身份运行的应用';

  @override
  String get kvmElevatedBody => '它在前台时，键盘鼠标不能切到其他设备。切到别的窗口后会自动恢复。';

  @override
  String get kvmErrorNeedsDirectTitle => '需要直接连接';

  @override
  String get kvmErrorNeedsDirectBody =>
      '键鼠跨屏只能走局域网或组网的直连。经过中继或代理时延迟太高，所以不用它们。请把两台电脑放在同一个局域网里，关闭代理，或等组网建立直连后再试。';

  @override
  String get kvmErrorPermissionTitle => '缺少系统权限';

  @override
  String get kvmErrorPermissionBody => '请先按上面的说明，在系统设置里给 KubeDesk 打开辅助功能和输入监控。';

  @override
  String get kvmErrorAccessibilityTitle => '加入分组需要「辅助功能」权限';

  @override
  String get kvmErrorAccessibilityBody => '请在要加入分组的 Mac 上打开「系统设置 > 隐私与安全性 > 辅助功能」，开启 KubeDesk 后再试。';

  @override
  String get kvmErrorDesktopUnavailableTitle => '桌面暂时不可用';

  @override
  String get kvmErrorDesktopUnavailableBody => '请解锁电脑并回到桌面，再试一次。';

  @override
  String get kvmErrorAlreadyGroupedTitle => '已加入其他分组';

  @override
  String get kvmErrorAlreadyGroupedBody => '请在受邀电脑上退出当前分组，然后再试。';

  @override
  String get kvmErrorJoinUnavailableTitle => '电脑暂时无法加入分组';

  @override
  String get kvmErrorJoinUnavailableBody => '请确认受邀电脑的键鼠跨屏已开启、桌面可用，然后再试。';

  @override
  String get kvmErrorInviteDeclinedTitle => '邀请被拒绝或已超时';

  @override
  String get kvmErrorInviteDeclinedBody => '对方拒绝了邀请或没有及时回应，可以重新邀请。';

  @override
  String get kvmErrorRejectedTitle => '没有成功';

  @override
  String get kvmErrorRejectedBody => '对方没有同意，或者现在不方便交出键盘（比如正在输入密码）。稍后再试。';

  @override
  String get kvmErrorUnsupportedTitle => '这里不能使用键鼠跨屏';

  @override
  String get kvmErrorUnsupportedBody => '这个系统或这个版本还不支持，或者键鼠跨屏没有打开。';

  @override
  String get kvmErrorPolicyTitle => '被策略禁止';

  @override
  String get kvmErrorPolicyBody => '管理员关闭了键鼠跨屏。请联系管理员。';

  @override
  String get kvmErrorGroupFullTitle => '分组已满';

  @override
  String get kvmErrorGroupFullBody => '一个分组最多 4 台设备。先移除一台，再邀请新的。';

  @override
  String get kvmErrorUnknownTitle => '操作没有成功';

  @override
  String get kvmErrorUnknownBody => '出了点问题，请重试。';

  @override
  String get kvmErrorDismiss => '知道了';

  @override
  String get kvmInviteWindowTitle => '键鼠跨屏邀请';

  @override
  String kvmInviteHeadline(String name) {
    return '$name 邀请你一起共用键盘和鼠标';
  }

  @override
  String get kvmInviteExplain => '同意后，对方的鼠标碰到屏幕边缘时，可以接管你的键盘和鼠标；你的键盘和鼠标碰到边缘时，也可以去控制对方。';

  @override
  String get kvmInviteClipboard => '每次切换键盘鼠标时，剪贴板会同步一次。';

  @override
  String get kvmInviteSystem => '系统';

  @override
  String get kvmInviteCareful => '认识这台设备再同意。';

  @override
  String get kvmInviteAllow => '同意';

  @override
  String get kvmIndicatorWindowTitle => '键鼠跨屏';

  @override
  String kvmHandoverTitle(String name) {
    return '键盘和鼠标现在在 $name 上';
  }

  @override
  String get kvmHandoverBack => '把鼠标移回屏幕边缘，或按';

  @override
  String kvmReceivingTitle(String name) {
    return '$name 正在使用这台电脑的键盘和鼠标';
  }

  @override
  String get kvmReceivingBody => '这是你同意过的键鼠跨屏。';

  @override
  String get kvmReceivingOff => '关闭键鼠跨屏';

  @override
  String kvmBarReceiving(String name) {
    return '$name 正在用键盘和鼠标控制这台电脑（键鼠跨屏）';
  }

  @override
  String get hostServiceTitle => '后台运行：状态与权限';

  @override
  String get hostServiceBody => '后台程序需要单独授予屏幕录制和辅助功能权限。开启或关闭请用上面的「后台运行」。';

  @override
  String get hostServiceRunning => '后台运行中';

  @override
  String get hostServiceStopped => '后台运行未开启';

  @override
  String get hostServiceNeedsApproval => '请在系统设置中允许此登录项自动运行。';

  @override
  String get hostServiceLoginSettings => '登录项设置';

  @override
  String get hostServiceUninstall => '停用并卸载后台程序';

  @override
  String get updateTitle => '软件更新';

  @override
  String get updateDisabled => '此构建未配置签名更新通道。';

  @override
  String get updateCurrent => '当前已是最新版本';

  @override
  String updateVersionLabel(String version) {
    return '当前版本 $version';
  }

  @override
  String updateCheckedToday(String time) {
    return '上次检查：今天 $time';
  }

  @override
  String updateCheckedYesterday(String time) {
    return '上次检查：昨天 $time';
  }

  @override
  String updateCheckedOn(String date, String time) {
    return '上次检查：$date $time';
  }

  @override
  String get updateChecking => '正在检查更新…';

  @override
  String updateAvailable(String version) {
    return '发现新版本 $version，正在准备下载…';
  }

  @override
  String updateManualAvailable(String version) {
    return '有新版本 $version。Linux 版需要下载后手动安装。';
  }

  @override
  String updateDownloading(String version) {
    return '正在下载新版本 $version';
  }

  @override
  String get updateDownloadingHint => '在后台下载，完成后自动校验，无需操作。';

  @override
  String updateReady(String version) {
    return '新版本 $version 已就绪';
  }

  @override
  String get updateReadyHint => '重启后即可使用新版本。';

  @override
  String updateReadySessions(int count) {
    return '有 $count 个会话进行中。点击后会等会话结束，再自动更新。';
  }

  @override
  String updateWaitForSessions(int count) {
    return '会话结束后自动更新（$count 个会话进行中）';
  }

  @override
  String get updateWaitConfirming => '会话已结束，即将更新…';

  @override
  String get updateWaitHint => '全部结束后会自动重启并重新打开。';

  @override
  String get updateCancelPending => '取消更新';

  @override
  String get updateRestartNow => '立即重启';

  @override
  String get updateForceTitle => '立即重启并更新？';

  @override
  String updateForceConfirmation(int count) {
    return '这会断开 $count 个进行中的会话。更新完成后应用会重新打开，断开的会话不会恢复。';
  }

  @override
  String get updateInstalling => '正在安装更新…';

  @override
  String get updateInstallingHint => '完成后会自动重新打开。';

  @override
  String get updateCheck => '检查更新';

  @override
  String get updateRetry => '重试';

  @override
  String get updateFailNetwork => '没能连上更新服务器';

  @override
  String get updateFailNetworkAdvice => '请检查这台电脑的网络；如果你使用代理，也请确认代理设置没有问题。';

  @override
  String get updateFailProxy => '检查代理设置';

  @override
  String get updateFailVerify => '下载的更新没有通过校验，因此没有安装';

  @override
  String get updateFailVerifyAdvice => '文件可能没下载完整，或在传输中被改动。重试会重新下载；如果反复出现，请换个网络再试。';

  @override
  String get updateFailDisk => '没能把更新保存到磁盘';

  @override
  String get updateFailDiskAdvice => '请确认磁盘还有可用空间、没有被设为只读，然后重试。';

  @override
  String get updateFailDenied => '安装被取消，或没有获得所需的权限';

  @override
  String get updateFailDeniedAdvice => '如果系统弹出了授权窗口，请选择允许，然后再重试。';

  @override
  String get updateFailService => '后台更新服务没有响应';

  @override
  String get updateFailServiceAdvice => '请稍后重试；如果一直这样，请重新启动应用后再试。';

  @override
  String get updateFailGeneric => '更新时出了点问题';

  @override
  String get updateFailGenericAdvice => '请稍后重试；如果反复出现，请把技术细节反馈给我们。';

  @override
  String get updateFailDetails => '技术细节';

  @override
  String get updateNotesAction => '更新说明';

  @override
  String updateNotesTitle(String version) {
    return '$version 更新说明';
  }

  @override
  String get updateNotesAll => '查看全部';

  @override
  String get updateNotesPreviewLabel => '本次更新内容';

  @override
  String releaseNotesLinkFailed(String url) {
    return '没能打开浏览器。链接是：$url';
  }

  @override
  String whatsNewTitle(String version) {
    return '已更新到 $version';
  }

  @override
  String get whatsNewSubtitle => '来看看这个版本带来了什么。';

  @override
  String get whatsNewDismiss => '知道了';

  @override
  String get updateInstall => '重启以更新';

  @override
  String get updateAutoCheckTitle => '自动检查更新';

  @override
  String get updateAutoCheckHint => '启动时和每 6 小时从官网获取一个签名的更新清单，发现新版本后在后台自动下载。关掉后仍可手动检查。';

  @override
  String get updateAutoCheckSaveFailed => '没能保存这项设置，下次启动时可能恢复原样。';

  @override
  String get updateAutoInstallTitle => '空闲时自动更新';

  @override
  String get updateAutoInstallHint => '没有会话、没有打开的窗口（只在托盘或菜单栏），并空闲满 10 分钟后，自动安装更新并重新打开。';

  @override
  String get updateDownloadNew => '下载新版本';

  @override
  String updateDownloadOpenFailed(String url) {
    return '没能打开浏览器。请手动打开下载地址：$url';
  }

  @override
  String permissionGuideDesktopHint(String product) {
    return '为 $product 打开这两项，对方才能看到并控制这台 Mac。后台代理需单独授权。';
  }

  @override
  String get nearbyEntryTooltip => '附近设备';

  @override
  String get nearbyTitle => '附近设备';

  @override
  String get nearbySubtitle => '在身边的设备之间投屏、扩展屏幕、共用键盘和鼠标。';

  @override
  String get nearbyBack => '返回';

  @override
  String get nearbySecondScreenTitle => '副屏';

  @override
  String get nearbySecondScreenBody => '把平板、手机或另一台电脑当作这台设备的扩展屏。';

  @override
  String get nearbyKeyboardTitle => '键鼠跨屏';

  @override
  String get nearbyKeyboardBody => '用同一套键盘和鼠标，在几台电脑之间无缝切换。';

  @override
  String get nearbyLanHint => '想把这台电脑的画面投到附近的设备？打开「附近设备」。';

  @override
  String get nearbyLanAction => '附近设备';

  @override
  String get castTitle => '投屏';

  @override
  String get castBody => '把这台设备的屏幕或窗口投到附近的设备，或接收别人投来的画面。';

  @override
  String get castSendTitle => '投到其他设备';

  @override
  String get castReceiveHeading => '接收别人投来的画面';

  @override
  String get castSearching => '正在寻找设备…';

  @override
  String get castGroupLan => '本地网络中';

  @override
  String get castGroupBook => '我的设备';

  @override
  String get castReachServer => '经服务器';

  @override
  String get castTargetReady => '正在接收投屏';

  @override
  String get castTargetNotReady => '未打开接收投屏';

  @override
  String get castTargetNotReadyTip => '这台设备没有表明自己在接收投屏，可能需要先在它上面打开「接收投屏」。';

  @override
  String get castTargetOffline => '离线';

  @override
  String get castTargetTrusted => '已信任';

  @override
  String get castTargetAction => '投屏';

  @override
  String castTargetActionTo(String name) {
    return '投屏到 $name';
  }

  @override
  String get castEmptyTitle => '附近还没有可投屏的设备';

  @override
  String get castEmptyBody => '在对方设备上打开「接收投屏」，它就会出现在这里。两台设备需要在同一个局域网，或登录同一个账号。';

  @override
  String castDialogTitle(String name) {
    return '投屏到 $name';
  }

  @override
  String get castContentTitle => '投屏内容';

  @override
  String get castContentScreens => '屏幕';

  @override
  String get castContentWindows => '窗口';

  @override
  String get castContentSingle => '整个屏幕';

  @override
  String get castContentLoading => '正在读取可投屏的内容…';

  @override
  String get castContentNone => '这台设备现在没有可投屏的内容。请检查系统是否允许 KubeDesk 录制屏幕。';

  @override
  String castContentSize(int width, int height) {
    return '$width × $height';
  }

  @override
  String get castOptionsTitle => '选项';

  @override
  String get castOptionAudio => '带声音';

  @override
  String get castOptionAudioBody => '把这台设备播放的声音一起传过去。';

  @override
  String get castOptionControl => '允许对方操作';

  @override
  String get castOptionControlBody => '对方可以用键盘和鼠标操作这台设备。只对完全信任的人打开。默认关闭。';

  @override
  String get castCodeTitle => '投屏码';

  @override
  String get castCodeHint => '在对方设备的「接收投屏」里查看 6 位数字。不填的话，要等对方点击允许。';

  @override
  String get castCodeTrusted => '这是你信任的设备，可以不输入投屏码直接发起。如果对方没有打开「信任的设备直接投屏」，需要对方点击允许。';

  @override
  String get castCodeUse => '改用投屏码';

  @override
  String get castCodeInvalid => '投屏码是 6 位数字。';

  @override
  String get castCodeSemantics => '投屏码，6 位数字';

  @override
  String get castStart => '开始投屏';

  @override
  String castPhaseConnecting(String name) {
    return '正在连接 $name…';
  }

  @override
  String castPhaseWaiting(String name) {
    return '等待 $name 确认…';
  }

  @override
  String get castPhaseWaitingBody => '请对方在他们的屏幕上点击「允许」。';

  @override
  String get castPhaseBroadcast => '等待开始直播…';

  @override
  String get castPhaseBroadcastBody => '点「开始直播」后开始投屏，可以在控制中心随时停止。';

  @override
  String castPhaseLive(String name) {
    return '正在投屏给 $name';
  }

  @override
  String get castPhaseEnded => '投屏已结束';

  @override
  String get castEndedLocal => '你已停止投屏。';

  @override
  String get castEndedRemote => '对方结束了投屏。';

  @override
  String get castEndedOther => '和对方设备的连接已断开。';

  @override
  String get nearRemoteSessionBody => '请在这台电脑前登录后再试。';

  @override
  String get nearbySasTitle => '安全码';

  @override
  String nearbySasSenderHint(String name) {
    return '请 $name 先确认它屏幕上显示的是同一个码，再点「允许」。';
  }

  @override
  String nearbySasReceiverHint(String name) {
    return '确认 $name 屏幕上显示的是同一个码。如果不一致，请拒绝。';
  }

  @override
  String get castEndedReplaced => '对方接收了另一台设备的投屏，这次投屏已结束。';

  @override
  String get castErrorReplacedTitle => '对方改为接收另一台设备的投屏';

  @override
  String get castErrorReplacedBody => '你的投屏还在连接时，对方接收了另一台设备的投屏。想在那台设备上显示你的屏幕，请再投一次。';

  @override
  String get castSendingTitle => '正在投屏';

  @override
  String castSendingScreen(int width, int height, int rate) {
    return '对方屏幕：$width × $height，$rate Hz';
  }

  @override
  String get castStop => '停止投屏';

  @override
  String get castStopShort => '停止';

  @override
  String get castStopAll => '全部停止';

  @override
  String get castDismiss => '知道了';

  @override
  String get castRetry => '重试';

  @override
  String get castChangeCode => '重新输入投屏码';

  @override
  String get castErrorCodeWrongTitle => '投屏码不对';

  @override
  String get castErrorCodeWrongBody => '请核对对方屏幕上的 6 位数字后重新输入。连续输错 5 次，对方会换一个新码。';

  @override
  String get castErrorCodeExpiredTitle => '投屏码已过期';

  @override
  String get castErrorCodeExpiredBody => '这个码已经用过或已更换。请看一下对方屏幕上现在的码，再试一次。';

  @override
  String get castErrorRejectedTitle => '对方拒绝了投屏';

  @override
  String get castErrorRejectedBody => '对方点了「拒绝」，或没有及时确认。先和对方说一声，再试一次。';

  @override
  String get castErrorBusyTitle => '对方设备正忙';

  @override
  String get castErrorBusyBody => '它正在处理别的请求，或正在接收另一路投屏。稍后再试。';

  @override
  String get castErrorReceiveDisabledTitle => '对方没有打开接收投屏';

  @override
  String get castErrorReceiveDisabledBody => '请在对方设备上打开「接收投屏」，然后重试。';

  @override
  String get castErrorUnsupportedTitle => '暂不支持';

  @override
  String get castErrorUnsupportedBody => '对方的版本还不能接收投屏，或这台设备没有可用的屏幕编码器。请把两台设备都更新到最新版本。';

  @override
  String get castErrorPolicyTitle => '投屏被策略禁止';

  @override
  String get castErrorPolicyBody => '管理员关闭了发送或接收投屏。请联系管理员。';

  @override
  String get castErrorUnreachableTitle => '连不上对方设备';

  @override
  String get castErrorUnreachableBody => '请确认对方在线，与你在同一个局域网或能连上服务器，并且防火墙没有拦截。';

  @override
  String get nearAppClosedTitle => '对方电脑上的 KubeDesk 没有打开';

  @override
  String get nearAppClosedBody => '那台电脑是开着的，但上面的 KubeDesk 应用没有打开。请在那台电脑上打开 KubeDesk，再试一次。';

  @override
  String get castErrorUnknownTitle => '无法开始投屏';

  @override
  String get castErrorUnknownBody => '连接时出了问题。请重试。';

  @override
  String get castReceiveTitle => '接收投屏';

  @override
  String get castReceiveBody => '打开后，附近的设备可以把画面投到这台设备上。';

  @override
  String get castReceiveOffNote => '关闭时，这台设备不会出现在其他设备的投屏列表里。';

  @override
  String get castCodeLabel => '投屏码';

  @override
  String get castCodeHow => '让对方在「投屏」里输入这个码，或用手机扫描二维码。每个码只能用一次，用过会自动更换。';

  @override
  String get castCodeFresh => '已更换';

  @override
  String get castCodeCopy => '复制投屏码';

  @override
  String get castCodeCopied => '投屏码已复制';

  @override
  String get castQrLabel => '带投屏码的二维码';

  @override
  String get castTrustedTitle => '信任的设备直接投屏';

  @override
  String get castTrustedBody => '同一账号的设备，和你以前允许过的设备，不用输入投屏码、也不用点确认，直接投到这台设备。默认关闭。';

  @override
  String castReceivingNow(String name) {
    return '正在接收 $name 的画面';
  }

  @override
  String get castReceivingControl => '你可以操作它';

  @override
  String get castReceivingShow => '查看';

  @override
  String get castStopReceiving => '停止接收';

  @override
  String get castOfferWindowTitle => '收到投屏请求';

  @override
  String castOfferHeadline(String name) {
    return '$name 想把画面投到这台设备';
  }

  @override
  String get castOfferSource => '投屏内容';

  @override
  String get castOfferSound => '声音';

  @override
  String get castOfferSoundOn => '在这台设备上播放';

  @override
  String get castOfferSoundOff => '不带声音';

  @override
  String get castOfferControl => '操作';

  @override
  String get castOfferControlOn => '对方允许你用键盘和鼠标操作这个画面。';

  @override
  String get castOfferControlOff => '只能观看';

  @override
  String get castOfferReplaces => '允许后，正在接收的投屏会结束。';

  @override
  String get castOfferFirstContact => '这台设备以前没有向你投过屏。认识对方再允许。';

  @override
  String get castOfferAllow => '允许投屏';

  @override
  String castViewerTitle(String name, String source) {
    return '$name · $source';
  }

  @override
  String get castViewerCanControl => '可以操作这个画面';

  @override
  String get castViewerViewOnly => '只能观看';

  @override
  String get castViewerControlHint => '对方允许你操作这个画面。';

  @override
  String get castViewerExitFullscreen => '退出全屏';

  @override
  String get castViewerEnterFullscreen => '全屏';

  @override
  String get castViewerWaiting => '正在等待画面…';

  @override
  String get castViewerEnded => '投屏已结束';

  @override
  String castBarOne(String name) {
    return '正在投屏给 $name';
  }

  @override
  String castBarMany(String name, int total, int others) {
    return '正在投屏给 $name 等 $total 台设备';
  }

  @override
  String castBarSource(String source) {
    return '投屏内容：$source';
  }

  @override
  String get castBarOpen => '打开';

  @override
  String get castWindowTitle => '正在投屏';

  @override
  String get serverSetupAddressLabel => '服务器地址';

  @override
  String get serverSetupAddressHint => 'example.com';

  @override
  String get serverSetupAddressHelp => '填写域名或 http(s) 地址即可，其余配置会自动获取。';

  @override
  String get serverSetupCheck => '检查服务器';

  @override
  String get serverSetupChecking => '正在检查…';

  @override
  String get serverSetupVerifyBody => '请把上面的指纹与服务器管理员公布的指纹对照。一致就说明连接的是正确的服务器。';

  @override
  String get serverSetupServerName => '服务器';

  @override
  String get serverSetupAddress => '地址';

  @override
  String get serverSetupFingerprint => '指纹';

  @override
  String get serverSetupCopyFingerprint => '复制指纹';

  @override
  String get serverSetupHttpTitle => '此地址使用的是明文 http';

  @override
  String get serverSetupHttpBody => '这条连接没有加密，传输层无法证明指纹的真实性。继续之前，请通过其他可信渠道核对指纹。';

  @override
  String get serverSetupHttpConfirm => '我已通过可信渠道核对过这个指纹';

  @override
  String get serverSetupAlreadyTrusted => '此服务器已被信任，指纹与你之前确认的一致。';

  @override
  String get serverSetupSelfSignedTitle => '这台服务器使用自签名证书';

  @override
  String get serverSetupSelfSignedBody => '它的身份由上面的指纹担保。请先找服务器管理员核对指纹，一致后再点「信任并继续」。';

  @override
  String get serverSetupSelfSignedTrusted => '自签证书 · 已核对指纹';

  @override
  String get serverSetupTrust => '信任并继续';

  @override
  String get serverSetupContinue => '继续';

  @override
  String get serverSetupSaving => '正在保存…';

  @override
  String get serverSetupErrorNetworkTitle => '连不上服务器';

  @override
  String get serverSetupErrorNetworkBody =>
      '服务器没有响应。请检查地址有没有写错、本机网络是否正常；如果服务器只提供 http，请在地址前加上 http://。';

  @override
  String get serverSetupErrorKeyTitle => '服务器密钥不一致';

  @override
  String get serverSetupErrorKeyBody =>
      '这台服务器给出的密钥与之前固定的不同：可能是管理员更换了密钥，也可能有人在窃听连接。请不要继续，向服务器管理员确认当前的指纹。';

  @override
  String get serverSetupErrorGenericTitle => '服务器检查失败';

  @override
  String serverSetupErrorGenericBody(String code) {
    return '出了点问题（错误码：$code）。请稍后重试。';
  }

  @override
  String onboardingWelcome(String product) {
    return '欢迎使用 $product';
  }

  @override
  String get onboardingWelcomeBody => '填入服务器地址就能开始连接，大约一分钟。';

  @override
  String get onboardingStepServer => '服务器';

  @override
  String get onboardingStepVerify => '核对';

  @override
  String get onboardingStepPermissions => '权限';

  @override
  String onboardingStepSemantics(int current, int total, String name) {
    return '第 $current 步，共 $total 步：$name';
  }

  @override
  String get onboardingLater => '稍后设置';

  @override
  String get onboardingPermissionsTitle => '允许远程控制这台电脑';

  @override
  String get onboardingPermissionsBody => '要让对方查看并控制这台电脑，系统需要你授予两项权限。也可以稍后在主页上再授权。';

  @override
  String get onboardingFinish => '完成';

  @override
  String get onboardingSkipForNow => '暂时跳过';

  @override
  String get permissionGuideScreenTitle => '屏幕录制';

  @override
  String get permissionGuideScreenBody => '让对方看到你的屏幕。';

  @override
  String get permissionGuideScreenOff => '不开的话，对方只能看到黑屏或壁纸。';

  @override
  String get permissionGuideAccessibilityTitle => '辅助功能';

  @override
  String get permissionGuideAccessibilityBody => '让对方用鼠标、键盘帮你操作；在远程应用里点按钮、输入文字，也靠它。';

  @override
  String get permissionGuideAccessibilityOff => '不开的话，对方只能看，不能操作。';

  @override
  String get permissionGuideAgentWhyTitle => '为什么要再授权一次？';

  @override
  String permissionGuideAgentWhyBody(String product) {
    return '后台代理是一个单独的小程序，系统把它当作另一个 App，所以要再授权一次。它让这台 Mac 在锁屏、或你关掉 $product 窗口后，对方也能连上来；不开的话，这些时候就连不上。';
  }

  @override
  String permissionGuideAgentName(String name) {
    return '在系统设置的列表里，它叫「$name」。';
  }

  @override
  String get permissionGuideReassure => '没有你的密码或批准，别人连不上这台 Mac。';

  @override
  String get permissionGuideGranted => '已授权';

  @override
  String get permissionGuideMissing => '未授权';

  @override
  String get permissionGuideOpenSettings => '打开系统设置';

  @override
  String permissionGuideRestartHint(String product) {
    return '屏幕录制权限会在 $product 重启后生效。后台服务会自动重启。';
  }

  @override
  String get permissionGuideRecheck => '重新检查';

  @override
  String get permissionGuideAllGranted => '权限已全部授予';

  @override
  String get permissionGuideNotNeededTitle => '无需额外授权';

  @override
  String get permissionGuideNotNeededBody => '这个系统不需要手动设置任何权限。';

  @override
  String get permissionGuideDialogTitle => '系统权限';

  @override
  String get permissionGuideAgentDialogTitle => '后台代理权限';

  @override
  String get permissionGuideHowItWorks => '点「打开系统设置」，窗口旁会出现一个小引导，照着做就行。';

  @override
  String get permissionGuideReopen => '重新打开应用';

  @override
  String get permissionGuideNeedsRestart => '重开后生效';

  @override
  String get permissionGuideReopenHint => '重新打开应用后，此权限才会生效。';

  @override
  String get permissionGuideInProgress => '等待开启';

  @override
  String get permissionGuideInProgressHint => '照着系统设置旁的小引导操作。';

  @override
  String get permissionGuideOpenAgain => '再次打开设置';

  @override
  String get permissionGuideSettingsClosedHint => '系统设置已关闭，准备好后可以再次打开。';

  @override
  String permissionGuideInstallTitle(String product) {
    return '先把 $product 放进「应用程序」';
  }

  @override
  String get permissionGuideInstallBody => '系统按 App 所在位置记录权限。我们会把它拷进「应用程序」，并从那里重新打开。';

  @override
  String permissionGuideInstallFinderBody(String product) {
    return '在访达中把 $product 从磁盘映像拖进「应用程序」，再从那里打开。';
  }

  @override
  String permissionGuideInstallTranslocatedBody(String product) {
    return '先退出 $product。在访达中把原始 App 拖进「应用程序」，再从那里打开。';
  }

  @override
  String permissionGuideInstallAgentNote(String product) {
    return '后台代理装在 $product 里面，会跟着一起过去。';
  }

  @override
  String get permissionGuideInstallAction => '拷贝到应用程序并打开';

  @override
  String get permissionGuideBusySessions => '请结束当前会话后重试。';

  @override
  String get permissionGuideErrorBusy => '系统设置还在打开，请稍后再试。';

  @override
  String get permissionGuideErrorFailed => '没能打开系统设置，请重试。';

  @override
  String get permissionGuideErrorNoRestart => '现在不需要重新打开应用。';

  @override
  String get permissionGuidePanelWhy => '为什么需要？';

  @override
  String get permissionGuidePanelWhyClose => '收起';

  @override
  String get permissionGuidePanelAgentWhy => '后台代理是单独的小程序，所以要再授权一次。有了它，锁屏或关掉窗口后，对方也能连上来。';

  @override
  String permissionGuidePanelDragLabel(String product) {
    return '拖到系统设置的列表里：$product';
  }

  @override
  String get permissionGuidePanelDragHelp => '把这个图标拖进系统设置里的 App 列表。';

  @override
  String get permissionGuidePanelWaiting => '正在打开系统设置…';

  @override
  String permissionGuidePanelDragTitle(String product) {
    return '把 $product 拖进列表';
  }

  @override
  String get permissionGuidePanelDragHint => '已在列表里？直接打开开关。';

  @override
  String permissionGuidePanelToggleTitle(String product) {
    return '打开 $product 的开关';
  }

  @override
  String get permissionGuidePanelToggleHint => '列表里没有？把图标拖进去。';

  @override
  String permissionGuidePanelGrantedTitle(String permission) {
    return '$permission已开启';
  }

  @override
  String permissionGuidePanelGrantedRestart(String product) {
    return '重新打开 $product 后生效。';
  }

  @override
  String get permissionGuidePanelRestartTitle => '重新打开后生效';

  @override
  String permissionGuidePanelRestartBody(String product) {
    return '回到 $product，点「重新打开应用」。';
  }

  @override
  String get permissionGuidePanelInstallTitle => '先放进「应用程序」';

  @override
  String permissionGuidePanelInstallBody(String product) {
    return '把 $product 拷进「应用程序」，从那里打开。';
  }

  @override
  String get permissionGuidePanelInstallFinderBody => '在访达中把原始 App 拖进「应用程序」。';

  @override
  String get serverSetupPrivacy =>
      '使用默认服务器时，连接所需的元数据（设备 ID、IP 地址等）会经过项目运营的公共服务器，你也可以填写自己的服务器。自动检查更新可以在设置中关闭。';

  @override
  String get privacyLinkLabel => '隐私说明';

  @override
  String get privacyPageUrl => 'https://desk.usekube.com/privacy/';

  @override
  String privacyLinkFailed(String url) {
    return '没能打开浏览器。隐私说明在 $url';
  }

  @override
  String get powerCountChanged => '连接的人数有变化，请再确认一次';

  @override
  String get rdpOpen => '用系统远程桌面打开';

  @override
  String get rdpOpening => '正在打开远程桌面…';

  @override
  String get rdpIntroBody => '登录后，对方电脑的屏幕会锁定。请用那台电脑的 Windows 账户和密码登录，不是 KubeDesk 的密码。';

  @override
  String get rdpIntroAddress =>
      '远程桌面里显示的地址是 127.0.0.1，还可能提示无法验证对方的身份。这都是正常的：连接经过 KubeDesk，身份已经验证过，内容也已加密。';

  @override
  String get rdpNoAppTitle => '还没有安装 Windows App';

  @override
  String get rdpNoAppBody => '在 Mac 上，远程桌面需要用微软的免费应用 Windows App 打开。请先从 App Store 安装，再试一次。';

  @override
  String get rdpNoAppGet => '打开 App Store';

  @override
  String get rdpOffTitle => '对方没有开启远程桌面';

  @override
  String get rdpOffBody => '请在那台电脑上打开“设置 › 系统 › 远程桌面”，开启后再试。Windows 家庭版没有这项功能。';

  @override
  String get rdpDeniedTitle => '对方不允许端口转发';

  @override
  String get rdpDeniedBody => '系统远程桌面要通过端口转发连接，而那台电脑目前不允许端口转发。';

  @override
  String get rdpDeniedHint =>
      '管理员可以在管理后台的“策略 › 权限 › 端口转发”里开启。如果那台电脑用的是免安装版 KubeDesk，还要在它的“设置 › 本机安全 › 默认权限”里选中“端口转发”。';

  @override
  String get rdpOldPeerTitle => '请先更新对方的 KubeDesk';

  @override
  String get rdpOldPeerBody => '那台电脑上的 KubeDesk 版本较旧，用远程桌面登录后连接会马上断开。请更新后再试。';

  @override
  String get rdpClientFailedTitle => '远程桌面没有打开';

  @override
  String get rdpClientFailedBody => '这台电脑上的远程桌面程序无法启动，连接已关闭。';

  @override
  String rdpTunnelTitle(String name) {
    return '远程桌面 · $name';
  }

  @override
  String get rdpTunnelWaiting => '等待登录';

  @override
  String get rdpTunnelConnected => '已连接';

  @override
  String get rdpTunnelReconnecting => '网络中断，正在重新连接';

  @override
  String get rdpTunnelLost => '连接已断开';

  @override
  String get rdpTunnelReopen => '重新打开';

  @override
  String get appShortcutTooltip => '快捷方式';

  @override
  String get appShortcutTooltipAdded => '已添加快捷方式，点这里管理';

  @override
  String get appShortcutHint => '不用先打开 KubeDesk，直接从开始菜单、桌面或任务栏打开这个应用。';

  @override
  String get appShortcutHintMac => '不用先打开 KubeDesk，直接从启动台或程序坞打开这个应用。';

  @override
  String get appShortcutAddMenu => '添加到开始菜单';

  @override
  String get appShortcutAddDesktop => '添加到桌面';

  @override
  String get appShortcutAddApplications => '添加到应用程序';

  @override
  String get appShortcutInMenu => '已在开始菜单';

  @override
  String get appShortcutOnDesktop => '已在桌面';

  @override
  String get appShortcutInApplications => '已在应用程序';

  @override
  String get appShortcutRemove => '移除快捷方式';

  @override
  String appShortcutName(String app, String device) {
    return '$app（$device）';
  }

  @override
  String get appShortcutDone => '已添加快捷方式';

  @override
  String get appShortcutRemoved => '已移除快捷方式';

  @override
  String get appShortcutFailed => '没能添加快捷方式';

  @override
  String get appShortcutRemoveFailed => '没能移除快捷方式';

  @override
  String appNotificationSource(String app, String device) {
    return '来自「$device」上的 $app';
  }

  @override
  String trayOpenApp(String product) {
    return '打开 $product';
  }

  @override
  String get trayRemoteApps => '正在使用的远程应用';

  @override
  String trayAppUnread(String label, String badge) {
    return '$label · 未读 $badge';
  }

  @override
  String get trayQuit => '退出';

  @override
  String appLinkOpening(String app, String device) {
    return '正在打开 $app（$device）…';
  }

  @override
  String appLinkStepStarting(String app) {
    return '正在对方电脑上启动 $app…';
  }

  @override
  String get appLinkStepWindows => '等待应用窗口出现…';

  @override
  String get appLinkHint => '连上后只会留下应用的窗口。';

  @override
  String appLinkFailedMessage(String reason) {
    return '原因：$reason';
  }

  @override
  String get settingsSectionRemoteApps => '远程应用';

  @override
  String get settingsIslandStyleHint => '远程应用窗口顶部的控件，收起时是什么样子。';

  @override
  String get settingsIslandCapsuleHint => '用文字显示状态';

  @override
  String get settingsIslandBarHint => '用颜色和形状显示状态';

  @override
  String get settingsIslandHover => '鼠标移上去时自动展开';

  @override
  String get settingsIslandHoverHint => '关掉后，点击灵动岛才展开。';

  @override
  String get settingsKeepInTray => '关闭主窗口后留在托盘';

  @override
  String get settingsKeepInTrayHint => '有远程应用开着时，关闭主窗口只是把它收起来，应用窗口照常使用。要退出，请在托盘菜单里选「退出」。';

  @override
  String get settingsKeepInMenuBar => '关闭主窗口后留在菜单栏';

  @override
  String get settingsKeepInMenuBarHint => '有远程应用开着时，关闭主窗口只是把它收起来，应用窗口照常使用。要退出，请在菜单栏图标里选「退出」。';

  @override
  String get settingsAppNotifications => '远程应用的通知';

  @override
  String get settingsAppNotificationsHint =>
      '对方电脑上远程应用弹出的通知，在这台电脑上也提醒你。下面可以按电脑和应用分别关闭。只能读到对方系统开放的内容，不保证一条不漏。';

  @override
  String get settingsAppNotificationsEmpty => '用过的远程应用会列在这里。';

  @override
  String settingsAppNotificationsFor(String app, String device) {
    return '「$device」上 $app 的通知';
  }

  @override
  String get settingsAppHasShortcut => '有快捷方式';

  @override
  String get secondUseTitle => '把其他设备当副屏';

  @override
  String get secondUseBody => '选一台设备，它会显示这台电脑多出来的一块屏，你可以用那台设备的触摸、鼠标和键盘在上面操作。';

  @override
  String get secondUseAction => '当副屏';

  @override
  String get secondDisplayTitle => '当别人的副屏';

  @override
  String get secondDisplayBody => '连到另一台电脑，在这台设备上显示它多出来的一块屏。';

  @override
  String get secondDisplayAction => '连接一台电脑…';

  @override
  String get secondNeedsHostTitle => '这台设备只能当副屏';

  @override
  String get secondUseEmptyTitle => '还没有可以当副屏的设备';

  @override
  String get secondUseEmptyBody => '在对方设备上打开「接收投屏」，它就会出现在这里。';

  @override
  String get secondSessionsTitle => '正在使用的副屏';

  @override
  String secondSessionHost(String name) {
    return '$name 是这台电脑的副屏';
  }

  @override
  String secondSessionDisplay(String name) {
    return '这台设备是 $name 的副屏';
  }

  @override
  String secondSessionSideRate(String side, int width, int height, int rate) {
    return '$side · $width × $height · $rate Hz';
  }

  @override
  String secondSessionSide(String side, int width, int height) {
    return '$side · $width × $height';
  }

  @override
  String get secondPhaseConnecting => '正在连接…';

  @override
  String get secondPhaseWaiting => '等待对方确认';

  @override
  String get secondPhaseLive => '使用中';

  @override
  String get secondPhaseReconnecting => '正在重连…';

  @override
  String get secondPhaseEnded => '已结束';

  @override
  String get secondStop => '停止';

  @override
  String get secondChangeSide => '换个位置';

  @override
  String get secondEndedLocal => '你已结束副屏。';

  @override
  String get secondEndedRemote => '对方结束了副屏。';

  @override
  String get secondEndedOther => '和对方设备的连接已断开。';

  @override
  String get secondSideLeft => '左侧';

  @override
  String get secondSideRight => '右侧';

  @override
  String get secondSideTop => '上方';

  @override
  String get secondSideBottom => '下方';

  @override
  String get secondSideMain => '主屏';

  @override
  String get secondSideHostPrompt => '在这台电脑的显示布局中选择一个方向';

  @override
  String get secondSideDisplayPrompt => '在对方电脑的显示布局中选择一个方向';

  @override
  String get secondSideHint => '这个方向上的其他屏幕可能会排在主屏和副屏之间。';

  @override
  String get secondSupportNoDriverTitle => '还没有安装虚拟显示驱动';

  @override
  String get secondSupportNoDriverBody => '要把其他设备当副屏，这台电脑需要虚拟显示驱动。它不随 KubeDesk 默认安装，点「安装驱动」就可以装上。';

  @override
  String get secondSupportRemoteSessionTitle => '这是远程桌面会话';

  @override
  String get secondSupportRemoteSessionBody => 'Windows 只在这台电脑本机登录的会话里提供虚拟显示器。请在电脑前登录，或断开远程桌面后再试。';

  @override
  String get secondSupportOsTooOldTitle => '系统版本太旧';

  @override
  String get secondSupportOsTooOldBody => '这个版本的系统不能添加虚拟显示器。请升级系统后再来。';

  @override
  String get secondSupportDisabledTitle => '设置里关闭了虚拟显示器';

  @override
  String get secondSupportDisabledBody => '请在设置里打开「允许控制端和副屏使用虚拟显示器」。「画面匹配窗口」也用这个开关。';

  @override
  String get secondSupportPlatformTitle => '这个系统暂时不能当主机';

  @override
  String get secondSupportPlatformBody => '目前只有 Windows 和 Mac 电脑可以把其他设备当副屏。这台设备仍然可以当它们的副屏。';

  @override
  String get secondSupportPolicyTitle => '副屏被策略禁止';

  @override
  String get secondSupportPolicyBody => '管理员关闭了副屏功能。请联系管理员。';

  @override
  String get secondSupportOpenSettings => '前往设置';

  @override
  String secondUseDialogTitle(String name) {
    return '把 $name 当副屏';
  }

  @override
  String get secondUseCodeHint => '在对方设备的「接收投屏」里查看 6 位数字。不填的话，要等对方点击允许。';

  @override
  String get secondUseStart => '当副屏';

  @override
  String secondUseConnecting(String name) {
    return '正在连接 $name…';
  }

  @override
  String secondUseWaiting(String name) {
    return '等待 $name 确认…';
  }

  @override
  String secondUseLive(String name) {
    return '$name 已成为副屏';
  }

  @override
  String get secondUseLiveBody => '把窗口拖过那条边，就能移到副屏上。';

  @override
  String get secondBecomeDialogTitle => '当一台电脑的副屏';

  @override
  String get secondBecomeComputer => '电脑';

  @override
  String get secondBecomeIdLabel => '设备 ID 或地址';

  @override
  String get secondBecomeNearby => '局域网里找到的';

  @override
  String get secondBecomeBook => '我的设备';

  @override
  String get secondBecomePassword => '密码';

  @override
  String get secondBecomePasswordHint => '对方电脑的密码。不填的话，要等对方点击允许。';

  @override
  String get secondBecomeStart => '连接';

  @override
  String secondBecomeConnecting(String name) {
    return '正在连接 $name…';
  }

  @override
  String secondBecomeWaiting(String name) {
    return '等待 $name 确认…';
  }

  @override
  String get secondBecomeNoHost => '请选择一台电脑，或输入它的 ID。';

  @override
  String get secondErrorNoDriverTitle => '没有虚拟显示驱动';

  @override
  String get secondErrorNoDriverBody => '要当主机的那台电脑还没有安装虚拟显示驱动。请在那台电脑上打开 附近设备 › 副屏，安装驱动。';

  @override
  String get secondErrorDisabledTitle => '虚拟显示器已关闭';

  @override
  String get secondErrorDisabledBody => '请在做主机的那台电脑的设置里打开「允许控制端和副屏使用虚拟显示器」。';

  @override
  String get secondErrorPolicyTitle => '副屏被策略禁止';

  @override
  String get secondErrorPolicyBody => '管理员关闭了副屏功能。请联系管理员。';

  @override
  String get secondErrorBusyTitle => '已经在使用';

  @override
  String get secondErrorBusyBody => '那台电脑或设备正在用于另一块副屏。稍后再试。';

  @override
  String get secondErrorDisplayFailedTitle => '未能添加虚拟屏';

  @override
  String get secondErrorDisplayFailedBody => '请稍后重试。';

  @override
  String get secondErrorRejectedTitle => '对方拒绝了';

  @override
  String get secondErrorRejectedBody => '对方点了「拒绝」，或没有及时确认。先和对方说一声，再试一次。';

  @override
  String get secondErrorUnsupportedTitle => '这里暂不支持副屏';

  @override
  String get secondErrorUnsupportedBody => '对方的版本还不能这样用，或这个系统不能当主机。请把两台设备都更新到最新版本。';

  @override
  String get secondErrorUnknownTitle => '无法设置副屏';

  @override
  String get secondErrorUnknownBody => '连接时出了问题。请重试。';

  @override
  String secondSessionToggleTitle(String name) {
    return '把 $name 也当副屏';
  }

  @override
  String secondSessionToggleBody(String name) {
    return '$name 的屏幕会显示这台电脑多出来的一块屏。';
  }

  @override
  String get secondSessionSideMenu => '放在哪一侧';

  @override
  String get secondSessionToggleFailed => '无法更改副屏设置，请重试。';

  @override
  String get secondViewerExit => '退出副屏';

  @override
  String secondViewerReconnecting(String name) {
    return '正在重新连接 $name…';
  }

  @override
  String get secondViewerReconnectingBody => '副屏会保留一小会儿，连接一直没有恢复就会关闭。';

  @override
  String get secondViewerEnded => '副屏已结束';

  @override
  String get homeServerRetryNow => '立即重试';

  @override
  String get settingsServerReconnect => '重新连接';

  @override
  String get connectServerUnavailableTitle => '连不上服务器';

  @override
  String connectServerUnavailableBody(String id) {
    return '与你的服务器之间的连接断开了，没能查找 $id。对方设备本身可能没有问题。';
  }

  @override
  String get connectServerUnavailableHint => '应用会一直尝试重新连接。稍后再试，或检查网络和服务器地址。';

  @override
  String get accountListStale => '暂时连不上服务器，显示的是上次的列表';

  @override
  String get hostServiceOtherSessionTitle => '由后台服务托管';

  @override
  String get hostServiceOtherSessionBody => '你是通过远程桌面登录的，这里不显示这台电脑的 ID 和密码。';

  @override
  String get hostServiceOtherSessionWhyHeading => '为什么这里没有 ID';

  @override
  String get hostServiceOtherSessionWhy =>
      '这台电脑由后台服务托管，它服务的是在电脑前登录的用户。你现在是通过远程桌面登录的，所以这里不显示它的 ID 和密码。';

  @override
  String get hostServiceOtherSessionMoreHeading => '还能做什么';

  @override
  String get hostServiceOtherSessionMore => '连接别的设备的功能照常可用。你在电脑前登录后，这里会自动切换成显示 ID 和一次性密码。';

  @override
  String get hostServiceLearnMore => '了解更多';

  @override
  String get hostServiceStarting => '正在连接后台服务…';

  @override
  String get serverErrorKeyMismatch => '服务器的身份和这台设备记住的不一致，可能是服务器重装过，也可能有人冒充。请向管理员确认后，在服务器设置里重新信任。';

  @override
  String get serverErrorProtocol => '服务器版本和这个 App 不兼容，请更新 App 或服务器。';

  @override
  String get serverErrorRejected => '服务器拒绝了这台设备，请联系管理员。';

  @override
  String get serverErrorInvalidArgument => '服务器地址或设备 ID 无效，请检查服务器设置。';

  @override
  String get serverErrorInvalidKey => '服务器不接受这台设备的身份，请联系管理员。';

  @override
  String get serverErrorIdTaken => '这台设备的 ID 已被占用，请联系管理员。';

  @override
  String get serverErrorBlocked => '这台设备或所在的网络已被服务器停用，无法注册。如有疑问，请联系服务器管理员。';

  @override
  String get serverErrorRateLimited => '服务器暂时限制了这个网络的注册请求。请稍后再试，或联系服务器管理员。';

  @override
  String get serverErrorGeneric => '连不上服务器，应用已停止自动重试。请检查网络和服务器设置，然后重试。';

  @override
  String get serverErrorShow => '查看详情';

  @override
  String get serverErrorHide => '收起';

  @override
  String get sessionToolbarDisplays => '切换显示器';

  @override
  String sessionDisplayItem(String name, int width, int height) {
    return '$name（$width×$height）';
  }

  @override
  String get sessionDisplayPrimary => '主屏';

  @override
  String get sessionToolbarScaleMode => '显示方式';

  @override
  String get sessionScaleFit => '适应窗口';

  @override
  String get sessionScaleOriginal => '原始大小';

  @override
  String get sessionScaleStretch => '拉伸填满';

  @override
  String get sessionToolbarQuality => '画质';

  @override
  String get sessionQualityAuto => '自动';

  @override
  String get sessionQualitySpeed => '速度优先';

  @override
  String get sessionQualityBalanced => '均衡';

  @override
  String get sessionQualityQuality => '画质优先';

  @override
  String get sessionQualityCustom => '自定义';

  @override
  String sessionQualityFps(int fps) {
    return '帧率：$fps fps';
  }

  @override
  String sessionQualityBitrate(int kbps) {
    return '码率：$kbps kbps';
  }

  @override
  String get sessionToolbarViewOnly => '仅查看';

  @override
  String get sessionViewOnlyOnHint => '当前仅查看，点击后可以操作。';

  @override
  String get sessionViewOnlyOffHint => '点击切换为仅查看。';

  @override
  String get sessionViewOnlyBadge => '仅查看';

  @override
  String get sessionToolbarKeyboard => '键盘模式';

  @override
  String get sessionKeyboardMapped => '按键映射';

  @override
  String get sessionKeyboardMappedHint => '按物理键位发送，适合快捷键和游戏。';

  @override
  String get sessionKeyboardTranslate => '字符翻译';

  @override
  String get sessionKeyboardTranslateHint => '按输入的字符发送，遵循本机键盘布局。';

  @override
  String get sessionCtrlAltDel => '发送 Ctrl+Alt+Del';

  @override
  String get sessionCtrlAltDelSent => '已发送 Ctrl+Alt+Del';

  @override
  String get sessionClipboardOn => '剪贴板同步已开启';

  @override
  String get sessionClipboardOff => '剪贴板同步已关闭';

  @override
  String sessionClipboardSent(String summary) {
    return '最近发送：$summary';
  }

  @override
  String sessionClipboardReceived(String summary) {
    return '最近收到：$summary';
  }

  @override
  String get sessionFiles => '文件传输';

  @override
  String get sessionChat => '聊天';

  @override
  String get sessionFullscreen => '全屏';

  @override
  String get sessionExitFullscreen => '退出全屏';

  @override
  String get sessionExitFullscreenHint => '也可以连按两次 Esc。';

  @override
  String get sessionInfo => '连接信息';

  @override
  String get sessionDisconnect => '断开连接';

  @override
  String get sessionPinToolbar => '固定工具栏';

  @override
  String get sessionUnpinToolbar => '自动隐藏工具栏';

  @override
  String get sessionToolbarLabel => '会话工具栏';

  @override
  String get sessionHideToolbar => '隐藏工具栏';

  @override
  String get sessionHideToolbarHint => '只对当前会话有效。按 Ctrl+Alt+Shift+T，或在窗口标签的右键菜单里，可以叫回来。';

  @override
  String get sessionToolbarHiddenNote => '工具栏已隐藏，按 Ctrl+Alt+Shift+T 可以叫回来。';

  @override
  String get sessionToolbarDrag => '拖动以移动工具栏';

  @override
  String get sessionCollapseToolbar => '收起工具栏';

  @override
  String get sessionCollapseToolbarHint => '点顶部的小条，或按 Ctrl+Alt+Shift+T，可以再展开。';

  @override
  String get sessionInfoPeer => '远端设备';

  @override
  String get sessionInfoPath => '连接方式';

  @override
  String get sessionPathDirect => '直连';

  @override
  String get sessionPathRelayQuic => '中继 (QUIC)';

  @override
  String get sessionPathRelayWs => '中继 (WebSocket)';

  @override
  String get sessionPathLan => '局域网直连';

  @override
  String get sessionPathInternet => '公网直连';

  @override
  String get sessionPathOverlay => '组网直连';

  @override
  String get sessionPathLanShort => '局域网';

  @override
  String get sessionPathInternetShort => '公网';

  @override
  String get sessionPathOverlayShort => '组网';

  @override
  String get sessionPathHintLan => '同一局域网内的点对点连接，通常最快。';

  @override
  String get sessionPathHintInternet => '两台设备经打洞建立的点对点连接，数据不经服务器转发。';

  @override
  String get sessionPathHintOverlay => '数据经组网工具、VPN 或代理（例如 Tailscale）转发。它们自己也可能在走中继，所以不一定比中继快。';

  @override
  String get sessionPathHintDirect => '两台设备之间的点对点连接，数据不经服务器转发。';

  @override
  String get sessionPathHintRelayQuic => '数据经中继服务器（QUIC）转发，直连走不通时使用。';

  @override
  String get sessionPathHintRelayWs => '数据经中继服务器（WebSocket）转发，用于限制 UDP 的网络，延迟通常更高。';

  @override
  String get sessionInfoRtt => '延迟';

  @override
  String get sessionInfoFps => '帧率';

  @override
  String get sessionInfoBitrate => '码率';

  @override
  String get sessionInfoTraffic => '流量（约）';

  @override
  String sessionTrafficValue(String sent, String received) {
    return '↑ $sent  ↓ $received';
  }

  @override
  String get sessionTrafficHint => '本次会话已发送（↑）和已接收（↓）的数据量。按加密后的应用层数据统计，不含连接本身的封装开销，所以只是约数。';

  @override
  String sessionTrafficSpoken(String sent, String received) {
    return '已发送 $sent，已接收 $received';
  }

  @override
  String get sessionInfoCodec => '编码';

  @override
  String get sessionInfoDecode => '解码耗时';

  @override
  String get sessionInfoSas => '安全码';

  @override
  String get sessionSasHint => '与对方电脑上显示的安全码比对。如果不一致，连接可能被中间人拦截。';

  @override
  String get sessionInfoStatsOverlay => '在画面上显示统计信息';

  @override
  String sessionUnitMs(int value) {
    return '$value 毫秒';
  }

  @override
  String sessionUnitFps(int value) {
    return '$value 帧/秒';
  }

  @override
  String sessionUnitKbps(int value) {
    return '$value kbps';
  }

  @override
  String sessionUnitDecodeMs(String value) {
    return '$value 毫秒';
  }

  @override
  String sessionConnecting(String name) {
    return '正在连接 $name…';
  }

  @override
  String get sessionAuthenticating => '正在验证身份…';

  @override
  String sessionWaitingApproval(String name) {
    return '等待 $name 确认连接…';
  }

  @override
  String get sessionWaitingApprovalHint => '需要对方电脑上的用户点击“允许”。';

  @override
  String get sessionWaitingPicture => '正在等待画面…';

  @override
  String get sessionEndedTitle => '会话已结束';

  @override
  String get sessionEndedLocal => '你已断开连接。';

  @override
  String get sessionEndedRemote => '对方结束了会话。';

  @override
  String get sessionEndedOffline => '设备已离线。';

  @override
  String get sessionEndedNotFound => '找不到该设备。';

  @override
  String get sessionEndedWrongPassword => '密码被拒绝。';

  @override
  String get sessionEndedRejected => '对方拒绝了请求。';

  @override
  String get sessionEndedTimeout => '对方没有及时响应。';

  @override
  String get sessionEndedPeerKeyChanged => '设备的身份密钥发生了变化。请重新连接并查看警告。';

  @override
  String get sessionEndedServerKeyMismatch => '服务器身份与已信任的不一致。';

  @override
  String get sessionEndedRateLimited => '尝试次数过多，请稍后再试。';

  @override
  String get sessionEndedNetwork => '网络连接已中断。';

  @override
  String get sessionEndedUnknown => '会话意外结束。';

  @override
  String get sessionCloseTab => '关闭标签页';

  @override
  String get sessionDisconnectConfirmTitle => '确定要断开吗？';

  @override
  String sessionDisconnectConfirmBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '还有 $count 个文件传输正在进行，断开后会停止。',
    );
    return '$_temp0';
  }

  @override
  String get sessionPanelFiles => '文件';

  @override
  String get sessionPanelChat => '聊天';

  @override
  String get sessionClosePanel => '关闭面板';

  @override
  String get sessionResizePanel => '调整面板大小';

  @override
  String get sessionAppViewTitle => '远程应用…';

  @override
  String get sessionAppViewHint => '把对方电脑上的一个应用单独拿出来，像本地应用一样用';

  @override
  String get sessionAppViewLoading => '正在打开…';

  @override
  String sessionAppViewInUse(String app) {
    return '$app 已在独立窗口中打开';
  }

  @override
  String get sessionAppViewGoToWindow => '切到它的窗口';

  @override
  String get sessionAppViewEndEntry => '结束远程应用';

  @override
  String sessionAppViewOccupiedBy(String name) {
    return '$name 正在使用远程应用';
  }

  @override
  String get sessionAppViewOccupiedUnknown => '另一个连接正在使用远程应用';

  @override
  String get sessionAppViewTakeOver => '接管…';

  @override
  String sessionAppViewTakeOverHint(String name) {
    return '会结束 $name 正在用的远程应用，换成你选的';
  }

  @override
  String get sessionAppViewTakeOverHintUnknown => '会结束另一个连接正在用的远程应用，换成你选的';

  @override
  String get sessionAppViewNeedMulti => '对方电脑一次只能发送一块屏幕，而远程应用需要单独占一块';

  @override
  String get sessionAppWhyUnsupported => '对方电脑还不支持（需要 macOS 14 或更高版本，并更新 KubeDesk）';

  @override
  String get sessionAppWhyDisabled => '对方没有允许使用虚拟显示器（请在对方的「设置 › 被控端安全」里打开「允许控制端使用虚拟显示器」）';

  @override
  String get sessionAppWhyViewDenied => '这个连接没有查看对方屏幕的权限';

  @override
  String get sessionAppWhyInputDenied => '这个连接没有操控对方电脑的权限';

  @override
  String get sessionAppWhyScreenRecording => '对方电脑没有给 KubeDesk「屏幕录制」权限（系统设置 › 隐私与安全性）';

  @override
  String get sessionAppWhyAccessibility => '对方电脑没有给 KubeDesk「辅助功能」权限，没法移动应用的窗口';

  @override
  String get sessionAppWhyOccupied => '另一个连接正在使用远程应用';

  @override
  String get sessionAppWhyControl => '你没有控制权，请先接手控制';

  @override
  String get sessionAppWhySize => '窗口大小超出范围';

  @override
  String get sessionAppWhyAppNotFound => '这个应用已经不在对方的应用清单里了';

  @override
  String get sessionAppWhyLaunch => '对方电脑没能打开这个应用';

  @override
  String get sessionAppWhyNoWindow => '应用没有及时打开窗口';

  @override
  String get sessionAppWhyBusy => '这个应用的窗口正被对方电脑上的别的功能占用，或还在还原，请稍后再试';

  @override
  String get sessionAppWhyCreation => '对方电脑没能创建虚拟屏';

  @override
  String get sessionAppWhyMove => '对方电脑没能移动应用的窗口';

  @override
  String get sessionAppWhyCapture => '对方电脑没能采集应用的画面';

  @override
  String get sessionAppWhyNotActive => '已经没有在用的远程应用了';

  @override
  String get appPickerTitle => '选择要用的应用';

  @override
  String appPickerIntro(String device) {
    return '应用会在独立的窗口里打开，像本地应用一样用，不会带出「$device」的其他桌面内容。';
  }

  @override
  String get appPickerSearch => '搜索应用';

  @override
  String get appPickerRunning => '正在运行';

  @override
  String get appPickerOthers => '其他应用';

  @override
  String get appPickerEmptyTitle => '没有可以打开的应用';

  @override
  String get appPickerEmptyBody => '对方电脑的应用清单里还没有应用。';

  @override
  String appPickerNoMatch(String query) {
    return '没有叫「$query」的应用';
  }

  @override
  String get appPickerLoading => '正在读取应用清单…';

  @override
  String appPickerFailed(String reason) {
    return '没能读取应用清单：$reason';
  }

  @override
  String appPickerOpen(String app) {
    return '打开 $app';
  }

  @override
  String appPickerCannotOpen(String app) {
    return '$app 没在运行，也不能从这里启动';
  }

  @override
  String appPickerTakeOverBanner(String name) {
    return '$name 正在使用远程应用。在这里打开会结束 TA 的远程应用。';
  }

  @override
  String get appPickerTakeOverBannerUnknown => '另一个连接正在使用远程应用。在这里打开会结束它的远程应用。';

  @override
  String get appPickerTakeOverNeedControl => '要接管远程应用，请先接手控制。';

  @override
  String appViewWindowTitle(String app) {
    return '$app · 远程';
  }

  @override
  String appViewOpening(String app, String device) {
    return '正在「$device」上打开 $app…';
  }

  @override
  String appViewOpeningTakeOver(String app) {
    return '正在接管并打开 $app…';
  }

  @override
  String get appViewOpeningHint => '对方电脑正在准备应用的窗口，可能要几秒。';

  @override
  String get appViewOpeningToolbarHint => '打开后，把鼠标停在窗口顶部中间，或按 Ctrl+Alt+Shift+T，可以呼出它的控制按钮和菜单。';

  @override
  String appViewStartFailed(String app) {
    return '没能打开 $app';
  }

  @override
  String appViewStartFailedReason(String reason) {
    return '$reason';
  }

  @override
  String get appViewRetry => '重试';

  @override
  String get appViewCloseWindow => '关闭窗口';

  @override
  String get appViewReopen => '重新打开';

  @override
  String get appViewResizing => '正在调整大小…';

  @override
  String get appViewToolbarLabel => '远程应用工具栏';

  @override
  String appViewChipTip(String app, String device) {
    return '$app，来自「$device」';
  }

  @override
  String get appViewFullDesktop => '切到完整桌面';

  @override
  String get appViewFullDesktopTip => '切到完整桌面：在会话窗口里查看对方电脑的整个桌面，这个窗口保持打开。';

  @override
  String appViewKeyMappingLabel(String cmd) {
    return 'Ctrl → $cmd';
  }

  @override
  String appViewKeyMappingOnTip(String cmd, String win) {
    return 'Ctrl/$cmd 映射已开启：把 Ctrl 当作 $cmd 发送，$win 键当作 Ctrl。点一下改为原样发送。';
  }

  @override
  String appViewKeyMappingOffTip(String cmd, String win) {
    return 'Ctrl/$cmd 映射已关闭：按键原样发送。点一下改为把 Ctrl 当作 $cmd 发送，$win 键当作 Ctrl。';
  }

  @override
  String appViewKeyMappingFailed(String reason) {
    return '没能切换按键映射：$reason';
  }

  @override
  String get appViewEnd => '结束远程应用';

  @override
  String get appViewEndShort => '结束';

  @override
  String get appViewEndTip => '结束远程应用。应用本身继续在对方电脑上运行，它的窗口会回到对方的屏幕上。';

  @override
  String get appViewToolbarHowTo => '把鼠标在窗口顶部中间停一会儿，或按 Ctrl+Alt+Shift+T，可以呼出这个工具条。';

  @override
  String get appViewToolbarEscHint => '按 Esc 收起。';

  @override
  String appViewEndFailed(String reason) {
    return '没能结束远程应用：$reason';
  }

  @override
  String appViewResizeFailed(String reason) {
    return '远程应用没能跟上窗口大小：$reason';
  }

  @override
  String get appViewNoticeInputBlocked => '点到了不属于这个应用的地方，没有发出去';

  @override
  String appViewNoticeInputBlockedBy(String owner) {
    return '点到了「$owner」的窗口，没有发出去';
  }

  @override
  String appViewNoticeForeground(String name) {
    return '对方电脑上「$name」跑到了前台，键盘输入暂时发不到这个应用';
  }

  @override
  String get appViewNoticeForegroundUnknown => '对方电脑上有别的应用跑到了前台，键盘输入暂时发不到这个应用';

  @override
  String appViewNoticeSystem(String name) {
    return '被控端弹出了「$name」对话框，在应用画面里看不到';
  }

  @override
  String get appViewNoticeSystemUnknown => '被控端弹出了系统对话框，在应用画面里看不到';

  @override
  String appViewEndedAppExited(String app) {
    return '对方电脑上的 $app 已退出';
  }

  @override
  String appViewEndedTakenOver(String name) {
    return '$name 接管了远程应用';
  }

  @override
  String get appViewEndedTakenOverUnknown => '另一个连接接管了远程应用';

  @override
  String get appViewEndedHost => '对方电脑结束了远程应用';

  @override
  String get appViewEndedFailed => '远程应用出错，已结束';

  @override
  String appViewEndedBecause(String reason) {
    return '远程应用已结束：$reason';
  }

  @override
  String get appViewEndedBody => '带过来的窗口已经回到对方电脑上原来的位置。';

  @override
  String get appViewEndedDisconnected => '连接已断开，远程应用也随之结束';

  @override
  String get appPickerClearSearch => '清除';

  @override
  String get appViewFullDesktopAction => '切到完整桌面';

  @override
  String get appViewEndedBodyExited => '它在对方电脑上已经关闭，这里没有可显示的内容了。';

  @override
  String get appWindowPaused => '已暂停';

  @override
  String get appWindowPausedHint => '点一下这个窗口，会自动恢复显示。';

  @override
  String get appWindowButtonClose => '关闭窗口';

  @override
  String get appWindowButtonMinimize => '最小化窗口';

  @override
  String get appWindowButtonMaximize => '最大化窗口';

  @override
  String get appWindowButtonRestore => '还原窗口大小';

  @override
  String appViewStartFailedBecause(String app, String reason) {
    return '没能打开 $app：$reason';
  }

  @override
  String get sessionAssistNotAllowed => '对方未授权';

  @override
  String get sessionAssistActionFailed => '操作没有成功，请重试。';

  @override
  String get sessionAssistDenied => '对方没有允许这个操作。';

  @override
  String get sessionAssistUnsupported => '对方电脑不支持这个功能。';

  @override
  String get sessionAssistAudio => '远程声音';

  @override
  String get sessionAssistAudioSwitch => '远程声音';

  @override
  String get sessionAssistAudioHint => '在本机播放对方电脑的声音。语音通话是另一个独立的开关。';

  @override
  String get sessionAssistVolume => '音量';

  @override
  String get sessionAssistPrivacy => '隐私模式';

  @override
  String get sessionAssistPrivacyHint => '对方电脑的屏幕会变黑，你仍然可以正常查看和操作。';

  @override
  String get sessionAssistPrivacyBlockInput => '同时锁定对方电脑的键盘和鼠标';

  @override
  String get sessionAssistPrivacyBlockInputHint => '开启期间，对方电脑前的人无法操作。';

  @override
  String get sessionAssistPrivacyBadge => '隐私模式已开启';

  @override
  String get sessionAssistPrivacyBadgeTip => '对方电脑前的人看到的是黑屏。';

  @override
  String get sessionAssistPrivacyUnsupported => '对方电脑不支持隐私模式。';

  @override
  String get sessionAssistRecordTooltip => '录像';

  @override
  String get sessionAssistRecordingBadge => '录像中';

  @override
  String get sessionAssistRecordTitle => '录制本次会话';

  @override
  String get sessionAssistRecordBody => '画面会原样保存在本机，录像文件没有加密。';

  @override
  String get sessionAssistRecordFolder => '保存到文件夹';

  @override
  String get sessionAssistRecordChoose => '选择…';

  @override
  String get sessionAssistRecordStart => '开始录像';

  @override
  String get sessionAssistRecordStop => '停止录像';

  @override
  String get sessionAssistRecordingTo => '正在保存到';

  @override
  String get sessionAssistRecordCopyPath => '复制路径';

  @override
  String get sessionAssistRecordReveal => '打开所在文件夹';

  @override
  String get sessionAssistRecordRevealFailed => '无法打开所在文件夹。';

  @override
  String get sessionAssistRecordRequired => '对方的策略要求录制本次会话，所以无法停止。';

  @override
  String get sessionAssistFolderTitle => '选择文件夹';

  @override
  String get sessionAssistFolderUp => '上一级';

  @override
  String get sessionAssistFolderSelect => '使用此文件夹';

  @override
  String get sessionAssistFolderEmpty => '这里没有子文件夹';

  @override
  String get sessionAssistFolderError => '无法读取这个文件夹。';

  @override
  String get sessionAssistPower => '远程电源';

  @override
  String get sessionAssistPowerLock => '锁定屏幕';

  @override
  String get sessionAssistPowerLogout => '注销';

  @override
  String get sessionAssistPowerRestart => '重启';

  @override
  String get sessionAssistLockTitle => '锁定对方电脑？';

  @override
  String get sessionAssistLockBody => '对方的屏幕会被锁定，需要输入密码才能继续使用。连接不会断开，你会看到锁屏界面。';

  @override
  String get sessionAssistLockConfirm => '锁定';

  @override
  String get sessionAssistLogoutTitle => '注销对方电脑？';

  @override
  String get sessionAssistLogoutBody => '当前登录的用户会被注销，打开的应用里未保存的内容可能丢失，连接也可能随之断开。';

  @override
  String get sessionAssistLogoutConfirm => '注销';

  @override
  String get sessionAssistRestartTitle => '重启对方电脑？';

  @override
  String get sessionAssistRestartBody => '对方电脑会立即重启，打开的应用里未保存的内容可能丢失。';

  @override
  String get sessionAssistRestartReconnect => '重启后自动重连';

  @override
  String get sessionAssistRestartReconnectHint =>
      'KubeDesk 最多等待 5 分钟，对方恢复后自动继续本次会话。需要对方电脑开机时自动启动 KubeDesk。';

  @override
  String get sessionAssistRestartConfirm => '重启';

  @override
  String get sessionAssistRestartWaiting => '等待对方重启…';

  @override
  String get sessionAssistRestartWaitingHint => '对方恢复后会自动继续会话，5 分钟内没有恢复则放弃。';

  @override
  String get sessionAssistRestartCancel => '取消并断开';

  @override
  String get sessionAssistRestartTimedOut => '对方重启后没有重新上线。';

  @override
  String get sessionAssistHostViewOnlyBadge => '对方只允许查看';

  @override
  String sessionAssistPermissionsOff(String list) {
    return '对方已关闭：$list';
  }

  @override
  String sessionAssistPermissionsOn(String list) {
    return '对方已开启：$list';
  }

  @override
  String get sessionAssistListSeparator => '、';

  @override
  String get sessionCodecTitle => '编码';

  @override
  String get sessionCodecAuto => '自动';

  @override
  String get sessionCodecVp9 => 'VP9';

  @override
  String get sessionCodecVp8 => 'VP8';

  @override
  String get sessionCodecAv1 => 'AV1';

  @override
  String get sessionCodecH264 => 'H.264';

  @override
  String get sessionCodecHevc => 'HEVC（H.265）';

  @override
  String get sessionCodecInUse => '使用中';

  @override
  String sessionCodecCurrent(String codec) {
    return '当前 $codec';
  }

  @override
  String sessionCodecSwitching(String chosen, String current) {
    return '已选 $chosen，当前仍是 $current';
  }

  @override
  String sessionCodecNextTime(String chosen) {
    return '已选 $chosen，下次连接时生效';
  }

  @override
  String get sessionCodecSingleNote => '对方只支持这一种编码，没有其他可选。';

  @override
  String get sessionCodecLegacyNote => '对方版本较旧，所选编码下次连接时生效。';

  @override
  String get sessionCodecNextToast => '对方版本较旧，下次连接时生效';

  @override
  String get sessionCodecFailed => '无法切换编码';

  @override
  String get sessionCodecNewSegment => '录制已开始新的分段';

  @override
  String get sessionDisplayOpenWindow => '在新窗口中打开';

  @override
  String get sessionDisplayOpenTab => '在标签页中打开';

  @override
  String get sessionDisplayMore => '此显示器的更多操作';

  @override
  String get sessionDisplayTiled => '全部显示器（平铺）';

  @override
  String get sessionDisplayVirtualTag => '虚拟';

  @override
  String get sessionDisplayMatchTag => '画面匹配';

  @override
  String get sessionDisplayNameMatch => '画面匹配屏';

  @override
  String sessionDisplayNameVirtual(int number) {
    return '虚拟显示器 $number';
  }

  @override
  String sessionDisplayNameUnnamed(int number) {
    return '显示器 $number';
  }

  @override
  String sessionDisplayNumbered(String name, int number) {
    return '$name ($number)';
  }

  @override
  String get sessionDisplayRemoveVirtual => '移除虚拟显示器';

  @override
  String get sessionDisplayAddVirtual => '添加虚拟显示器';

  @override
  String get sessionDisplayAddingVirtual => '正在添加虚拟显示器…';

  @override
  String sessionDisplayVirtualLocal(int width, int height) {
    return '本机分辨率 $width×$height（默认）';
  }

  @override
  String sessionDisplayWindowTitle(String device, String display) {
    return '$device · $display';
  }

  @override
  String get sessionDisplayLimit => '最多同时显示 4 块显示器。请先关闭一个显示器标签页或窗口，或退出平铺视图。';

  @override
  String get sessionDisplayActionFailed => '显示器操作没有成功，请再试一次。';

  @override
  String get sessionDisplayTiledScaleHint => '平铺视图总是适应窗口大小';

  @override
  String get sessionDisplayGone => '对方电脑上已经没有这块显示器了。';

  @override
  String get sessionDisplayGoneClose => '关闭窗口';

  @override
  String get sessionDisplayFailNotFound => '找不到这块显示器';

  @override
  String get sessionDisplayFailCapture => '对方电脑无法采集这块显示器的画面';

  @override
  String get sessionDisplayFailEncode => '对方电脑无法编码这块显示器的画面';

  @override
  String get sessionDisplayFailDecode => '这块显示器的画面无法解码';

  @override
  String get sessionDisplayFailTexture => '这块显示器的画面无法显示';

  @override
  String get sessionDisplayFailUnavailable => '这块显示器暂时不可用';

  @override
  String get sessionVirtualErrDisabled =>
      '被控端没有允许使用虚拟显示器。请在被控端的「设置 › 被控端安全」里，打开「允许控制端使用虚拟显示器（实验性）」。';

  @override
  String get sessionVirtualErrUnsupported => '对方电脑不支持创建虚拟显示器（需要 macOS 14 或更高版本）。';

  @override
  String get sessionVirtualErrPermission => '这个连接没有操控对方电脑的权限，不能添加虚拟显示器。请让对方允许控制。';

  @override
  String get sessionVirtualErrSessionLimit => '这个连接已经有一块虚拟显示器了，请先移除它再添加。';

  @override
  String get sessionVirtualErrHostLimit => '对方电脑上的虚拟显示器已达上限（2 块），请先移除一块。';

  @override
  String get sessionVirtualErrSize => '这个分辨率超出了范围，请选一个小一点的。';

  @override
  String get sessionVirtualErrCreation => '对方电脑创建虚拟显示器失败，请稍后再试。';

  @override
  String get sessionVirtualErrNotFound => '这块虚拟显示器已经不存在，或者不是由当前连接添加的。';

  @override
  String get sessionVirtualErrOther => '虚拟显示器操作没有成功，请再试一次。';

  @override
  String get sessionDisplayAddVirtualFailedTitle => '无法添加虚拟显示器';

  @override
  String get sessionDisplayAddedVirtual => '已添加虚拟显示器，可在显示器菜单里选择它。';

  @override
  String get sessionElevateEntry => '请求管理员权限';

  @override
  String get sessionElevateEntryBusy => '请求正在进行中';

  @override
  String get sessionElevateWaiting => '等待对方同意…';

  @override
  String get sessionElevateRejected => '对方拒绝了请求。';

  @override
  String get sessionElevateWorking => '正在提权。对方需要确认 Windows 弹出的管理员确认框（UAC）。';

  @override
  String get sessionElevateReconnecting => '正在重新连接…';

  @override
  String get sessionElevateOn => '已是管理员模式';

  @override
  String get sessionElevateFailedConsent => '对方没有及时回应，请求已取消。';

  @override
  String get sessionElevateFailedUacCancelled => '对方取消了 Windows 的管理员确认（UAC）。';

  @override
  String get sessionElevateFailedUacTimeout => '对方没有及时完成 Windows 的管理员确认（UAC）。';

  @override
  String get sessionElevateFailedLauncher => '对方的程序文件发生了变化，无法提权。请让对方重新打开程序后再试。';

  @override
  String get sessionElevateFailedService => '管理员模式没有启动成功。请稍后再试，或让对方重新打开程序。';

  @override
  String get sessionElevateFailedHostState => '对方电脑的状态发生了变化，请求已取消。请稍后再试。';

  @override
  String get sessionElevateFailed => '没能开启管理员模式，请稍后再试。';

  @override
  String get sessionElevateBadge => '管理员模式';

  @override
  String get sessionElevateBadgeTip => '管理员模式：可以操作管理员窗口、UAC 弹窗和锁屏。';

  @override
  String get sessionInputHintViewOnlyTitle => '当前是仅查看模式';

  @override
  String get sessionInputHintViewOnlyBody => '点击和按键不会发送到对方电脑。';

  @override
  String get sessionInputHintTurnOff => '关闭仅查看';

  @override
  String get sessionInputHintDeniedTitle => '对方没有授予键盘和鼠标权限';

  @override
  String get sessionInputHintDeniedBody => '目前只能查看画面。请对方在被控端的控制窗口里打开“键盘和鼠标”。';

  @override
  String get sessionHostViewOnlyBadgeTip => '你只能看，不能操作。需要对方在被控端调整。';

  @override
  String get sessionReconnect => '重新连接';

  @override
  String get sessionEndedPermissionDenied => '对方收回了你的访问权限。';

  @override
  String get sessionEndedPermissionDeniedHint => '请对方重新允许后再连接。';

  @override
  String get sessionEndedRemoteHint => '对方可能主动断开了，或关闭了应用。';

  @override
  String get sessionEndedOfflineHint => '请确认对方电脑已开机并联网，再重新连接。';

  @override
  String get sessionEndedTimeoutHint => '请确认对方有人在场允许连接，或已设置无人值守访问。';

  @override
  String get sessionEndedNetworkHint => '请检查网络后重新连接。';

  @override
  String get sessionEndedUnknownHint => '可以重新连接；如果反复出现，请检查网络和对方电脑。';

  @override
  String get sessionLinkStalled => '网络不稳定，正在等待对方的响应…';

  @override
  String get sessionLinkReconnecting => '网络不稳定，正在重连…';

  @override
  String sessionLinkReconnectingAttempt(int attempt) {
    return '网络不稳定，正在重连…（第 $attempt 次）';
  }

  @override
  String sessionLinkSilentFor(int seconds) {
    return '已有 $seconds 秒没有收到对方的数据。恢复后画面会自动继续。';
  }

  @override
  String get sessionLinkWillResume => '连接恢复后画面会自动继续。';

  @override
  String get sessionHostInputBadge => '对方可能收不到你的操作';

  @override
  String get sessionHostInputSecureTitle => '对方正在登录界面或管理员确认窗口';

  @override
  String get sessionHostInputSecureBody =>
      '你的操作仍会发送，但对方可能收不到：这类窗口只有安装了后台服务才能远程操作。请对方安装后台服务，或让对方自己处理这个窗口。';

  @override
  String get sessionHostInputAccessTitle => '对方的 Mac 还没给辅助功能权限';

  @override
  String get sessionHostInputAccessBody => '你的操作仍会发送，但对方可能收不到。请对方在“系统设置 → 隐私与安全性 → 辅助功能”里允许本应用。';

  @override
  String get sessionHostInputElevatedTitle => '对方正在使用管理员权限的窗口';

  @override
  String get sessionHostInputElevatedBody =>
      '你的操作仍会发送，但这个窗口的权限比本应用高，系统可能会拦下。请对方关掉它或安装后台服务，也可以点别的窗口继续操作。';

  @override
  String get sessionHostInputFailedTitle => '对方的电脑可能没有收到你的键盘和鼠标操作';

  @override
  String get sessionHostInputFailedBody =>
      '你的操作仍会发送，但对方那边一直没能应用输入。请对方检查系统权限并重启本应用；仍然不行的话，需要对方那边排查。';

  @override
  String get sessionEndedDisconnectedByHost => '对方断开了你的连接。';

  @override
  String get sessionEndedDisconnectedByHostHint => '这是对方主动断开的。如果还需要访问，请先和对方沟通。';

  @override
  String get sessionEndedHostShutdown => '对方的应用或服务退出了，或者电脑正在关机。';

  @override
  String get sessionEndedHostShutdownHint => '等对方重新开机、应用重新运行后，可以再连接。';

  @override
  String get sessionEndedConnectionLost => '断开太久，对方已经结束了这次连接。';

  @override
  String get sessionEndedPeerSessionLost => '原来的会话已经失效，没能自动恢复。请重新连接。';

  @override
  String get sessionEndedByPolicy => '服务器或管理员的规则结束了这次会话。';

  @override
  String get sessionEndedByPolicyHint => '这是规则限制，不是网络故障。需要继续的话请联系管理员。';

  @override
  String sessionDisplaySwitched(int number, int width, int height) {
    return '当前：显示器 $number（$width × $height）';
  }

  @override
  String sessionDisplaySwitchedPlain(int number) {
    return '当前：显示器 $number';
  }

  @override
  String get sessionToolbarMore => '更多';

  @override
  String get gameModeTitle => '游戏模式';

  @override
  String get gameModeHint => '更高帧率、更低延迟，适合玩游戏。';

  @override
  String gameModeTarget(int fps, String mbps) {
    return '最高 $fps 帧 · $mbps Mbps';
  }

  @override
  String get gameModeUnsupported => '对方暂不支持游戏模式，通常是版本较旧，更新后即可使用。';

  @override
  String get gameModeErrorUnsupported => '对方不支持游戏模式，无法开启。';

  @override
  String get gameModeEnableFailed => '无法开启游戏模式，请稍后再试。';

  @override
  String get gameModeDisableFailed => '无法关闭游戏模式，请稍后再试。';

  @override
  String get gameModeQualityNote => '游戏模式开启中，画质由游戏模式决定。';

  @override
  String get gameModeHudTitle => '性能小窗';

  @override
  String get gameModeHudHint => '在画面左上角显示帧率、延迟和码率。';

  @override
  String gameModeHudFps(int value) {
    return '$value FPS';
  }

  @override
  String gameModeHudMs(int value) {
    return '$value ms';
  }

  @override
  String gameModeHudMbps(String value) {
    return '$value Mbps';
  }

  @override
  String gameModeHudSpoken(int fps, int rtt, String mbps) {
    return '帧率 $fps，延迟 $rtt 毫秒，码率 $mbps Mbps';
  }

  @override
  String get gameModeSuggestBody => '当前是局域网直连，可以开启游戏模式：更高帧率、更低延迟。';

  @override
  String get gameModeSuggestTurnOn => '开启';

  @override
  String get gameModeSuggestDismiss => '不用了';

  @override
  String get gameModeLockMouse => '锁定鼠标';

  @override
  String gameModeLockMouseHint(String shortcut) {
    return '快捷键：$shortcut，再按一次解除。';
  }

  @override
  String get gameModeLockMouseViewOnly => '关闭“仅查看”后才能锁定鼠标。';

  @override
  String get gameModeLockMouseFailed => '无法锁定鼠标。请确认画面可以操作，并且这个窗口在最前面。';

  @override
  String gameModeLockTip(String shortcut) {
    return '按 $shortcut 锁定鼠标（适合第一人称游戏）';
  }

  @override
  String gameModeLocked(String shortcut) {
    return '鼠标已锁定 · 按 $shortcut 解除';
  }

  @override
  String get gameModeLockedPlain => '鼠标已锁定';

  @override
  String get gameModeUnlocked => '鼠标已解除锁定';

  @override
  String get sessionInputMethod => '输入法';

  @override
  String get sessionInputMethodLocal => '用本机输入法';

  @override
  String get sessionInputMethodLocalHint => '在本机输入，上屏的文字发给对方。';

  @override
  String get sessionInputMethodRemote => '用远端输入法';

  @override
  String get sessionInputMethodRemoteHint => '按键原样发给对方，由对方的输入法组字。';

  @override
  String get sessionInputMethodFailed => '无法切换输入法';

  @override
  String sessionInputSourceTip(String name) {
    return '对方当前输入源：$name';
  }

  @override
  String get sessionInputSourceSwitchHint => '点击切换到下一个';

  @override
  String get sessionInputSourceSwitchFailed => '无法切换对方的输入源';

  @override
  String get sessionMacShortcuts => 'Mac 风格快捷键';

  @override
  String get sessionMacShortcutsHint => 'Ctrl 当作 Command，Win 键当作 Control';

  @override
  String get sessionMacShortcutsFailed => '无法更改快捷键映射';

  @override
  String get sessionClipboardCopiedHere => '已复制到本机';

  @override
  String get sessionClipboardKindText => '文本';

  @override
  String get sessionClipboardKindImage => '图片';

  @override
  String get sessionClipboardKindFiles => '文件';

  @override
  String get sessionClipboardFailed => '无法更改剪贴板同步';

  @override
  String sessionLoadTitle(String peer) {
    return '正在连接 $peer';
  }

  @override
  String sessionLoadTitleAgain(String peer) {
    return '正在重新连接 $peer';
  }

  @override
  String get sessionLoadStepServer => '联系设备';

  @override
  String get sessionLoadStepSecure => '加密连接';

  @override
  String get sessionLoadStepApproval => '对方确认';

  @override
  String get sessionLoadStepPicture => '获取画面';

  @override
  String sessionLoadServer(String peer) {
    return '正在找到 $peer，并建立连接通路…';
  }

  @override
  String sessionLoadSecure(String peer) {
    return '正在建立加密连接，传输的内容只有你和 $peer 能看到。';
  }

  @override
  String sessionLoadApproval(String peer) {
    return '正在等待 $peer 确认，请让对方点击「允许」。';
  }

  @override
  String get sessionLoadPicture => '连接已建立并已加密，正在调取对方的屏幕…';

  @override
  String sessionLoadServerAgain(String peer) {
    return '连接中断了，正在重新联系 $peer…';
  }

  @override
  String sessionLoadSecureAgain(String peer) {
    return '$peer 已回应，正在重新验证身份…';
  }

  @override
  String sessionLoadApprovalAgain(String peer) {
    return '正在等待 $peer 确认重新连接…';
  }

  @override
  String get sessionLoadPictureAgain => '已重新连上，正在等待画面恢复…';

  @override
  String sessionLoadSlowServer(String peer) {
    return '比平时慢一些。可能是网络较慢，或连接正在改走中继线路，再等几秒是正常的。如果一直这样，请确认 $peer 已开机并联网。';
  }

  @override
  String get sessionLoadSlowSecure => '身份验证有点慢，通常是网络信号不佳，会自动继续。';

  @override
  String sessionLoadSlowApproval(String peer) {
    return '对方还没有回应。$peer 可能不在电脑前，或「允许」提示被其他窗口挡住了，可以联系对方看一眼。';
  }

  @override
  String get sessionLoadSlowPicture => '画面启动得比较慢。对方电脑可能已锁屏、休眠或正忙着准备屏幕，也可能是网络较慢。画面一到就会显示。';

  @override
  String sessionLoadSlowAgain(String peer) {
    return '仍在尝试联系 $peer。对方可能断网或进入了休眠，可以继续等待，或取消连接。';
  }

  @override
  String sessionLoadElapsed(int seconds) {
    return '已等待 $seconds 秒';
  }

  @override
  String get sessionLoadCancel => '取消连接';

  @override
  String get sessionMatchTitle => '画面匹配窗口';

  @override
  String get sessionMatchHint => '对方的屏幕跟随这个窗口的大小，没有黑边';

  @override
  String get sessionMatchStartingCancel => '正在开启…（再点一次取消）';

  @override
  String get sessionMatchTakingOverCancel => '正在接管…（再点一次取消）';

  @override
  String sessionMatchOpeningTo(int width, int height) {
    return '正在匹配窗口 $width×$height…';
  }

  @override
  String get sessionMatchOpeningDetail => '对方电脑正在准备一块和窗口一样大的屏幕。\n这期间的点击和按键不会发过去。';

  @override
  String sessionMatchAdjustingTo(int width, int height) {
    return '正在调整到 $width×$height…';
  }

  @override
  String get sessionMatchAdjustingDetail => '对方电脑正在改变屏幕的大小。\n这期间的点击和按键不会发过去。';

  @override
  String get sessionMatchCanceling => '正在取消…';

  @override
  String get sessionMatchCancelingDetail => '对方电脑正在中止，并把窗口放回原处。';

  @override
  String get sessionMatchClosing => '正在还原…';

  @override
  String get sessionMatchClosingDetail => '对方电脑正在把窗口和屏幕还原成原样。';

  @override
  String get sessionMatchSlowWait => '比平时慢，可能是网络不太好，仍在等对方电脑响应…';

  @override
  String get sessionMatchStuckWait => '还是没有结果？可以点工具栏最右边的按钮断开连接，对方电脑会自行还原。';

  @override
  String get sessionMatchBusyWhy => '画面匹配窗口正在切换，等它完成后再操作。';

  @override
  String get sessionMatchHiDpiLater => '新尺寸的画面到达后生效';

  @override
  String sessionMatchSize(int width, int height) {
    return '$width×$height';
  }

  @override
  String sessionMatchSizeHiDpi(int width, int height) {
    return '$width×$height · HiDPI';
  }

  @override
  String sessionMatchPausedTiled(int width, int height) {
    return '平铺时已暂停跟随（$width×$height）';
  }

  @override
  String sessionMatchPausedOther(int width, int height) {
    return '显示其他显示器时已暂停跟随（$width×$height）';
  }

  @override
  String sessionMatchUnavailable(String reason) {
    return '不可用：$reason';
  }

  @override
  String sessionMatchHiDpiMenu(String value) {
    return 'HiDPI：$value';
  }

  @override
  String get sessionMatchHiDpiAuto => '自动（缩放 175% 及以上时开启）';

  @override
  String get sessionMatchHiDpiAutoShort => '自动';

  @override
  String get sessionMatchHiDpiOn => '开';

  @override
  String get sessionMatchHiDpiOff => '关';

  @override
  String get sessionMatchOldHost => '对方的应用版本较旧：要显示其他显示器，请先关闭「画面匹配窗口」';

  @override
  String get sessionMatchScaleHint => '画面匹配窗口开启时，画面始终适应窗口';

  @override
  String sessionMatchFailedStart(String reason) {
    return '画面匹配窗口没能开启：$reason。已显示普通画面。';
  }

  @override
  String sessionMatchFailedResize(String reason) {
    return '画面匹配窗口没能跟上窗口大小：$reason。画面保持原来的大小，窗口再变化时会重试。';
  }

  @override
  String get sessionMatchEndedByHost => '对方电脑结束了画面匹配窗口，已显示普通画面。需要时可以在显示器菜单里重新开启。';

  @override
  String get sessionMatchRestoredByHost => '对方电脑用本地的恢复控件结束了画面匹配窗口，桌面已恢复。已显示普通画面，需要时可以在显示器菜单里重新开启。';

  @override
  String sessionMatchEndedBecause(String reason) {
    return '画面匹配窗口已结束：$reason。已显示普通画面。';
  }

  @override
  String sessionMatchOccupiedBy(String name) {
    return '$name 正在使用';
  }

  @override
  String get sessionMatchTakeOver => '接管';

  @override
  String sessionMatchTakeOverHint(String name) {
    return '$name 会退回普通画面，改用本窗口的大小';
  }

  @override
  String get sessionMatchTakeOverHintUnknown => '另一个连接会退回普通画面，改用本窗口的大小';

  @override
  String get sessionMatchTakeOverNeedControl => '请先接手控制，才能接管';

  @override
  String get sessionMatchTakingOver => '正在接管…';

  @override
  String get sessionMatchTakingOverHint => '正在还原原来的画面匹配并重新开启，可能要几秒';

  @override
  String get sessionMatchTakingOverDetail => '对方电脑先还原原来的画面匹配，\n再按这个窗口重新开启，需要几秒。';

  @override
  String sessionMatchFailedStartNeedControl(String reason) {
    return '画面匹配窗口没能开启：$reason。已显示普通画面。先接手控制，才能接管。';
  }

  @override
  String sessionMatchTakenOver(String name) {
    return '画面匹配窗口已被 $name 接管，已显示普通画面。想拿回来，可以在显示器菜单里接管。';
  }

  @override
  String get sessionMatchTakenOverUnknown => '画面匹配窗口已被另一个连接接管，已显示普通画面。想拿回来，可以在显示器菜单里接管。';

  @override
  String sessionMatchTakeOverFailed(String reason) {
    return '没能接管画面匹配窗口：$reason';
  }

  @override
  String get sessionMatchTakeOverWhyControl => '你没有控制权，请先接手控制';

  @override
  String get sessionMatchTakeOverWhyUnsupported => '对方电脑的版本不支持接管，请更新后再试';

  @override
  String get sessionMatchTakeOverWhyMove => '原来的连接没能及时让出，请稍后再试';

  @override
  String get sessionMatchWhyDisabled => '对方没有允许使用虚拟显示器（请在对方的「设置 › 被控端安全」里开启）';

  @override
  String get sessionMatchWhyUnsupported => '对方电脑不支持（需要 macOS 14 或更高版本）';

  @override
  String get sessionMatchWhyPermission => '这个连接没有操控对方电脑的权限';

  @override
  String get sessionMatchWhySessionLimit => '这个连接已经有一个虚拟显示器或工作区窗口，两者不能同时用，请先关掉它再试';

  @override
  String get sessionMatchWhyHostLimit => '对方电脑上的虚拟显示器已达上限，等其他连接释放后再试';

  @override
  String get sessionMatchWhySize => '窗口大小超出了对方电脑能创建的范围，调整窗口大小后再试';

  @override
  String get sessionMatchWhyCreation => '对方电脑没能创建出虚拟屏，请稍后再试';

  @override
  String get sessionMatchWhyNotFound => '匹配的显示器已经不在了';

  @override
  String get sessionMatchWhyOccupied => '另一个连接正在使用这个功能';

  @override
  String get sessionMatchWhyAccessibility => '对方电脑没有给应用辅助功能权限，没法移动窗口，请在对方的系统设置里允许';

  @override
  String get sessionMatchWhyMove => '对方电脑没能移动窗口';

  @override
  String get sessionMatchWhyTimeout => '对方电脑一直没有响应，可能是网络太慢';

  @override
  String get sessionMatchWhyRateLimited => '请求太频繁，请稍等片刻再试';

  @override
  String sessionMatchWhyUnknown(String code) {
    return '对方电脑返回了这个版本不认识的错误（$code）';
  }

  @override
  String get sessionMatchWhyNone => '对方电脑没有说明原因';

  @override
  String get sessionMatchWhyOther => '出了点问题';

  @override
  String get sessionPrefShowCursor => '显示远端光标';

  @override
  String get sessionPrefSwapButtons => '交换鼠标左右键';

  @override
  String get sessionPrefThisSessionOnly => '只对本次会话生效，默认值在设置里修改。';

  @override
  String get sessionVirtualGroupCommon => '常用尺寸';

  @override
  String get sessionVirtualGroupMore => '更多尺寸';

  @override
  String get sessionVirtualGroupLaptop => '笔记本';

  @override
  String get sessionVirtualGroupSmall => '小屏';

  @override
  String get sessionVirtualGroupPortrait => '竖屏';

  @override
  String get sessionVirtualGroupTablet => '平板';

  @override
  String get sessionVirtualTagFullHd => '全高清';

  @override
  String get sessionVirtualTagQhd => '2K';

  @override
  String get sessionVirtualTagUhd => '4K';

  @override
  String get sessionVirtualTagLaptopCompact => '小尺寸笔记本';

  @override
  String get sessionVirtualTagLaptop => '笔记本';

  @override
  String get sessionVirtualTagLaptopSharp => '笔记本（高清）';

  @override
  String get sessionVirtualTagLaptopLarge => '大屏笔记本（高清）';

  @override
  String get sessionVirtualTagHd => '高清';

  @override
  String get sessionVirtualTagHdPlus => 'HD+';

  @override
  String get sessionVirtualTagLaptopOld => '旧款笔记本';

  @override
  String get sessionVirtualTagPortrait => '竖屏';

  @override
  String get sessionVirtualTagPortraitQhd => '竖屏 2K';

  @override
  String get sessionVirtualTagTablet => '平板';

  @override
  String get sessionVirtualTagTabletLarge => '大平板';

  @override
  String get sessionVirtualCustomEntry => '自定义尺寸…';

  @override
  String get sessionVirtualCustomTitle => '自定义虚拟显示器尺寸';

  @override
  String get sessionVirtualCustomIntro => '设置新屏幕的大小，单位是像素。';

  @override
  String get sessionVirtualCustomWidth => '宽';

  @override
  String get sessionVirtualCustomHeight => '高';

  @override
  String get sessionVirtualCustomSwap => '交换宽和高';

  @override
  String sessionVirtualCustomHelp(int min, int max) {
    return '宽和高都填偶数，范围 $min 到 $max 像素。';
  }

  @override
  String sessionVirtualCustomRatio(String ratio) {
    return '比例 $ratio';
  }

  @override
  String sessionVirtualCustomErrMin(int min) {
    return '至少 $min';
  }

  @override
  String sessionVirtualCustomErrMax(int max) {
    return '至多 $max';
  }

  @override
  String get sessionVirtualCustomErrEven => '请填偶数';

  @override
  String sessionVirtualCustomErrPixels(String limit) {
    return '总像素太多了，宽 × 高请控制在 $limit 百万以内。';
  }

  @override
  String get sessionVirtualCustomAdd => '添加显示器';

  @override
  String get winSessionConsole => '控制台';

  @override
  String get winSessionRdp => '远程桌面';

  @override
  String get winSessionConsoleLogin => '控制台（登录界面）';

  @override
  String winSessionLabel(String kind, String user) {
    return '$kind · $user';
  }

  @override
  String get winSessionBadgeTip => '你正在查看的 Windows 会话。';

  @override
  String get winSessionBadgeTipSwitch => '你正在查看的 Windows 会话。点按可以切换到别的会话。';

  @override
  String get winSessionDisconnectedShort => '已断开';

  @override
  String get winSessionPickerTitle => '选择 Windows 会话';

  @override
  String winSessionPickerIntro(String name) {
    return '$name 上有不止一个 Windows 会话，选择你要查看和控制的那一个。';
  }

  @override
  String get winSessionStatusActive => '活动中';

  @override
  String get winSessionStatusDisconnected => '已断开';

  @override
  String winSessionLoggedOn(String time) {
    return '登录于 $time';
  }

  @override
  String get winSessionNobody => '还没有人登录';

  @override
  String get winSessionDisconnectedWhy => '已断开，没有画面可以显示。对方重新连接后可以再选。';

  @override
  String get winSessionCurrent => '当前';

  @override
  String get winSessionSwitching => '正在切换…';

  @override
  String get winSessionErrDisconnected => '这个会话刚刚断开了。';

  @override
  String get winSessionErrStale => '会话列表刚刚变了，请重新选择。';

  @override
  String get winSessionErrRejected => '对方没有允许切换到这个会话。';

  @override
  String get winSessionErrBusy => '正在切换中，请稍后再试。';

  @override
  String get winSessionErrUnavailable => '暂时无法使用这个会话。';

  @override
  String get winSessionSection => 'Windows 会话';

  @override
  String get sessionDisplaysSection => '显示器';

  @override
  String get sessionToolbarDisplaysAndSessions => '切换显示器或 Windows 会话';

  @override
  String get winSessionSwitchTip => '切换 Windows 会话';

  @override
  String get winSessionMenuWhy => '已断开，对方重新连接后可以再选。';

  @override
  String get winSessionErrOther => '没能切换。';

  @override
  String get winSessionNoticeDisconnected => '对方的远程桌面已断开，画面暂停。';

  @override
  String get winSessionNoticeDisconnectedHint => '对方重新连接后会自动继续。';

  @override
  String get winSessionNoticePreparing => '正在准备这个会话的桌面…';

  @override
  String get sessionEndedWindowsSession => '你选择的 Windows 会话已经结束。';

  @override
  String get sessionEndedWindowsSessionHint => '对方在那个会话里注销了，或者会话被别的登录替换了。重新连接后可以再选一个会话。';

  @override
  String get winSessionWhyVoiceRdp => '远程桌面会话里暂不支持语音通话。切换到控制台会话后可以使用。';

  @override
  String get winSessionWhyVoiceLogin => '控制台停在登录界面，有人登录后才能语音通话。';

  @override
  String get winSessionWhySwap => '远程桌面会话里不能互换控制方向。请先切换到控制台会话。';

  @override
  String get settingsOpenDisplayTabs => '连接时为每块屏幕打开一个标签页';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsSectionServer => '服务器';

  @override
  String get settingsSectionAppearance => '外观';

  @override
  String get settingsSectionConnection => '连接默认值';

  @override
  String get settingsSectionSecurity => '本机安全';

  @override
  String get settingsSectionSystem => '系统';

  @override
  String get settingsSectionAbout => '关于';

  @override
  String get settingsServerAddress => '服务器地址';

  @override
  String get settingsServerNotConfigured => '尚未配置';

  @override
  String get settingsServerChange => '更改服务器…';

  @override
  String get settingsServerSetUp => '设置服务器…';

  @override
  String get settingsServerChangeTitle => '更改服务器';

  @override
  String get settingsServerChanged => '服务器已更新';

  @override
  String get settingsServerNote => '只需填写服务器地址，其余配置会自动获取。';

  @override
  String get settingsServerOnline => '在线';

  @override
  String get settingsServerConnecting => '连接中…';

  @override
  String get settingsServerOffline => '离线';

  @override
  String get settingsServerError => '连接异常';

  @override
  String get settingsTheme => '主题';

  @override
  String get settingsThemeHint => '跟随系统设置，或固定为某一种外观。';

  @override
  String get settingsThemeSystem => '跟随系统';

  @override
  String get settingsThemeLight => '浅色';

  @override
  String get settingsThemeDark => '深色';

  @override
  String get settingsTabBar => '标签栏位置';

  @override
  String get settingsTabBarHint => '窗口里会话标签显示的位置。';

  @override
  String get settingsTabBarTop => '顶部';

  @override
  String get settingsTabBarLeft => '左侧';

  @override
  String get settingsLanguage => '语言';

  @override
  String get settingsLanguageHint => '立即生效。';

  @override
  String get settingsLanguageSystem => '跟随系统';

  @override
  String get settingsLanguageZh => '中文';

  @override
  String get settingsLanguageEn => 'English';

  @override
  String get settingsQuality => '默认画质';

  @override
  String get settingsQualityHint => '新会话使用此画质，会话中可以随时调整。';

  @override
  String get settingsQualityAuto => '自动';

  @override
  String get settingsQualitySpeed => '流畅优先';

  @override
  String get settingsQualityBalanced => '均衡';

  @override
  String get settingsQualityQuality => '画质优先';

  @override
  String get settingsKeyboard => '键盘模式';

  @override
  String get settingsKeyboardHint => '映射模式发送物理按键；翻译模式发送你输入的字符。';

  @override
  String get settingsKeyboardMapped => '映射';

  @override
  String get settingsKeyboardTranslate => '翻译';

  @override
  String get settingsMacShortcuts => 'Mac 风格快捷键';

  @override
  String get settingsMacShortcutsHint =>
      'Windows 或 Linux 控制 Mac 时，Ctrl 当作 Command，Win 键当作 Control。每个会话里也可以单独关掉。';

  @override
  String get settingsDefaultPermissions => '默认权限';

  @override
  String get settingsDefaultPermissionsHint => '确认窗口里默认勾选的权限。查看屏幕始终开启。';

  @override
  String get settingsPermissionLocked => '始终开启';

  @override
  String get settingsOtpLength => '一次性密码长度';

  @override
  String get settingsOtpLengthHint => '对新生成的密码生效。';

  @override
  String get settingsFixedPassword => '固定密码';

  @override
  String get settingsFixedPasswordHint => '长期有效，直到你修改或清除。';

  @override
  String get settingsFixedPasswordIsSet => '已设置';

  @override
  String get settingsFixedPasswordNotSet => '未设置';

  @override
  String get settingsFixedPasswordSetAction => '设置密码…';

  @override
  String get settingsFixedPasswordChangeAction => '修改密码…';

  @override
  String get settingsFixedPasswordClearAction => '清除';

  @override
  String get settingsFixedPasswordClearTitle => '清除固定密码？';

  @override
  String get settingsFixedPasswordClearBody => '旧密码将不能再使用，已建立的连接不受影响。';

  @override
  String get settingsFixedPasswordCleared => '固定密码已清除';

  @override
  String get settingsFixedPasswordSaved => '固定密码已保存';

  @override
  String get settingsFixedPasswordDialogTitle => '固定密码';

  @override
  String get settingsFixedPasswordNew => '新密码';

  @override
  String get settingsFixedPasswordConfirm => '确认密码';

  @override
  String settingsFixedPasswordTooShort(int min) {
    return '至少需要 $min 个字符';
  }

  @override
  String settingsFixedPasswordServiceLength(int min, int max) {
    return '后台接入密码须为 $min 至 $max 个 UTF-8 字节';
  }

  @override
  String get settingsFixedPasswordMismatch => '两次输入的密码不一致';

  @override
  String settingsFixedPasswordRequirement(int min) {
    return '至少 $min 个字符。出于安全考虑不会显示当前的密码。';
  }

  @override
  String get settingsFixedPasswordRemove => '移除固定密码';

  @override
  String get settingsFixedPasswordKeep => '保留';

  @override
  String get settingsAboutProduct => '产品';

  @override
  String get settingsAboutVersion => '版本';

  @override
  String get settingsAboutDeviceName => '设备名称';

  @override
  String get settingsAboutDeviceId => '设备 ID';

  @override
  String get settingsAboutNotRegistered => '未注册';

  @override
  String get settingsAboutPlatform => '系统';

  @override
  String get settingsAboutFingerprint => '设备指纹';

  @override
  String get settingsAboutFingerprintHint => '对方可以据此确认连接到的是这台设备。';

  @override
  String get settingsAboutDescription => '面向个人设备和团队的远程桌面。';

  @override
  String get settingsDiagTitle => '诊断：App 自身身份';

  @override
  String get settingsDiagHint => '这台电脑由后台服务托管，别人连接请用上面的 ID。App 自己的身份只在这里显示，供排查问题，不用于连接。';

  @override
  String get settingsBackgroundLinuxHint =>
      '后台服务由 systemd 运行，随系统启动，关闭本窗口后仍能被连接。要停止或卸载，请用 systemd 或软件包管理器。';

  @override
  String get settingsBackgroundLinuxStoppedHint => '后台服务已安装，但没有运行。请用 systemd 启动它；要卸载，请用软件包管理器。';

  @override
  String get settingsUnattendedBackgroundStoppedLinux =>
      '服务已安装，但没有运行。请用 systemd 启动：sudo systemctl start kubedesk-agent。';

  @override
  String get settingsUnattendedSleepBodyLinux =>
      '有人连接期间，KubeDesk 会自动阻止电脑休眠，连接全部断开后恢复。没有人连接时，电脑一旦睡着就连不上，请在系统设置里把自动睡眠调长或关闭。';

  @override
  String get settingsUnattendedFixedAdminOnly => '还没有设置。只有这台电脑的管理员可以设置。';

  @override
  String get settingsUnattendedApprovalAdminOnly => '现在是「每次都需要我确认」。只有这台电脑的管理员可以修改。';

  @override
  String get settingsServiceReadOnlyNote => '你不是这台电脑的管理员，这些设置只能查看。sudo、admin 或 wheel 组的成员可以修改。';

  @override
  String get settingsErrAdminOnly => '这个账号不能修改这一项，请联系这台电脑的管理员。';

  @override
  String get homeAdminOnly => '只有管理员可以修改。';

  @override
  String get settingsDrmTitle => '登录界面和锁屏的屏幕采集（DRM）';

  @override
  String get settingsDrmHint =>
      '开启后，Wayland 的登录界面、锁屏，以及没有桌面门户授权时，服务会直接从显卡读取画面，并用虚拟键盘鼠标输入，这样就能远程登录和解锁。';

  @override
  String get settingsProxyTitle => '网络代理';

  @override
  String get settingsProxyHint => '通过 SOCKS5 或 HTTP 代理上网。';

  @override
  String get settingsProxyOnHint => '已启用：只经服务器中继，不直连。';

  @override
  String get settingsProxyOff => '未启用';

  @override
  String get settingsProxyEdit => '设置…';

  @override
  String get settingsProxySaved => '代理已保存';

  @override
  String get settingsProxySavedOff => '代理已关闭';

  @override
  String get settingsProxyKindNone => '不使用';

  @override
  String get settingsProxyRelayNote => '开启后只经服务器中继，不直连：延迟和带宽取决于服务器，局域网直连和打洞都不再使用。';

  @override
  String get settingsProxyHost => '主机';

  @override
  String get settingsProxyPort => '端口';

  @override
  String get settingsProxyUser => '用户名';

  @override
  String get settingsProxyPassword => '密码';

  @override
  String get settingsProxyOptional => '可选';

  @override
  String get settingsProxyErrHost => '请填写有效的代理主机，例如 proxy.example.com';

  @override
  String get settingsProxyErrPort => '端口需要在 1 到 65535 之间';

  @override
  String get settingsProxySavedUnreachableTitle => '代理已保存，但暂时连不上服务器';

  @override
  String get settingsProxySavedUnreachableBody => '请检查代理地址、端口和账号，改好后可以再点保存。';

  @override
  String get settingsDisplayScale => '默认缩放方式';

  @override
  String get settingsDisplayScaleHint => '新开的会话先用这个方式显示，会话里仍可临时调整，不会改动这里。';

  @override
  String get settingsDisplayScaleFit => '适应窗口';

  @override
  String get settingsDisplayScaleOriginal => '原始大小';

  @override
  String get settingsDisplayScaleStretch => '拉伸填满';

  @override
  String get settingsDisplayCursor => '显示对方的鼠标指针';

  @override
  String get settingsDisplayCursorHint => '关闭后只看到自己的指针。只对之后新开的会话生效。';

  @override
  String get settingsDisplaySwapButtons => '交换鼠标左右键';

  @override
  String get settingsDisplaySwapButtonsHint => '左键当右键用，右键当左键用。只对之后新开的会话生效。';

  @override
  String get settingsDeviceNameTitle => '设备名称';

  @override
  String get settingsDeviceNameRowHint => '别人在连接列表里看到的就是这个名字。';

  @override
  String get settingsDeviceNameEdit => '修改…';

  @override
  String get settingsDeviceNameHint => '名字会同步到服务器，别人看到的名称也会随之改变。设备 ID 不会变。';

  @override
  String get settingsDeviceNameLabel => '设备名称';

  @override
  String get settingsDeviceNameInvalid => '名称不能为空，也不能超过 128 个字节（一个汉字约 3 个字节）';

  @override
  String get settingsDeviceNameSaved => '设备名称已更新';

  @override
  String get settingsBackgroundTitle => '后台运行（无人值守）';

  @override
  String get settingsBackgroundMacHint => '开启后，登录电脑就会在后台运行，关闭本窗口后仍能被连接。对外仍是同一个设备 ID。';

  @override
  String get settingsBackgroundWindowsHint => '安装版以系统服务运行，锁屏和登录界面也能被控制。';

  @override
  String get settingsBackgroundAfterInstall => '安装后可用';

  @override
  String get settingsBackgroundAfterInstallHint => '免安装版只在 App 开着、你已登录时能被控制。安装后才能在后台运行。';

  @override
  String get settingsBackgroundRunning => '运行中';

  @override
  String get settingsBackgroundStopped => '未运行';

  @override
  String get settingsDeviceNameEditTip => '修改设备名称';

  @override
  String get settingsProxyErrLogin => '账号不被接受：有密码就要有用户名；HTTP 的用户名不能含冒号；SOCKS5 的用户名和密码都要填写。';

  @override
  String get settingsErrLocked => '设置已锁定，请先输入 PIN';

  @override
  String get settingsErrWrongPin => 'PIN 不正确';

  @override
  String get settingsErrRateLimited => '输错次数太多，已暂时锁定，请约 1 分钟后再试';

  @override
  String get settingsErrManaged => '这一项由管理员设置，不能在这里修改';

  @override
  String get settingsErrInvalid => '输入的内容不符合要求，请检查后重试';

  @override
  String get settingsErrNetwork => '连不上服务器，请检查网络后重试';

  @override
  String get settingsErrGeneric => '没能完成，请稍后重试';

  @override
  String get settingsSavedUnreachable => '设置已保存，但暂时连不上服务器';

  @override
  String get settingsAcceptTitle => '接受连接的方式';

  @override
  String get settingsAcceptHint => '有人连接这台电脑时，是直接放行，还是等你在本机点确认。';

  @override
  String get settingsAcceptRecommended => '推荐';

  @override
  String get settingsAcceptManaged => '由管理员要求';

  @override
  String get settingsAcceptFixedTitle => '固定密码直接连接，一次性密码需要确认';

  @override
  String get settingsAcceptFixedHint => '用固定密码连接的人直接进入，适合你不在电脑旁的无人值守。用一次性密码或没输密码的，要你在本机点确认。';

  @override
  String get settingsAcceptPasswordTitle => '密码正确就直接连接';

  @override
  String get settingsAcceptPasswordHint => '固定密码和一次性密码都不需要确认，密码对了就进。只在你确定一次性密码不会外泄时选它。';

  @override
  String get settingsAcceptAlwaysTitle => '每次都需要我确认';

  @override
  String get settingsAcceptAlwaysHint => '所有连接都要你在本机点确认，包括输了正确密码的。你不在电脑旁时没人能连进来。';

  @override
  String get settingsUnlockTitle => '输入 PIN 解锁设置';

  @override
  String get settingsUnlockBody => '这项设置受设置锁保护。解锁后 5 分钟内可以修改。';

  @override
  String get settingsUnlockAction => '解锁';

  @override
  String get settingsLockPinLabel => 'PIN';

  @override
  String get settingsLockedBannerTitle => '设置已锁定';

  @override
  String get settingsLockedBannerBody => '输入 PIN 才能修改服务器、代理和安全相关的设置。';

  @override
  String get settingsLockedMarkTip => '设置已锁定，修改前需要输入 PIN';

  @override
  String get settingsLockSection => '设置锁';

  @override
  String get settingsLockTitle => '用 PIN 保护设置';

  @override
  String get settingsLockHint =>
      '设置 PIN 后，修改服务器、代理、本机安全这些设置前要先输入 PIN。解锁后 5 分钟有效，退出应用即失效。它只防别人随手改动，不是强隔离；需要严格管控请用管理后台策略。';

  @override
  String get settingsLockStatusOff => '未设置 PIN';

  @override
  String get settingsLockStatusLocked => '已锁定';

  @override
  String get settingsLockStatusUnlocked => '已解锁';

  @override
  String settingsLockStatusUnlockedLeft(String time) {
    return '已解锁 · 剩余 $time';
  }

  @override
  String get settingsLockSetAction => '设置 PIN…';

  @override
  String get settingsLockChangeAction => '修改 PIN…';

  @override
  String get settingsLockNowAction => '立即锁定';

  @override
  String get settingsLockClearAction => '清除 PIN';

  @override
  String get settingsLockedToast => '设置已锁定';

  @override
  String get settingsLockPinSaved => 'PIN 已设置，设置现已锁定';

  @override
  String get settingsLockPinCleared => '已清除 PIN';

  @override
  String get settingsLockClearTitle => '清除 PIN？';

  @override
  String get settingsLockClearBody => '清除后，任何能操作这台电脑的人都可以修改这些设置。';

  @override
  String get settingsLockSetTitle => '设置 PIN';

  @override
  String get settingsLockChangeTitle => '修改 PIN';

  @override
  String get settingsLockPinRequirement => 'PIN 由 4 到 12 位数字组成。';

  @override
  String get settingsLockPinNew => '新 PIN';

  @override
  String get settingsLockPinConfirm => '再输一次';

  @override
  String get settingsLockPinInvalid => 'PIN 需要 4 到 12 位数字';

  @override
  String get settingsLockPinMismatch => '两次输入的 PIN 不一致';

  @override
  String get settingsHostSecTitle => '被控端安全';

  @override
  String get settingsFraudTitle => '防诈骗提醒';

  @override
  String get settingsFraudHint =>
      '有从没连过这台电脑的新设备请求连接时，会显示防诈骗提醒，“允许”要等 5 秒才能点。24 小时内新设置或修改的固定密码，遇到新设备时也要你在本机确认。';

  @override
  String get settingsFraudNoteTitle => '防诈骗提醒';

  @override
  String get settingsFraudNoteFixed =>
      '不要把 ID 和这个密码告诉不认识的人。自称客服、警察、银行或平台工作人员，让你设置密码再报给他们的，几乎一定是诈骗。';

  @override
  String get settingsFraudNoteAccept =>
      '选了这一项，别人拿到密码就能直接进来，不再需要你确认。不要把密码报给不认识的人，自称客服、警察或银行要密码的几乎一定是诈骗。';

  @override
  String get settingsHostSecManaged => '由管理员设置';

  @override
  String get settingsHostSecErrIdle => '请输入 0 到 1440 之间的分钟数';

  @override
  String get settingsHostSecErrAllowlist => '名单里有无效的地址，请检查';

  @override
  String get settingsHostSecErrDirectory => '这个文件夹路径无效';

  @override
  String get settingsHostSecMinutes => '分钟';

  @override
  String get settingsHostSecIdleTitle => '空闲自动断开';

  @override
  String get settingsHostSecIdleHint => '对方连续这么久没有任何操作时，自动结束连接。填 0 表示不启用。';

  @override
  String get settingsHostSecIdleNone => '目前没有启用空闲断开。';

  @override
  String settingsHostSecIdleLocalOnly(int minutes) {
    return '生效：本机设置的 $minutes 分钟。';
  }

  @override
  String settingsHostSecIdleServerOnly(int minutes) {
    return '生效：服务器策略规定的 $minutes 分钟（本机没有设置）。';
  }

  @override
  String settingsHostSecIdleBoth(int server, int local, int effective) {
    return '服务器策略 $server 分钟，本机 $local 分钟，生效的是较短的 $effective 分钟。';
  }

  @override
  String get settingsHostSecAllowlistTitle => 'IP 白名单';

  @override
  String get settingsHostSecAllowlistHint => '只接受来源地址在名单内的连接。填 IP 或网段，留空表示不限制。';

  @override
  String get settingsHostSecAllowlistInvalid => '这不是有效的 IP 或网段，例如 192.0.2.10 或 192.0.2.0/24';

  @override
  String get settingsHostSecAllowlistDuplicate => '已经在名单里了';

  @override
  String settingsHostSecAllowlistFull(int max) {
    return '最多 $max 条';
  }

  @override
  String settingsHostSecAllowlistRemove(String entry) {
    return '移除 $entry';
  }

  @override
  String get settingsHostSecAllowlistAdd => '添加';

  @override
  String get settingsHostSecAllowlistProxyWarning => '经反向代理的服务器可能拿不到真实来源地址，开启后连接会被拒绝。';

  @override
  String get settingsHostSecAllowlistOnTitle => '名单已启用：名单外的来源一律拒绝';

  @override
  String get settingsHostSecLockTitle => '会话结束后锁屏';

  @override
  String get settingsHostSecLockHint => '最后一个有操作权限的会话结束时，自动锁定这台电脑的屏幕。';

  @override
  String get settingsHostSecAwakeTitle => '被控期间阻止休眠';

  @override
  String get settingsHostSecAwakeHint => '有人正在控制时，不让电脑睡眠或关闭显示器，会话全部结束后恢复。已经睡着的电脑仍然连不上。';

  @override
  String get settingsHostSecRecordTitle => '自动录制接入的会话';

  @override
  String get settingsHostSecRecordHint => '有人控制这台电脑时，在本机录下这台电脑发出的画面。';

  @override
  String get settingsHostSecDirTitle => '录像保存位置';

  @override
  String get settingsHostSecDirHint => '填写本机上的文件夹路径；留空使用默认位置（数据目录下的 recordings 文件夹）。';

  @override
  String get settingsHostSecDirDefault => '默认位置';

  @override
  String get settingsHostSecDirReset => '恢复默认';

  @override
  String get settingsHostSecVirtualTitle => '实验性：用虚拟屏承载手机工作区';

  @override
  String get settingsHostSecVirtualHint =>
      '开启后，手机工作区的窗口会移到一块虚拟显示器上，真实屏幕上的窗口布局不变。\n这是系统的非公开功能，系统升级后可能失效；失效时会自动退回直接调整窗口大小的方式。对新的连接生效。';

  @override
  String get settingsFraudManaged => '管理员已关闭';

  @override
  String get settingsUnattendedTitle => '无人值守访问';

  @override
  String get settingsUnattendedIntro => '人不在电脑旁，也能连上这台电脑。需要下面几项都满足。';

  @override
  String get settingsUnattendedReady => '已就绪：固定密码可以直接连接，不需要有人在电脑旁。';

  @override
  String settingsUnattendedMissing(int count, String names) {
    return '还差 $count 项：$names';
  }

  @override
  String get settingsUnattendedSeparator => '、';

  @override
  String get settingsUnattendedPillReady => '已就绪';

  @override
  String settingsUnattendedPillMissing(int count) {
    return '还差 $count 项';
  }

  @override
  String get settingsUnattendedOpen => '设置向导…';

  @override
  String get settingsUnattendedCheck => '查看';

  @override
  String get settingsUnattendedSetUp => '设置向导';

  @override
  String get settingsUnattendedKindFixed => '固定密码';

  @override
  String get settingsUnattendedKindBackground => '后台运行';

  @override
  String get settingsUnattendedKindPermissions => '系统权限';

  @override
  String get settingsUnattendedKindApproval => '接受方式';

  @override
  String get settingsUnattendedFixedTitle => '固定密码';

  @override
  String get settingsUnattendedFixedMet => '已设置。';

  @override
  String get settingsUnattendedFixedMissing => '还没有设置。固定密码让你不在电脑旁也能连上来。';

  @override
  String get settingsUnattendedFixedAction => '设置固定密码…';

  @override
  String get settingsUnattendedBackgroundMet => '已在后台运行，关闭本窗口后仍可连接。';

  @override
  String get settingsUnattendedBackgroundMissing => '还没有开启，关闭本窗口后就连不上了。';

  @override
  String settingsUnattendedBackgroundNeedsApproval(String name) {
    return '还差一步：请在「系统设置 › 通用 › 登录项与扩展」里打开「$name」，再回来重新开启后台运行。';
  }

  @override
  String get settingsUnattendedBackgroundNeedsServer => '请先在设置中连接并信任服务器，再开启后台运行。';

  @override
  String settingsUnattendedBackgroundFailed(String detail) {
    return '没能开启后台运行：$detail';
  }

  @override
  String settingsUnattendedBackgroundMacMissing(String product) {
    return '让这台 Mac 在锁屏、或你关掉 $product 窗口后，对方也能连上来；不开的话，这些时候就连不上。';
  }

  @override
  String settingsUnattendedBackgroundMacMet(String product) {
    return '已开启。锁屏或关掉 $product 窗口后，对方仍能连上来。';
  }

  @override
  String get settingsUnattendedBackgroundWorking => '正在开启后台运行…';

  @override
  String get settingsUnattendedBackgroundDoneTitle => '后台运行已开启';

  @override
  String settingsUnattendedBackgroundDoneBody(String product) {
    return '锁屏或关掉 $product 窗口后，对方仍能连上来。';
  }

  @override
  String get settingsUnattendedBackgroundDoneNext => '接下来，请给后台代理开启屏幕录制和辅助功能。';

  @override
  String get settingsUnattendedBackgroundApprovalTitle => '还差一步：请在系统设置里允许';

  @override
  String settingsUnattendedBackgroundApprovalLead(String product) {
    return 'macOS 要你亲自批准，$product 才能在后台运行。';
  }

  @override
  String get settingsUnattendedBackgroundApprovalStep1 => '点下面的「打开登录项设置」。';

  @override
  String settingsUnattendedBackgroundApprovalStep2(String name) {
    return '在「通用 › 登录项与扩展」里，打开「$name」的开关。';
  }

  @override
  String get settingsUnattendedBackgroundApprovalStep3 => '回到这里。会自动重新检查，也可以点「我已允许，重新检查」。';

  @override
  String get settingsUnattendedBackgroundApprovalOpen => '打开登录项设置';

  @override
  String get settingsUnattendedBackgroundApprovalRecheck => '我已允许，重新检查';

  @override
  String settingsUnattendedBackgroundApprovalStillWaiting(String name) {
    return '还没有检测到允许。请确认「$name」的开关已经打开，再检查一次。';
  }

  @override
  String get settingsUnattendedBackgroundServerTitle => '先连接并信任服务器';

  @override
  String get settingsUnattendedBackgroundServerBody => '后台运行要用到你设置的服务器。请先在设置里连接服务器并确认信任它，再回到这里开启。';

  @override
  String get settingsUnattendedBackgroundFailedTitle => '没能开启后台运行';

  @override
  String get settingsUnattendedBackgroundFailedSystem =>
      'macOS 没有接受这次请求，后台运行还没有开。可以先重试；如果一直失败，请展开技术细节，截图发给我们。';

  @override
  String get settingsUnattendedBackgroundFailedOther =>
      '后台代理没有启动起来，后台运行还没有开。可以先重试；如果一直失败，请展开技术细节，截图发给我们。';

  @override
  String get settingsUnattendedDetails => '技术细节';

  @override
  String get settingsUnattendedBackgroundStopped => '服务已安装但没有运行，请在系统的服务管理里启动它。';

  @override
  String get settingsUnattendedBackgroundAction => '开启';

  @override
  String get settingsUnattendedPermissionsTitle => '系统权限';

  @override
  String get settingsUnattendedPermissionsMet => '屏幕录制和辅助功能都已授权。';

  @override
  String get settingsUnattendedPermissionsMissing => '还缺屏幕录制或辅助功能权限，不授权就看不到屏幕或无法操作。';

  @override
  String get settingsUnattendedPermissionsAction => '去授权…';

  @override
  String get settingsUnattendedApprovalTitle => '接受连接的方式';

  @override
  String get settingsUnattendedApprovalMet => '不需要有人在旁边点确认。';

  @override
  String get settingsUnattendedApprovalMissing => '现在是「每次都需要我确认」，没人在旁边就连不上。';

  @override
  String get settingsUnattendedApprovalManaged => '由管理员要求每次确认，无法在这里修改。';

  @override
  String get settingsUnattendedApprovalAction => '改为推荐方式';

  @override
  String get settingsUnattendedSleepTitle => '电脑睡眠后无法连接';

  @override
  String get settingsUnattendedSleepBody => '请在系统设置里把自动睡眠调长或关闭。开启下面的「被控期间阻止休眠」，可以避免连接过程中电脑睡着。';

  @override
  String get vddInstallTitle => '安装虚拟显示驱动';

  @override
  String get vddInstallLead => '这是 KubeDesk 的虚拟显示驱动，让这台电脑可以多出几块屏，给副屏用。';

  @override
  String get vddInstallCertificate => '安装时，这台电脑会生成一张只给这个驱动用的证书，用它给驱动签名。签完马上删掉私钥，所以这张证书没法再签别的东西。';

  @override
  String get vddInstallTrust => '证书的公开部分会放进系统的受信任列表，Windows 才会接受这个驱动。';

  @override
  String get vddInstallRemoval => '在设置里移除驱动，或卸载 KubeDesk 时，驱动和证书会一起删掉。';

  @override
  String get vddAdminNext => '接下来 Windows 会请求管理员权限。';

  @override
  String get vddInstallAction => '安装';

  @override
  String get vddInstalling => '正在安装虚拟显示驱动…';

  @override
  String get vddInstalled => '虚拟显示驱动已安装';

  @override
  String get vddRemoveTitle => '移除虚拟显示驱动？';

  @override
  String get vddRemoveBody => '驱动和为它生成的证书会一起删掉。再次安装之前，副屏和这台电脑上的虚拟显示器都用不了。';

  @override
  String get vddRemoveAction => '移除';

  @override
  String get vddRemoving => '正在移除虚拟显示驱动…';

  @override
  String get vddRemoved => '虚拟显示驱动已移除';

  @override
  String get vddCertificateDeniedTitle => 'Windows 没有接受证书';

  @override
  String get vddCertificateDeniedBody => '公司或组织的策略可能不允许在这台电脑上添加证书。请联系管理员。KubeDesk 的其他功能不受影响。';

  @override
  String get vddInstallFailedTitle => '没能安装驱动';

  @override
  String get vddInstallFailedBody => '安装没有成功。可以再试一次；一直不行的话，日志里记着发生了什么。';

  @override
  String get vddRemoveFailedTitle => '没能移除驱动';

  @override
  String get vddRemoveFailedBody => '移除没有成功。可以再试一次；一直不行的话，日志里记着发生了什么。';

  @override
  String get vddBusyTitle => '已有一项驱动操作在进行';

  @override
  String get vddBusyBody => '等它结束后再试。';

  @override
  String get vddUnavailableTitle => '这份 KubeDesk 不能管理驱动';

  @override
  String get vddUnavailableBody => '请先用安装包安装 KubeDesk。免安装版不带这个驱动。';

  @override
  String get vddUnknownBody => '出了点问题，请重试。';

  @override
  String get vddLogFile => '日志文件';

  @override
  String get vddLogCopy => '复制路径';

  @override
  String get vddLogCopied => '路径已复制';

  @override
  String get secondSupportInstallDriver => '安装驱动';

  @override
  String get secondSupportInstallingDriver => '正在安装…';

  @override
  String get secondSupportNoDriverUnavailableBody =>
      '这份 KubeDesk 里没有可以安装的驱动，可能是免安装版，或者没有装完整。请先用安装包安装 KubeDesk，再回到这里。';

  @override
  String get secondSessionToggleNoDriver => '这台电脑还没有安装虚拟显示驱动。到 附近设备 › 副屏 里安装驱动。';

  @override
  String get settingsVddTitle => '虚拟显示驱动';

  @override
  String get settingsVddHint => '副屏，以及控制端在这台电脑上添加虚拟显示器，都要用到它。';

  @override
  String get settingsVddHintUnavailable => '这份 KubeDesk 里没有可以安装的驱动。请先用安装包安装 KubeDesk。';

  @override
  String get settingsVddInstalled => '已安装';

  @override
  String get settingsVddNotInstalled => '未安装';

  @override
  String get settingsVddUnavailable => '不可用';

  @override
  String get settingsVddBusy => '处理中…';

  @override
  String get voiceTooltip => '语音通话';

  @override
  String get voiceTooltipHint => '用麦克风和对方说话，和「远程声音」是两个独立的开关。';

  @override
  String get voiceStart => '发起语音通话';

  @override
  String voiceCalling(String name) {
    return '正在呼叫 $name…';
  }

  @override
  String get voiceCallingHint => '等待对方接听，期间可以继续操作。';

  @override
  String get voiceConnecting => '正在接通…';

  @override
  String get voiceInCall => '通话中';

  @override
  String voiceInCallWith(String name) {
    return '正在和 $name 通话';
  }

  @override
  String voiceBadge(String time) {
    return '通话中 $time';
  }

  @override
  String get voiceBadgeSeparator => '，';

  @override
  String get voiceBadgeYouMuted => '你已静音';

  @override
  String get voiceBadgePeerMuted => '对方已静音';

  @override
  String get voiceBadgeTip => '正在语音通话。「远程声音」是另一个独立的开关。';

  @override
  String get voiceYouMuted => '你的麦克风已静音，对方听不到你。';

  @override
  String get voicePeerMuted => '对方已静音，听不到声音是正常的。';

  @override
  String get voiceNoteYouMuted => '你已静音';

  @override
  String get voiceNotePeerMuted => '对方已静音';

  @override
  String get voiceMute => '静音';

  @override
  String get voiceUnmute => '取消静音';

  @override
  String get voiceHangUp => '挂断';

  @override
  String get voiceCancelCall => '取消呼叫';

  @override
  String get voiceAnswer => '接听';

  @override
  String get voiceDecline => '拒绝';

  @override
  String voiceIncoming(String name) {
    return '$name 来电';
  }

  @override
  String get voiceIncomingWindowTitle => '语音来电';

  @override
  String get voiceIncomingHint => '接听后，通话期间会使用你的麦克风。通话和「远程声音」互相独立。';

  @override
  String voiceIncomingCountdown(int seconds) {
    return '$seconds 秒后停止响铃';
  }

  @override
  String get voiceEndPeerRejected => '对方拒绝了通话。';

  @override
  String get voiceEndNoAnswer => '对方没有接听。';

  @override
  String get voiceEndMissed => '错过了一次来电。';

  @override
  String get voiceEndPeerHungUp => '对方已挂断。';

  @override
  String get voiceEndBusy => '对方正在通话中，请稍后再试。';

  @override
  String get voiceEndPeerMic => '对方没有允许 KubeDesk 使用麦克风，通话无法接通。请让对方在系统设置里允许后再试。';

  @override
  String get voiceEndRevoked => '语音通话权限已被关闭，通话已结束。';

  @override
  String get voiceEndUnavailable => '对方电脑现在无法通话。';

  @override
  String get voiceEndMedia => '音频设备出现问题，通话已结束。请检查麦克风和扬声器后再试。';

  @override
  String get voiceEndMicDenied => 'KubeDesk 没有麦克风权限，通话无法开始。';

  @override
  String get voiceErrPermission => '这次连接不允许语音通话。';

  @override
  String get voiceErrBusy => '已经有一个通话在进行中。';

  @override
  String get voiceErrUnavailable => '对方电脑现在无法通话。';

  @override
  String get voiceErrGeneric => '通话没有成功，请重试。';

  @override
  String get voiceMicExplainTitle => '语音通话需要使用麦克风';

  @override
  String get voiceMicExplainBody => '语音通话要让对方听到你的声音，所以通话期间 KubeDesk 需要使用麦克风。点「继续」后，系统会请你确认。';

  @override
  String get voiceMicContinue => '继续';

  @override
  String get voiceMicNotNow => '暂不';

  @override
  String get voiceMicDeniedTitle => '麦克风权限没有开启';

  @override
  String get voiceMicDeniedBodyMac =>
      'KubeDesk 没有麦克风权限。请打开「系统设置 > 隐私与安全性 > 麦克风」，打开 KubeDesk 的开关，然后重试。';

  @override
  String get voiceMicDeniedBodyWindows => 'KubeDesk 没有麦克风权限。请打开「设置 > 隐私和安全性 > 麦克风」，允许应用访问麦克风，然后重试。';

  @override
  String get voiceMicDeniedBodyOther => 'KubeDesk 没有麦克风权限。请在系统设置里允许 KubeDesk 使用麦克风，然后重试。';

  @override
  String get voiceMicOpenSettings => '打开系统设置';

  @override
  String get voiceMicSettingsFailed => '没能打开系统设置，请自己打开，并允许 KubeDesk 使用麦克风。';

  @override
  String get voiceGroupInProgress => '语音进行中';

  @override
  String voiceGroupCount(int count) {
    return '$count 人';
  }

  @override
  String voiceGroupJoinTip(int count) {
    return '$count 人在语音中，点一下加入';
  }

  @override
  String get voiceGroupLeave => '退出语音';

  @override
  String get voiceGroupJoin => '加入语音';

  @override
  String voiceGroupPanelActive(int count) {
    return '语音进行中，$count 人';
  }

  @override
  String voiceGroupPanelJoined(int count) {
    return '你在语音中，$count 人';
  }

  @override
  String get voiceGroupTalking => '正在说话';

  @override
  String get voiceGroupInCall => '在语音中';

  @override
  String get voiceGroupMuted => '已静音';

  @override
  String voiceGroupRowLabel(String label, String state) {
    return '$label，$state';
  }

  @override
  String get voiceGroupMutedByLocal => '本机把你的麦克风静音了';

  @override
  String get voiceGroupUnmute => '取消静音';

  @override
  String get voiceGroupLocalOut => '本机未加入语音';

  @override
  String get tabHome => '主页';

  @override
  String get tabCloseOthers => '关闭其他标签';

  @override
  String get tabMoveToNewWindow => '移到新窗口';

  @override
  String get tabCloseRight => '关闭右侧标签页';

  @override
  String get tabOpenAnother => '再开一个连接';

  @override
  String get tabOpenAllDisplays => '打开所有屏幕';

  @override
  String get tabCopyDeviceId => '复制设备 ID';

  @override
  String get tabPin => '固定标签页';

  @override
  String get tabUnpin => '取消固定';

  @override
  String get tabPinned => '已固定';

  @override
  String get tabWhyConnecting => '连接建立后才能用。';

  @override
  String get tabWhyBusy => '正在建立另一个连接，完成后再试。';

  @override
  String get tabWhyEnded => '连接已经结束。';

  @override
  String get tabShowToolbar => '显示工具栏';

  @override
  String get tabRenameHint => '标签名称';

  @override
  String get tabStateConnecting => '连接中';

  @override
  String get tabStateConnected => '已连接';

  @override
  String get tabStateClosed => '已结束';

  @override
  String get dropMoveHere => '移动到此窗口';

  @override
  String get dropNewWindow => '松开以在新窗口中打开';

  @override
  String get windowCloseTitle => '关闭此窗口？';

  @override
  String windowCloseBody(int count) {
    return '此窗口中还有 $count 个会话。关闭窗口会结束这些会话。';
  }

  @override
  String get windowCloseConfirm => '结束会话并关闭';

  @override
  String quitTitle(String product) {
    return '退出 $product？';
  }

  @override
  String quitBody(int count) {
    return '还有 $count 个会话未结束。退出会结束这些会话。';
  }

  @override
  String get quitConfirm => '结束会话并退出';

  @override
  String quitHostedBody(int count) {
    return '有 $count 位用户正在控制这台电脑。退出会断开他们的连接。';
  }

  @override
  String get newWindowUnsupported => '当前系统暂不支持打开更多窗口。';

  @override
  String get windowFullscreenHint => '按两次 Esc 退出全屏';

  @override
  String get windowFullscreenHintToolbar => '按两次 Esc，或点工具栏上的按钮，退出全屏';
}
