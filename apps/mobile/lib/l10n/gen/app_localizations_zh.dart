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
  String get signInNoServerTitle => '还没有设置服务器';

  @override
  String get signInNoServerBody => '请先在设置里设置服务器，再登录。';

  @override
  String get signInHttpNotice => '当前连接未使用 https，仅限局域网或组网内使用。';

  @override
  String get signInUsername => '用户名';

  @override
  String get signInPassword => '密码';

  @override
  String get signInCodeTitle => '两步验证';

  @override
  String signInCodeBody(String username) {
    return '输入验证器应用里的 6 位验证码，完成 $username 的登录。';
  }

  @override
  String get signInCodeLabel => '验证码';

  @override
  String get signInVerify => '验证';

  @override
  String get signInVerifying => '正在验证…';

  @override
  String get signInErrorTitle => '无法登录';

  @override
  String get signInErrorCredentials => '账号或密码错误，请检查后重试。';

  @override
  String get signInErrorCode => '验证码不正确或已过期，请输入当前的验证码。';

  @override
  String get signInErrorNetwork => '无法连接服务器。请检查网络后重试。';

  @override
  String get signInErrorInsecure => '该服务器使用 http 且不在局域网或组网内，已拒绝登录。请在设置里改用 https 地址。';

  @override
  String get signInErrorForbidden => '该账号不允许登录此服务器。';

  @override
  String signInErrorOther(String code) {
    return '登录失败（$code），请重试。';
  }

  @override
  String signInDone(String name) {
    return '已登录为 $name';
  }

  @override
  String get accountSection => '账号';

  @override
  String get accountRestoring => '正在恢复账号…';

  @override
  String get accountNotSignedIn => '未登录';

  @override
  String get accountNotSignedInHint => '账号由服务器管理员创建。登录后可查看你的设备，并创建访客链接。';

  @override
  String get signInNoAccountNote => '没有账号？KubeDesk 服务器不提供自助注册，账号由服务器管理员创建。不登录也能用 ID 和密码连接。';

  @override
  String accountUsername(String username) {
    return '@$username';
  }

  @override
  String get accountAdmin => '管理员';

  @override
  String get accountTwoStep => '两步验证';

  @override
  String get accountSignOut => '退出登录';

  @override
  String get accountSignedOut => '已退出登录';

  @override
  String get accountSignOutFailed => '无法退出登录。请检查网络后重试。';

  @override
  String get accountMenuSettings => '账号设置';

  @override
  String accountHeaderTooltip(String name) {
    return '账号：$name';
  }

  @override
  String get myDevicesTitle => '我的设备';

  @override
  String get myDevicesSignedOutLead => '不登录也能用 ID 连接。';

  @override
  String get myDevicesSignedOutNote => '账号由服务器管理员创建，登录后同步设备列表。';

  @override
  String get myDevicesLoading => '正在加载设备…';

  @override
  String get myDevicesEmptyTitle => '还没有设备';

  @override
  String get myDevicesEmptyBody => '使用此账号的设备会显示在这里。';

  @override
  String get myDevicesErrorTitle => '无法加载设备';

  @override
  String get myDevicesErrorNetwork => '无法连接服务器。';

  @override
  String get myDevicesErrorExpired => '登录已失效，请重新登录。';

  @override
  String get myDevicesErrorOther => '出了点问题，请重试。';

  @override
  String get myDevicesOnline => '在线';

  @override
  String get myDevicesOffline => '离线';

  @override
  String myDevicesLastSeen(String time) {
    return '最后在线 $time';
  }

  @override
  String myDevicesSubtitle(String id, String status) {
    return '$id · $status';
  }

  @override
  String get myDevicesThisDevice => '本机';

  @override
  String myDevicesShowAll(int count) {
    return '显示全部 $count 台设备';
  }

  @override
  String get myDevicesShowFewer => '收起';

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
  String get twoStepPhoneHint => '验证器应用就在这台手机上？复制密钥，打开验证器应用，选择「手动输入密钥」并粘贴。';

  @override
  String get twoStepScanOther => '也可以在另一台设备上用验证器扫描';

  @override
  String get addressBookTitle => '地址簿';

  @override
  String get addressBookLinkHint => '保存在账号里的设备';

  @override
  String get addressBookLinkSignedOut => '登录后使用';

  @override
  String get addressBookSignedOutTitle => '登录后查看你的地址簿';

  @override
  String get addressBookSignedOutBody => '地址簿把常用设备保存在账号里，在你登录的每台手机和电脑上都能用。';

  @override
  String get addressBookLoading => '正在加载地址簿…';

  @override
  String get addressBookLoadErrorTitle => '没能加载地址簿';

  @override
  String get addressBookNoBooksTitle => '还没有地址簿';

  @override
  String get addressBookNoBooksBody => '新建一个，把常用设备放在一起。';

  @override
  String get addressBookCreate => '新建地址簿';

  @override
  String get addressBookCreateAction => '创建';

  @override
  String get addressBookSwitchTitle => '地址簿';

  @override
  String get addressBookSwitchTip => '选择地址簿';

  @override
  String addressBookCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 台设备',
      zero: '没有设备',
    );
    return '$_temp0';
  }

  @override
  String get addressBookDelete => '删除这个地址簿';

  @override
  String addressBookDeleteTitle(String name) {
    return '删除“$name”？';
  }

  @override
  String get addressBookDeleteBody => '里面的设备会从地址簿移除，设备本身不受影响。';

  @override
  String get addressBookEmptyTitle => '这个地址簿还是空的';

  @override
  String get addressBookEmptyBody => '从以前连接过的设备里添加。';

  @override
  String get addressBookAddRecent => '从最近连接添加';

  @override
  String addressBookAliasTitle(String book) {
    return '“$book”里的别名';
  }

  @override
  String get addressBookAliasHelper => '别名保存在地址簿里，会跟着你的账号走。';

  @override
  String get addressBookRemove => '从地址簿移除';

  @override
  String addressBookRemoveTitle(String name) {
    return '移除“$name”？';
  }

  @override
  String get addressBookRemoveBody => '只移除这一条，设备和最近连接不受影响。';

  @override
  String get addressBookRemoved => '已从地址簿移除';

  @override
  String get addressBookPickerTitle => '从最近连接添加';

  @override
  String addressBookPickerSubtitle(String book) {
    return '添加到“$book”';
  }

  @override
  String get addressBookPickerNoRecent => '还没有最近连接。先连接一台设备，再回来添加。';

  @override
  String get addressBookPickerAllIn => '最近连接的设备都已经在这个地址簿里了。';

  @override
  String get addressBookPickerAlready => '已添加';

  @override
  String get addressBookPickerAdded => '已添加';

  @override
  String get addressBookPickerFailed => '没能添加';

  @override
  String addressBookPickerAdd(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '添加 $count 台',
      zero: '添加',
    );
    return '$_temp0';
  }

  @override
  String addressBookPickerPartial(int added, int failed) {
    return '已添加 $added 台，$failed 台没能添加，要重试吗？';
  }

  @override
  String addressBookDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已添加 $count 台设备',
    );
    return '$_temp0';
  }

  @override
  String get collabActionCancelRequest => '取消请求';

  @override
  String collabActionCancelRequestFor(String name) {
    return '取消向 $name 请求控制';
  }

  @override
  String chatTitle(String name) {
    return '聊天 · $name';
  }

  @override
  String get chatEmptyTitle => '还没有消息';

  @override
  String get chatEmptyBody => '在这里发送的消息只有本次会话的对方能看到。';

  @override
  String get chatComposerHint => '输入消息…';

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
  String chatFromPeer(String name) {
    return '$name 说';
  }

  @override
  String get chatCopyMessage => '复制消息';

  @override
  String get collabYou => '你';

  @override
  String get collabLocalName => '本机';

  @override
  String get collabUnnamed => '未命名设备';

  @override
  String get collabPlatformCli => '命令行';

  @override
  String get collabAgentName => 'Agent';

  @override
  String collabStackLabel(int count) {
    return '本次会话共 $count 人，点按查看名单';
  }

  @override
  String collabStackMore(int count) {
    return '+$count';
  }

  @override
  String collabTitle(int count) {
    return '协作 $count 人';
  }

  @override
  String get collabTitleName => '协作';

  @override
  String collabTitleCount(int count) {
    return '$count 人';
  }

  @override
  String get collabListLabel => '本次会话中的人';

  @override
  String get collabRoleOperating => '正在操作';

  @override
  String get collabRoleLocked => '已锁定控制';

  @override
  String get collabRoleViewing => '观看';

  @override
  String get collabRoleLocal => '本机';

  @override
  String get collabRoleAgent => 'Agent';

  @override
  String get collabRoleRequesting => '请求控制';

  @override
  String get collabRoleViewOnly => '仅查看';

  @override
  String collabStatusOperating(String name) {
    return '$name 正在操作';
  }

  @override
  String collabStatusLocked(String name) {
    return '$name 锁定了控制';
  }

  @override
  String get collabStatusLocal => '对方本机正在操作';

  @override
  String get collabStatusMine => '你在操作';

  @override
  String get collabStatusMineLocked => '你锁定了控制';

  @override
  String get collabActionRequest => '请求控制';

  @override
  String get collabActionTake => '接手控制';

  @override
  String collabActionWaiting(String name) {
    return '等待 $name 同意…';
  }

  @override
  String get collabActionGiveBack => '交还控制';

  @override
  String get collabActionLock => '锁定我的控制';

  @override
  String get collabActionUnlock => '解除锁定';

  @override
  String get collabActionAllow => '同意';

  @override
  String get collabActionDecline => '拒绝';

  @override
  String collabActionAllowFor(String name) {
    return '同意 $name 接手控制';
  }

  @override
  String collabActionDeclineFor(String name) {
    return '拒绝 $name 的请求';
  }

  @override
  String get collabHintMine => '你正在操作。别人可以用指针指示，但在你交出控制前不能点击。';

  @override
  String get collabHintMineLocked => '控制已锁定，别人需要先请求你同意。';

  @override
  String get collabHintTakeOver => '对方停手后，点按画面即可接手。';

  @override
  String collabHintLocked(String name) {
    return '$name 锁定了控制，需要先请求同意。';
  }

  @override
  String get collabHintIdle => '现在没有人在操作，点按画面即可开始。';

  @override
  String get collabHintLocal => '对方本机正在操作，停手后你的操作会恢复。';

  @override
  String get collabHintViewOnly => '你只有查看权限。';

  @override
  String collabRequestTitle(String name) {
    return '$name 请求控制';
  }

  @override
  String collabBlockedOperating(String name) {
    return '$name 正在操作，停手后点按即可接手';
  }

  @override
  String get collabBlockedLocal => '对方本机正在操作，停手后可继续';

  @override
  String collabBlockedLocked(String name) {
    return '$name 锁定了控制';
  }

  @override
  String collabRejected(String name) {
    return '$name 拒绝了你的请求';
  }

  @override
  String get collabFailed => '没有成功，请再试一次。';

  @override
  String collabJoinedOne(String a) {
    return '$a 加入了';
  }

  @override
  String collabJoinedTwo(String a, String b) {
    return '$a、$b 加入了';
  }

  @override
  String collabJoinedMany(String a, int count) {
    return '$a 等 $count 人加入了';
  }

  @override
  String collabLeftOne(String a) {
    return '$a 离开了';
  }

  @override
  String collabLeftTwo(String a, String b) {
    return '$a、$b 离开了';
  }

  @override
  String collabLeftMany(String a, int count) {
    return '$a 等 $count 人离开了';
  }

  @override
  String collabSharedMatchWindow(String name) {
    return '$name 调整了画面匹配';
  }

  @override
  String collabSharedVirtualDisplay(String name) {
    return '$name 调整了虚拟显示器';
  }

  @override
  String collabSharedSwitchDirection(String name) {
    return '$name 互换了控制方向';
  }

  @override
  String collabSharedLockScreen(String name) {
    return '$name 锁定了屏幕';
  }

  @override
  String collabSharedLogout(String name) {
    return '$name 注销了这台电脑';
  }

  @override
  String collabSharedRestart(String name) {
    return '$name 重启了这台电脑';
  }

  @override
  String collabSharedOther(String name) {
    return '$name 更改了这台电脑的设置';
  }

  @override
  String collabElsewhere(String name, String display) {
    return '$name 在 $display';
  }

  @override
  String collabDisplayNumber(int number) {
    return '显示器 $number';
  }

  @override
  String get collabSharedRestricted => '多人协作时由正在操作的人使用';

  @override
  String collabPowerOthers(int count) {
    return '会断开其他 $count 人';
  }

  @override
  String get collabHostTitle => '正在连接的人';

  @override
  String get collabHostStatusIdle => '现在没有人在操作';

  @override
  String get collabHostStatusLocalSelf => '你正在操作';

  @override
  String get collabHostTransfer => '转交控制';

  @override
  String collabHostTransferFor(String name) {
    return '把控制转交给 $name';
  }

  @override
  String get collabHostReclaim => '收回';

  @override
  String collabHostReclaimFor(String name) {
    return '从 $name 手中收回控制';
  }

  @override
  String get collabHostUnlock => '解锁';

  @override
  String collabHostUnlockFor(String name) {
    return '解除 $name 的锁定';
  }

  @override
  String get collabHostNoInput => '仅查看';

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
  String get startupFailedBody => '应用没有完成启动。请重试；如果仍然失败，请关闭后重新打开应用。';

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
  String get deviceUnnamed => '未命名设备';

  @override
  String deviceUnnamedPlatform(String platform) {
    return '$platform 设备';
  }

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
  String get connectStageWaitingHint => '请让对方在那台设备上点击「允许」。';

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
  String get connectGuestLabel => '访客链接';

  @override
  String get connectGuestUnavailableBody => '这个访客链接无效、已过期或已被使用。';

  @override
  String get connectGuestUnavailableHint => '请让对方重新发送一个访客链接。';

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
  String targetsCandCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个匹配的设备',
    );
    return '$_temp0';
  }

  @override
  String get targetsCandPick => '有多个设备匹配，请点选你要连接的那台。';

  @override
  String get targetsCandPickOne => '没有完全匹配的设备，请点选你要连接的那台。';

  @override
  String get targetsCandList => '匹配的设备';

  @override
  String get targetsCandSourceId => 'ID';

  @override
  String get targetsCandSourceAlias => '别名';

  @override
  String get targetsCandSourceAddressBook => '地址簿';

  @override
  String get targetsCandSourceMyDevice => '我的设备';

  @override
  String get targetsCandSourceRecent => '最近';

  @override
  String get targetsCandNone => '没有匹配的设备，点「连接」将按 ID 连接。';

  @override
  String get targetsCandNoneName => '没有匹配的设备。';

  @override
  String targetsCandNotFound(String name) {
    return '找不到名为「$name」的设备。请检查名称，或直接输入设备 ID。';
  }

  @override
  String get targetsRecentPinned => '已置顶';

  @override
  String get targetsActionAlias => '设置别名…';

  @override
  String get targetsActionAliasEdit => '修改别名…';

  @override
  String get targetsActionPin => '置顶';

  @override
  String get targetsActionUnpin => '取消置顶';

  @override
  String get targetsActionAddBook => '加入地址簿…';

  @override
  String targetsPinned(String name) {
    return '已置顶「$name」';
  }

  @override
  String targetsUnpinned(String name) {
    return '已取消置顶「$name」';
  }

  @override
  String get targetsPinFailed => '无法更改置顶，请重试。';

  @override
  String get targetsAliasTitle => '别名';

  @override
  String get targetsAliasLabel => '别名';

  @override
  String get targetsAliasHint => '例如：爸爸的电脑';

  @override
  String targetsAliasHelper(String name) {
    return '设备名称：$name。别名只有你自己能看到，保存在这部手机上。';
  }

  @override
  String get targetsAliasRemove => '移除别名';

  @override
  String get targetsAliasSaved => '别名已保存';

  @override
  String get targetsAliasRemoved => '已清除别名';

  @override
  String get targetsAliasFailed => '无法保存别名，请重试。';

  @override
  String get targetsBookTitle => '加入地址簿';

  @override
  String get targetsBookPick => '加入哪个地址簿？';

  @override
  String get targetsBookAlias => '在地址簿里的别名';

  @override
  String get targetsBookAliasHint => '可选';

  @override
  String get targetsBookAlreadyAdded => '已在该地址簿中';

  @override
  String get targetsBookAdd => '加入';

  @override
  String targetsBookAdded(String book) {
    return '已加入「$book」';
  }

  @override
  String get targetsBookNone => '你还没有地址簿。新建一个，把这台设备存进去。';

  @override
  String get targetsBookNameLabel => '地址簿名称';

  @override
  String get targetsBookNameDefault => '常用设备';

  @override
  String get targetsBookCreate => '新建并加入';

  @override
  String get targetsBookLoadFailed => '无法加载你的地址簿。';

  @override
  String get targetsBookErrNetwork => '连不上服务器，请检查网络后重试。';

  @override
  String get targetsBookErrExists => '这台设备已经在该地址簿里了。';

  @override
  String get targetsBookErrSignedOut => '登录已失效，请重新登录后再试。';

  @override
  String get targetsBookErrForbidden => '你没有修改该地址簿的权限。';

  @override
  String get targetsBookErrOther => '无法加入这台设备，请重试。';

  @override
  String get targetsBookSignInTitle => '登录后才能使用地址簿';

  @override
  String get targetsBookSignInBody => '地址簿保存在你的账号里，需要先登录。最近连接仍保存在这部手机上。';

  @override
  String get targetsBookSignInAction => '登录';

  @override
  String get targetsBookNotNow => '暂不';

  @override
  String get deviceClaimAction => '把这台手机加入我的设备';

  @override
  String get deviceClaimAdded => '已把这台手机加入我的设备';

  @override
  String get deviceClaimOwnedByAnother => '这台手机在另一个账号下，需要管理员处理';

  @override
  String get deviceClaimPending => '暂时连不上服务器，连上后会自动加入';

  @override
  String get deviceClaimFailed => '没能把这台手机加入我的设备';

  @override
  String get myDevicesRemove => '从我的设备移除';

  @override
  String get myDevicesRemoveConfirm => '移除';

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
  String filesPageTitle(String name) {
    return '文件 · $name';
  }

  @override
  String get filesTabLocal => '本机';

  @override
  String get filesTabRemote => '远端';

  @override
  String get filesRefresh => '刷新';

  @override
  String get filesNewFolder => '新建文件夹';

  @override
  String get filesRename => '重命名';

  @override
  String get filesDelete => '删除';

  @override
  String get filesSelectAll => '全选';

  @override
  String get filesCancelSelection => '取消选择';

  @override
  String get filesPathBar => '当前文件夹';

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
  String get filesEmptyFolderHint => '下拉可以刷新。';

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
  String get filesGoUp => '返回上一级';

  @override
  String get filesUpload => '上传';

  @override
  String get filesUploadHere => '上传到远端当前文件夹';

  @override
  String get filesDownload => '下载';

  @override
  String get filesDownloadHere => '下载到本机当前文件夹';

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
  String get filesDetailsKindFolder => '文件夹';

  @override
  String get filesDetailsKindFile => '文件';

  @override
  String get filesDetailsKind => '类型';

  @override
  String get filesDetailsSize => '大小';

  @override
  String get filesDetailsModified => '修改时间';

  @override
  String get filesDetailsPath => '位置';

  @override
  String get filesDetailsCopyPath => '复制路径';

  @override
  String get filesTransfers => '传输队列';

  @override
  String get filesTransfersOpen => '查看传输队列';

  @override
  String get filesTransfersEmpty => '还没有传输任务';

  @override
  String get filesTransfersEmptyHint => '选中项目后点“上传”或“下载”。';

  @override
  String get filesClearFinished => '清除已结束';

  @override
  String filesStripActive(int count) {
    return '$count 项传输进行中';
  }

  @override
  String get filesStripPaused => '传输已暂停';

  @override
  String get filesStripConflict => '有传输需要处理冲突';

  @override
  String filesStripFailed(int count) {
    return '$count 项传输失败';
  }

  @override
  String get filesStripDone => '传输已全部完成';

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
  String get filesJobErrorCancelled => '传输已取消。';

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
  String followFollowing(String name) {
    return '正在跟随 $name';
  }

  @override
  String get followFollowingLocal => '正在跟随本机';

  @override
  String get followNobody => '没人操作时，画面保持不动';

  @override
  String get followMine => '你在操作，所以不跟随';

  @override
  String get followPaused => '已暂停，你手动调整了画面';

  @override
  String get followOff => '关闭后，画面不会自动切换';

  @override
  String get followResume => '恢复';

  @override
  String followSwitched(String name, int number) {
    return '跟随 $name 到显示器 $number';
  }

  @override
  String followPausedPill(String name) {
    return '已暂停跟随 $name';
  }

  @override
  String get followResumeAction => '恢复跟随';

  @override
  String get chatGroupTitleName => '群聊';

  @override
  String chatGroupTitleCount(int count) {
    return '$count 人';
  }

  @override
  String chatGroupTitle(int count) {
    return '群聊，$count 人';
  }

  @override
  String get chatGroupBeforeJoin => '你加入之前的消息不会显示';

  @override
  String get chatGroupEmptyBody => '这里的消息会发给所有连着这台电脑的人';

  @override
  String get chatTagLocal => '本机';

  @override
  String get chatTagAgent => '智能体';

  @override
  String get chatRateLimited => '发送太快了，请稍后再发';

  @override
  String chatUnreadCount(int count) {
    return '$count 条未读消息';
  }

  @override
  String chatPreviewReading(String name, String text) {
    return '$name：$text';
  }

  @override
  String get chatPreviewOpenHint => '打开聊天';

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
  String get homeIdRegistering => '正在注册…';

  @override
  String get homeOtpLabel => '一次性密码';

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
  String get homeConnectTitle => '连接到远程设备';

  @override
  String get homeConnectHint => '对方 ID';

  @override
  String get homeConnectButton => '连接';

  @override
  String get homeConnectClear => '清除';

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
  String get homeThisDevice => '本机';

  @override
  String get homeConnectSubtitle => '输入对方设备上显示的 ID，或扫描它的二维码。';

  @override
  String get homeConnectPaste => '粘贴 ID';

  @override
  String get homeScanButton => '扫描二维码';

  @override
  String get homeScanTooltip => '扫描二维码';

  @override
  String get homeOptionsToggle => '连接选项';

  @override
  String get homeIdMissingHint => '连接服务器后，这台手机会获得一个 ID。';

  @override
  String get homeOtpHelp => '把它告诉要连接这台手机的人。刷新后，旧密码立即失效。';

  @override
  String get homeHostEntryTitle => '允许他人控制这台手机';

  @override
  String get homeHostEntrySubtitle => '用连接码共享本机屏幕';

  @override
  String get homeExperimental => '实验性';

  @override
  String homeRecentSubtitle(String id, String time) {
    return '$id · $time';
  }

  @override
  String homeServerStatusSemantics(String status) {
    return '服务器状态：$status。点按打开服务器设置。';
  }

  @override
  String get serverErrorShow => '查看详情';

  @override
  String get serverErrorHide => '收起';

  @override
  String get hostEntryTitle => '共享本机';

  @override
  String get hostExperimental => '实验性';

  @override
  String get hostIntroTitle => '让他人控制这台手机';

  @override
  String get hostIntroBody => '共享屏幕，允许点按、滑动和在已聚焦的输入框中输入文字。此实验性模式会在停止共享或屏幕旋转时结束。';

  @override
  String get hostStepsTitle => '所需权限';

  @override
  String get hostScreenTitle => '屏幕录制';

  @override
  String get hostScreenWhy => '让对方看到这台手机的屏幕。每次开始共享时 Android 都会再次征求你的同意，共享期间系统会显示录屏标识。';

  @override
  String get hostAccessibilityTitle => '无障碍服务';

  @override
  String get hostAccessibilityWhy => '让对方可以在这台手机上点按和输入。不会安装任何东西，你可以随时在系统的无障碍设置里关闭。';

  @override
  String get hostGranted => '已授权';

  @override
  String get hostMissing => '未授权';

  @override
  String get hostAuthorise => '去授权';

  @override
  String get hostOpenSettings => '打开设置';

  @override
  String get hostRecheck => '重新检查';

  @override
  String get hostChecking => '检查中…';

  @override
  String get hostPrivacyTitle => '对方能看到什么';

  @override
  String get hostPrivacyBody => '共享期间，对方能看到这块屏幕上的一切（包括通知），并可以点按和输入。你可以随时在通知栏或这个页面停止共享。';

  @override
  String get hostPhoneTitle => '本机';

  @override
  String get hostPhoneId => '设备 ID';

  @override
  String get hostPhoneIdMissing => '尚未注册';

  @override
  String get hostPhoneOtp => '一次性密码';

  @override
  String get hostQrTitle => '连接二维码';

  @override
  String get hostQrBody => '另一台设备扫描此二维码即可连接，无需输入 ID 和密码。二维码有效期很短，扫描失败时请刷新。';

  @override
  String get hostQrLoading => '正在生成二维码…';

  @override
  String get hostQrError => '无法生成二维码';

  @override
  String get hostQrRefresh => '刷新二维码';

  @override
  String get hostQrSemantics => '用于连接这台手机的二维码';

  @override
  String get hostStart => '开始共享';

  @override
  String get hostStartBlocked => '授予上面两项权限后才能开始共享。';

  @override
  String get hostNotReadyTitle => '暂时还不能开始共享';

  @override
  String get hostNotReadyBody => '屏幕共享和远程输入由原生模块提供，当前版本还不包含它。没有任何内容被启动。';

  @override
  String get hostUnsupportedTitle => '这台设备不能被控制';

  @override
  String get hostUnsupportedBody => 'iPhone 和 iPad 可以控制其他设备，但不能被控制。';

  @override
  String get hostStop => '停止共享';

  @override
  String get hostWorking => '正在更新共享状态…';

  @override
  String get hostActiveTitle => '屏幕共享已开启';

  @override
  String get hostActiveBody => '只有通过认证和审批的连接才能查看并控制本机。可在此处或通知栏停止共享。';

  @override
  String get hostErrorTitle => '无法更新屏幕共享';

  @override
  String get hostErrorBody => '请检查授权和服务器连接后重试。';

  @override
  String hostApprovalHeadline(String name) {
    return '$name 请求控制这台手机';
  }

  @override
  String get hostFieldId => 'ID';

  @override
  String get hostFieldFingerprint => '设备指纹';

  @override
  String get hostSasLabel => '安全码';

  @override
  String get hostSasHint => '确认对方看到的是同一个码。如果不一致，请拒绝。';

  @override
  String get hostApprovalPermissions => '授予权限';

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
      '这是一台从没连过你手机的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点\"拒绝\"。';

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
    return 'KubeDesk 已关闭，$name 的连接随之结束。';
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
  String get nearbyEntryTooltip => '附近设备';

  @override
  String get nearbyTitle => '附近设备';

  @override
  String get nearbySubtitle => '在身边的设备之间投屏、扩展屏幕、共用键盘和鼠标。';

  @override
  String get nearbySecondScreenTitle => '副屏';

  @override
  String get nearbySecondScreenBody => '把这台设备当作电脑多出来的一块屏。';

  @override
  String get nearbyKeyboardTitle => '键鼠跨屏';

  @override
  String get nearbyKeyboardBody => '用同一套键盘和鼠标，在几台电脑之间无缝切换。';

  @override
  String get castTitle => '投屏';

  @override
  String get castBody => '把这台设备的屏幕或窗口投到附近的设备，或接收别人投来的画面。';

  @override
  String get castSendTitle => '投到其他设备';

  @override
  String get castSearching => '正在寻找设备…';

  @override
  String get castGroupLan => '本地网络中';

  @override
  String get castGroupBook => '我的设备';

  @override
  String get castReachLan => '局域网';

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
  String get castEndedBroadcast => '屏幕直播已结束。';

  @override
  String get castEndedOther => '和对方设备的连接已断开。';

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
  String castScanWaitingSas(String name, String code) {
    return '等待 $name 确认 · 安全码 $code';
  }

  @override
  String get castSendingTitle => '正在投屏';

  @override
  String castSendingScreen(int width, int height, int rate) {
    return '对方屏幕：$width × $height，$rate Hz';
  }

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
  String get castReceivingShow => '查看';

  @override
  String get castStopReceiving => '停止接收';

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
  String get castViewerCanControl => '可以操作这个画面';

  @override
  String get castViewerViewOnly => '只能观看';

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
  String get nearbyEntrySubtitle => '投屏、副屏、键鼠跨屏';

  @override
  String get nearbyStatusCasting => '正在投屏';

  @override
  String get nearbyStatusReceiving => '接收已开启';

  @override
  String get castScan => '扫码投屏';

  @override
  String get scanTitleCast => '扫码投屏';

  @override
  String get scanHintCast => '扫描对方设备「接收投屏」页面里的二维码';

  @override
  String get castDone => '完成';

  @override
  String get castCancel => '取消';

  @override
  String castBarStopSemantics(String name) {
    return '停止投屏给 $name';
  }

  @override
  String get castBarOpenSemantics => '打开附近设备';

  @override
  String get castTargetsError => '无法查找设备';

  @override
  String get castScanConnecting => '正在连接…';

  @override
  String get castScanAgain => '重新扫码';

  @override
  String get scanNoticeNeedCast => '这不是投屏码。请扫描对方设备「接收投屏」里的二维码。';

  @override
  String get castScanBody => '扫描对方设备「接收投屏」页面里的二维码，直接投屏。';

  @override
  String get castReceiveSectionTitle => '接收其他设备的投屏';

  @override
  String get castViewerCanControlShort => '可操作';

  @override
  String get castPhaseBroadcast => '等待开始直播…';

  @override
  String get castPhaseBroadcastBody => '点「开始直播」后开始投屏，可以在控制中心随时停止。';

  @override
  String castBarBroadcast(String name) {
    return '等待开始直播 · $name';
  }

  @override
  String castBarBroadcastSemantics(String name) {
    return '开始向 $name 直播';
  }

  @override
  String get castViewerStopTitle => '停止接收这次投屏？';

  @override
  String get castViewerStopBody => '这次投屏会结束，对方的画面不再显示在这里。';

  @override
  String get castViewerStopConfirm => '停止';

  @override
  String get castViewerKeepWatching => '继续观看';

  @override
  String get nearbyKvmOnlyDesktop => '键鼠跨屏只能在 Windows 和 Mac 电脑上设置。请在电脑上打开「附近设备」。';

  @override
  String get nearbyKvmOnlyDesktopTitle => '仅桌面端可用';

  @override
  String get castBroadcastPickerSemantics => '系统直播按钮';

  @override
  String get nearbyStatusBroadcast => '等待开始';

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
  String onboardingStepSemantics(int current, int total, String name) {
    return '第 $current 步，共 $total 步：$name';
  }

  @override
  String get onboardingLater => '稍后设置';

  @override
  String get serverSetupBack => '换一个地址';

  @override
  String get serverSetupPrivacy => '使用默认服务器时，连接所需的元数据（设备 ID、IP 地址等）会经过项目运营的公共服务器，你也可以填写自己的服务器。';

  @override
  String privacyNoticeAt(String url) {
    return '隐私说明：$url';
  }

  @override
  String get privacyPageUrl => 'https://desk.usekube.com/privacy/';

  @override
  String get powerCountChanged => '连接的人数有变化，请再确认一次';

  @override
  String get remoteAppsTitle => '应用';

  @override
  String get remoteAppsOpen => '打开应用';

  @override
  String get remoteAppsSearch => '搜索应用';

  @override
  String get remoteAppsCurrent => '正在手机上使用';

  @override
  String get remoteAppsRecent => '最近用过';

  @override
  String get remoteAppsRunning => '正在运行';

  @override
  String get remoteAppsOthers => '其他应用';

  @override
  String get remoteAppsNotLaunchable => '没在运行，也不能从这里启动';

  @override
  String get remoteAppsUntitled => '无标题窗口';

  @override
  String get remoteAppsNewWindow => '新建窗口';

  @override
  String get remoteAppsDesktop => '回到完整桌面';

  @override
  String get remoteAppsDesktopHint => '应用会继续在电脑上运行';

  @override
  String remoteAppsQuit(String app) {
    return '退出 $app';
  }

  @override
  String remoteAppsQuitTitle(String app) {
    return '退出 $app？';
  }

  @override
  String get remoteAppsQuitBody => '电脑上的这个应用会关闭。有没保存的内容时，它可能会在画面里询问。';

  @override
  String get remoteAppsQuitConfirm => '退出';

  @override
  String get remoteAppsEmpty => '没有可以打开的应用';

  @override
  String remoteAppsNoMatch(String query) {
    return '没有叫「$query」的应用';
  }

  @override
  String get remoteAppsFailed => '没能读取应用清单';

  @override
  String get remoteAppsUnavailable => '现在不能打开应用';

  @override
  String remoteAppsOccupied(String name) {
    return '$name 正在使用远程应用';
  }

  @override
  String get remoteAppsOccupiedUnknown => '另一个连接正在使用远程应用';

  @override
  String get remoteAppsOccupiedHint => '等对方用完，才能在这里打开应用。';

  @override
  String get remoteAppsOccupiedTakeOver => '点一个应用，就能接管并在手机上打开，对方会断开。';

  @override
  String get remoteAppsTakeOver => '接管并打开';

  @override
  String remoteAppsTakeOverTitle(String app) {
    return '接管并打开 $app？';
  }

  @override
  String remoteAppsTakeOverBody(String name) {
    return '$name 会立刻断开，也不会自动重连。这台电脑的窗口和显示器会恢复原样。';
  }

  @override
  String remoteAppsTakingOver(String name) {
    return '正在断开 $name…';
  }

  @override
  String remoteAppsTakeOverFailed(String name, String reason) {
    return '没能从 $name 接管：$reason';
  }

  @override
  String remoteAppOpening(String app) {
    return '正在打开 $app…';
  }

  @override
  String get remoteAppOpeningHint => '电脑正在准备它的窗口，可能要几秒。';

  @override
  String remoteAppUnsupported(String reason) {
    return '不能单独打开应用：$reason';
  }

  @override
  String remoteAppOpenFailed(String app, String reason) {
    return '没能打开 $app：$reason';
  }

  @override
  String remoteAppWindowFailed(String reason) {
    return '没能切换窗口：$reason';
  }

  @override
  String remoteAppLeaveFailed(String reason) {
    return '没能回到完整桌面：$reason';
  }

  @override
  String remoteAppQuitFailed(String reason) {
    return '没能退出应用：$reason';
  }

  @override
  String get remoteAppWhyUnsupported => '对方电脑还不支持（需要 macOS 14 或更高版本，并更新 KubeDesk）';

  @override
  String get remoteAppWhyDisabled => '对方没有允许使用虚拟显示器（请在对方的「设置 › 被控端安全」里打开「允许控制端使用虚拟显示器」）';

  @override
  String get remoteAppWhyViewDenied => '这个连接没有查看对方屏幕的权限';

  @override
  String get remoteAppWhyInputDenied => '这个连接没有操控对方电脑的权限';

  @override
  String get remoteAppWhyScreenRecording => '对方电脑没有给 KubeDesk「屏幕录制」权限（系统设置 › 隐私与安全性）';

  @override
  String get remoteAppWhyAccessibility => '对方电脑没有给 KubeDesk「辅助功能」权限，没法移动应用的窗口';

  @override
  String get remoteAppWhyOccupied => '另一个连接正在使用远程应用';

  @override
  String get remoteAppWhyControl => '你没有控制权，请先接手控制';

  @override
  String get remoteAppWhyAppNotFound => '这个应用已经不在对方的应用清单里了';

  @override
  String get remoteAppWhyLaunch => '对方电脑没能打开这个应用';

  @override
  String get remoteAppWhyNoWindow => '应用没有及时打开窗口';

  @override
  String get remoteAppWhyWindowGone => '这个窗口已经关闭了';

  @override
  String get remoteAppWhyBusy => '这个应用的窗口正被对方电脑上的别的功能占用，或还在还原，请稍后再试';

  @override
  String get remoteAppWhyCreation => '对方电脑没能创建虚拟屏，可能要重启那边的 KubeDesk';

  @override
  String get remoteAppWhyMove => '对方电脑没能移动应用的窗口';

  @override
  String get remoteAppWhyCapture => '对方电脑没能采集应用的画面';

  @override
  String get remoteAppWhyNotActive => '已经没有在用的远程应用了';

  @override
  String get remoteAppWhyNotAllowed => '这个连接没有这个权限';

  @override
  String get remoteAppWhyTimeout => '对方电脑没有及时完成，请再试一次';

  @override
  String get remoteAppWhyOther => '出了点问题';

  @override
  String get remoteAppNoticeBlocked => '点到了不属于这个应用的地方，没有发出去';

  @override
  String remoteAppNoticeBlockedBy(String owner) {
    return '点到了「$owner」的窗口，没有发出去';
  }

  @override
  String remoteAppNoticeForeground(String name) {
    return '对方电脑上「$name」跑到了前台，键盘输入暂时发不到这个应用';
  }

  @override
  String get remoteAppNoticeForegroundUnknown => '对方电脑上有别的应用跑到了前台，键盘输入暂时发不到这个应用';

  @override
  String remoteAppNoticeSystem(String name) {
    return '对方电脑弹出了「$name」对话框，在这里看不到，回到完整桌面可以处理';
  }

  @override
  String get remoteAppNoticeSystemUnknown => '对方电脑弹出了系统对话框，在这里看不到，回到完整桌面可以处理';

  @override
  String remoteAppEndedExited(String app) {
    return '对方电脑上的 $app 已退出';
  }

  @override
  String remoteAppEndedTakenOver(String name) {
    return '$name 接管了远程应用';
  }

  @override
  String get remoteAppEndedTakenOverUnknown => '另一个连接接管了远程应用';

  @override
  String get remoteAppEndedHost => '对方电脑结束了远程应用';

  @override
  String get remoteAppEndedDisconnected => '连接中断过，应用已回到电脑上';

  @override
  String remoteAppEndedFailed(String reason) {
    return '远程应用已结束：$reason';
  }

  @override
  String get scanTitleAny => '扫描二维码';

  @override
  String get scanTitleLogin => '扫码登录';

  @override
  String get scanTitleConnect => '扫码连接';

  @override
  String get scanHintAny => '扫描 KubeDesk 二维码';

  @override
  String get scanHintLogin => '扫描网页后台的登录二维码';

  @override
  String get scanHintConnect => '扫描要控制的设备上显示的二维码';

  @override
  String get scanClose => '关闭扫描';

  @override
  String get scanTorchOn => '打开手电筒';

  @override
  String get scanTorchOff => '关闭手电筒';

  @override
  String get scanEnterManually => '手动输入';

  @override
  String get scanManualTitle => '手动输入';

  @override
  String get scanManualLabel => '二维码内容';

  @override
  String get scanManualHint => '粘贴二维码中的文本';

  @override
  String get scanManualPaste => '粘贴';

  @override
  String get scanResolving => '正在读取…';

  @override
  String get scanCameraStarting => '正在启动相机…';

  @override
  String get scanDeniedTitle => '未允许使用相机';

  @override
  String get scanDeniedBody => 'KubeDesk 只用相机读取二维码。请打开系统设置，找到本应用并允许使用相机，然后回到这里。';

  @override
  String get scanDeniedRetry => '已允许，重试';

  @override
  String get scanNoCameraTitle => '没有可用的相机';

  @override
  String get scanNoCameraBody => '这台设备没有相机。你仍然可以手动输入二维码内容。';

  @override
  String get scanFailedTitle => '相机无法启动';

  @override
  String get scanFailedBody => '可能被其他应用占用。请关闭其他相机应用后重试。';

  @override
  String get scanNoticeInvalid => '这不是 KubeDesk 的二维码。';

  @override
  String get scanNoticeExpired => '二维码已过期，请刷新后重新扫描。';

  @override
  String scanNoticeGeneric(String code) {
    return '无法读取二维码（$code）。';
  }

  @override
  String get scanNoticeNeedLogin => '这是连接二维码。请扫描网页后台显示的登录二维码。';

  @override
  String get scanNoticeNeedConnect => '这是登录二维码。请扫描要控制的设备上显示的二维码。';

  @override
  String get scanLoginTitle => '登录网页后台';

  @override
  String get scanLoginBody => '有网页正在请求使用你的账号登录。只有确认是你本人操作时才批准。';

  @override
  String get scanLoginClient => '浏览器';

  @override
  String get scanLoginServer => '服务器';

  @override
  String get scanLoginAccount => '账号';

  @override
  String scanLoginExpiresIn(String time) {
    return '$time 后过期';
  }

  @override
  String get scanLoginExpired => '二维码已过期。请刷新网页后重新扫描。';

  @override
  String get scanLoginNoAccountTitle => '这台手机尚未登录账号';

  @override
  String get scanLoginNoAccountBody => '请先在本应用里登录账号，然后重新扫描。';

  @override
  String get scanLoginApprove => '批准登录';

  @override
  String get scanLoginReject => '拒绝';

  @override
  String get scanLoginApproving => '正在登录…';

  @override
  String get scanLoginDone => '已登录网页后台';

  @override
  String get scanLoginDoneBody => '现在可以回到浏览器了。';

  @override
  String get scanLoginErrorTitle => '登录没有成功';

  @override
  String get scanLoginErrorExpired => '二维码已过期，请刷新网页后重新扫描。';

  @override
  String get scanLoginErrorNotSignedIn => '这台手机尚未登录账号。';

  @override
  String get scanLoginErrorNetwork => '网络出错，请检查网络后重试。';

  @override
  String scanLoginErrorGeneric(String code) {
    return '登录失败（$code）。';
  }

  @override
  String get scanConnectTitle => '连接到这台设备？';

  @override
  String get scanConnectId => 'ID';

  @override
  String get scanConnectOneTime => '二维码里带有一次性密码，无需再输入密码。';

  @override
  String get scanConnectNoCode => '二维码里没有密码，连接时可能需要输入。';

  @override
  String get scanConnectServerTitle => '服务器不同';

  @override
  String scanConnectServerBody(String server) {
    return '这台设备注册在 $server，不是本应用当前设置的服务器，连接可能失败。';
  }

  @override
  String get scanConnectButton => '连接';

  @override
  String get scanAdminTitle => '批准管理登录';

  @override
  String get scanAdminWarnTitle => '批准后，这个浏览器可以管理整个服务端（30 分钟）';

  @override
  String get scanAdminWarnBody => '只有确认是你本人在下面这个浏览器上发起的，才批准。';

  @override
  String get scanAdminIp => 'IP 地址';

  @override
  String get scanAdminUnknown => '未提供';

  @override
  String get scanAdminApprove => '批准';

  @override
  String get scanAdminConfirmTitle => '确认批准管理登录？';

  @override
  String scanAdminConfirmBody(String ip) {
    return '来自 $ip 的浏览器将可以管理整个服务端，30 分钟内有效。';
  }

  @override
  String get scanAdminConfirmBodyNoIp => '这个浏览器将可以管理整个服务端，30 分钟内有效。';

  @override
  String get scanAdminDone => '已批准管理登录';

  @override
  String get scanAdminDoneBody => '这个浏览器现在可以管理服务端，30 分钟内有效。可以回到浏览器了。';

  @override
  String get scanAdminNeedTwoStepTitle => '在外网批准管理登录，需要先开启两步验证';

  @override
  String get scanAdminNeedTwoStepBody => '开启后退出，再用密码和验证码重新登录。';

  @override
  String get scanAdminNeedTwoStepOr => '也可以在家里或公司内网登录 App。';

  @override
  String get scanAdminNeedTwoStepAction => '去开启两步验证';

  @override
  String get scanAdminNeedCodeTitle => '这次登录没有用验证码';

  @override
  String get scanAdminNeedCodeBody => '请退出后，用密码和验证码重新登录，再扫码。';

  @override
  String get scanAdminNeedCodeAction => '退出并重新登录';

  @override
  String get scanAdminNotAdminTitle => '这个账号不是管理员';

  @override
  String get scanAdminNotAdminBody => '请先用管理员账号，在家里或公司内网登录 KubeDesk App，再扫码批准。';

  @override
  String get secondDisplayTitle => '当别人的副屏';

  @override
  String get secondDisplayBody => '连到另一台电脑，在这台设备上显示它多出来的一块屏。';

  @override
  String get secondDisplayAction => '连接一台电脑…';

  @override
  String get secondNeedsHostTitle => '这台设备只能当副屏';

  @override
  String get secondSessionsTitle => '正在使用的副屏';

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
  String get secondSideDisplayPrompt => '在对方电脑的显示布局中选择一个方向';

  @override
  String get secondSideHint => '这个方向上的其他屏幕可能会排在主屏和副屏之间。';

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
  String get secondErrorNoDriverBody => '要当主机的那台电脑没有安装虚拟显示驱动。';

  @override
  String get secondErrorDisabledTitle => '虚拟显示器已关闭';

  @override
  String get secondErrorDisabledBody => '请在做主机的那台电脑的设置里打开「允许控制端添加虚拟显示器」。';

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
  String get secondSupportPhoneBody => '手机和平板只能当电脑的副屏，不能把其他设备当副屏。';

  @override
  String get secondBecomeSearching => '正在寻找本地网络里的电脑…';

  @override
  String get secondBecomeNoneFound => '本地网络里没有找到电脑。可以在下面输入某台电脑的 ID。';

  @override
  String get secondBecomeSelected => '已选择';

  @override
  String get secondBecomeCancel => '取消';

  @override
  String get secondRetry => '重试';

  @override
  String get secondViewerHandle => '显示退出副屏的入口';

  @override
  String secondViewerTitle(String name) {
    return '$name 的副屏';
  }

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
  String get sessionQualityAuto => '自动';

  @override
  String get sessionQualitySpeed => '速度优先';

  @override
  String get sessionQualityBalanced => '均衡';

  @override
  String get sessionQualityQuality => '画质优先';

  @override
  String get sessionKeyboardMapped => '按键映射';

  @override
  String get sessionKeyboardMappedHint => '按物理键位发送，适合快捷键和游戏。';

  @override
  String get sessionKeyboardTranslate => '字符翻译';

  @override
  String get sessionKeyboardTranslateHint => '按输入的字符发送，遵循本机键盘布局。';

  @override
  String get sessionClipboardOn => '剪贴板同步已开启';

  @override
  String get sessionClipboardOff => '剪贴板同步已关闭';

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
  String get sessionEndedPermissionDenied => '对方收回了你的访问权限。请对方重新允许后再连接。';

  @override
  String get sessionEndedVideoDecode => '无法解码远程画面。';

  @override
  String get sessionEndedUnknown => '会话意外结束。';

  @override
  String get sessionCtrlAltDelSent => '已发送 Ctrl+Alt+Del';

  @override
  String sessionDisplayItem(String name, int width, int height) {
    return '$name（$width×$height）';
  }

  @override
  String get sessionDisplayPrimary => '主屏';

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
  String sessionClipboardSent(String summary) {
    return '最近发送：$summary';
  }

  @override
  String sessionClipboardReceived(String summary) {
    return '最近收到：$summary';
  }

  @override
  String get sessionModeTouchpad => '触控板模式';

  @override
  String get sessionModeDirect => '直接点击';

  @override
  String get sessionModeTouchpadHint => '滑动移动光标，像笔记本触控板；轻点点击。长按不动再松开是右键，长按后滑动是拖拽。滚动用右侧的滚动条。';

  @override
  String get sessionModeDirectHint => '光标直接跳到手指触摸的位置，单指滑动是移动画面，滚动用右侧的滚动条。';

  @override
  String sessionToolbarMode(String mode) {
    return '触控方式：$mode，轻点更改';
  }

  @override
  String get sessionToolbarKeyboardShow => '显示键盘';

  @override
  String get sessionToolbarKeyboardHide => '收起键盘';

  @override
  String get sessionToolbarKeys => '特殊按键';

  @override
  String get sessionToolbarKeysHide => '收起特殊按键';

  @override
  String get sessionToolbarMore => '更多';

  @override
  String get sessionToolbarCollapse => '隐藏工具条';

  @override
  String get sessionToolbarExpand => '显示工具条';

  @override
  String get sessionToolbarZoomReset => '适应屏幕';

  @override
  String get sessionKeysMore => '更多按键';

  @override
  String get sessionKeysLess => '收起';

  @override
  String get sessionKeysModifierHint => '轻点修饰键：只对下一个按键生效；长按：保持按下。';

  @override
  String get sessionKeyOnce => '对下一个按键生效';

  @override
  String get sessionKeyLocked => '保持按下';

  @override
  String get sessionMoreTitle => '会话选项';

  @override
  String get sessionMoreSectionPicture => '画面';

  @override
  String get sessionMoreSectionInput => '输入';

  @override
  String get sessionMoreSectionTools => '工具';

  @override
  String get sessionMoreDisplays => '显示器';

  @override
  String get sessionMoreQuality => '画质';

  @override
  String get sessionMoreViewOnly => '仅查看';

  @override
  String get sessionMoreViewOnlyHint => '禁止触控和键盘输入。';

  @override
  String get sessionMoreKeyboardMode => '键盘模式';

  @override
  String get sessionMoreClipboard => '剪贴板同步';

  @override
  String get sessionMoreFiles => '文件传输';

  @override
  String get sessionMoreChat => '聊天';

  @override
  String sessionMoreZoom(int percent) {
    return '缩放 $percent%';
  }

  @override
  String get sessionMoreFit => '适应屏幕';

  @override
  String get sessionMoreActual => '原始大小';

  @override
  String get sessionMoreSpeed => '光标速度';

  @override
  String get sessionMoreNatural => '自然滚动';

  @override
  String get sessionMoreNaturalHint => '直接点击模式下，双指滚动时内容跟随手指移动。';

  @override
  String get sessionMoreHelp => '触控手势';

  @override
  String get sessionMoreInfo => '连接详情';

  @override
  String get sessionMoreCtrlAltDel => '发送 Ctrl+Alt+Del';

  @override
  String get sessionMoreDisconnect => '断开连接';

  @override
  String sessionDisconnectTitle(String name) {
    return '断开与 $name 的连接？';
  }

  @override
  String get sessionDisconnectBody => '远程会话将结束。';

  @override
  String get sessionKeepConnected => '继续连接';

  @override
  String get sessionEndedBack => '返回首页';

  @override
  String get sessionViewOnlyBadge => '仅查看';

  @override
  String get sessionPickQuality => '画质';

  @override
  String get sessionPickDisplay => '选择显示器';

  @override
  String get sessionHelpTitle => '触控手势';

  @override
  String get sessionGestureSlide => '单指滑动';

  @override
  String get sessionGestureTap => '轻点';

  @override
  String get sessionGestureTwoTap => '双指轻点';

  @override
  String get sessionGestureHold => '长按';

  @override
  String get sessionGestureHoldSlide => '长按后滑动';

  @override
  String get sessionGestureTwoSlide => '双指滑动';

  @override
  String get sessionGesturePinch => '双指捏合';

  @override
  String get sessionActionLeftClickHere => '在触点左键单击';

  @override
  String get sessionActionRightClick => '右键单击';

  @override
  String get sessionActionScrollOrMove => '滚动；画面放大时先移动画面，到边再滚动';

  @override
  String get sessionActionZoom => '缩放并移动画面';

  @override
  String get sessionCoachMore => '全部手势';

  @override
  String get sessionCoachGotIt => '知道了';

  @override
  String get sessionAssistSection => '对方电脑';

  @override
  String get sessionAssistAudio => '远程声音';

  @override
  String get sessionAssistAudioHint => '听到对方电脑播放的声音';

  @override
  String get sessionAssistVolume => '音量';

  @override
  String sessionAssistVolumePercent(int percent) {
    return '$percent%';
  }

  @override
  String get sessionAssistPrivacy => '隐私模式';

  @override
  String get sessionAssistPrivacyHint => '你操作时，对方电脑的屏幕会变黑';

  @override
  String get sessionAssistPrivacyBlock => '同时锁定对方的键盘和鼠标';

  @override
  String get sessionAssistPrivacyBlockHint => '关闭之前，对方电脑旁的人无法操作它。';

  @override
  String get sessionAssistPrivacyUnsupported => '对方电脑不支持隐私模式。';

  @override
  String get sessionAssistPrivacyBadge => '隐私模式已开启';

  @override
  String get sessionAssistPower => '电源';

  @override
  String get sessionAssistPowerHint => '锁屏、注销或重启';

  @override
  String get sessionAssistLock => '锁屏';

  @override
  String get sessionAssistLogout => '注销';

  @override
  String get sessionAssistRestart => '重启';

  @override
  String sessionAssistConfirmLockTitle(String name) {
    return '锁定 $name 的屏幕？';
  }

  @override
  String sessionAssistConfirmLogoutTitle(String name) {
    return '在 $name 上注销？';
  }

  @override
  String sessionAssistConfirmRestartTitle(String name) {
    return '重启 $name？';
  }

  @override
  String get sessionAssistConfirmLockBody => '对方电脑会显示锁屏界面，需要输入密码才能继续使用。';

  @override
  String get sessionAssistConfirmLogoutBody => '对方电脑当前登录的用户会被注销，未保存的内容可能丢失。';

  @override
  String get sessionAssistConfirmRestartBody => '对方电脑会重启，当前连接会中断，未保存的内容可能丢失。';

  @override
  String get sessionAssistReconnect => '重启后自动重新连接';

  @override
  String get sessionAssistReconnectHint => '最多等待 5 分钟，等对方电脑重新上线。';

  @override
  String get sessionAssistWaitingTitle => '正在等待对方电脑重启…';

  @override
  String get sessionAssistWaitingBody => '对方电脑重新上线后会自动继续会话，最多等待 5 分钟。';

  @override
  String get sessionAssistWaitingCancel => '取消并断开';

  @override
  String get sessionAssistLockSent => '已发送锁屏请求';

  @override
  String get sessionAssistLogoutSent => '已发送注销请求';

  @override
  String get sessionAssistRestartSent => '已发送重启请求';

  @override
  String get sessionAssistNotAllowed => '对方未允许';

  @override
  String get sessionAssistUnsupported => '对方电脑不支持此功能。';

  @override
  String get sessionAssistFailed => '没有成功，请重试。';

  @override
  String get sessionAssistRecording => '正在录像';

  @override
  String get sessionAssistViewOnlyByHost => '对方只允许查看';

  @override
  String sessionAssistPermsOff(String list) {
    return '对方已关闭：$list';
  }

  @override
  String sessionAssistPermsOn(String list) {
    return '对方已开启：$list';
  }

  @override
  String get sessionAssistListSeparator => '、';

  @override
  String get sessionAssistPermView => '查看屏幕';

  @override
  String get sessionAssistPermInput => '键盘和鼠标';

  @override
  String get sessionAssistPermClipboardRead => '读取剪贴板';

  @override
  String get sessionAssistPermClipboardWrite => '写入剪贴板';

  @override
  String get sessionAssistPermFileRead => '读取文件';

  @override
  String get sessionAssistPermFileWrite => '写入文件';

  @override
  String get sessionAssistPermAudio => '声音';

  @override
  String get sessionAssistPermRestart => '锁屏、注销、重启';

  @override
  String get sessionAssistPermPrivacy => '隐私模式';

  @override
  String get sessionAssistPermAnnotation => '批注';

  @override
  String get sessionAssistPermChat => '聊天';

  @override
  String get sessionAssistPermTerminal => '终端';

  @override
  String get sessionAssistPermTunnel => '端口转发';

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
  String get sessionEndedPeerSessionLost => '原来的会话已经失效，没能自动恢复。';

  @override
  String get sessionReconnect => '重新连接';

  @override
  String get sessionRestoring => '正在恢复连接…';

  @override
  String get sessionEndedByPolicy => '服务器或管理员的规则结束了这次会话。';

  @override
  String get sessionEndedByPolicyHint => '这是规则限制，不是网络故障。需要继续的话请联系管理员。';

  @override
  String get sessionLinkStalled => '网络不稳定，正在等待对方的响应…';

  @override
  String get sessionLinkReconnecting => '网络不稳定，正在重连…';

  @override
  String sessionLinkReconnectingAttempt(int attempt) {
    return '网络不稳定，正在重连…（第 $attempt 次）';
  }

  @override
  String get sessionLinkWillResume => '连接恢复后画面会自动继续。';

  @override
  String get sessionHostInputBadge => '对方可能收不到你的操作';

  @override
  String get sessionTouchViewOnly => '当前是仅查看模式，触控不会发送到对方。';

  @override
  String get sessionTouchHostDenied => '对方没有授予键盘和鼠标权限。请对方在被控端打开“键盘和鼠标”。';

  @override
  String get sessionTouchIssueSecure => '对方正在登录界面或管理员确认窗口。你的触控仍会发送，但对方可能收不到：需要对方安装后台服务才能操作。';

  @override
  String get sessionTouchIssueAccess =>
      '对方的 Mac 还没给辅助功能权限。你的触控仍会发送，但对方可能收不到。请对方在“系统设置 → 隐私与安全性”里允许本应用。';

  @override
  String get sessionTouchIssueElevated => '对方正在使用管理员权限的窗口。你的触控仍会发送，但系统可能会拦下。请对方关掉它，或安装后台服务。';

  @override
  String get sessionTouchIssueFailed => '对方的电脑可能没有收到你的触控。操作仍会发送；请对方检查系统权限并重启本应用。';

  @override
  String get cameraEntry => '查看摄像头';

  @override
  String get cameraEntryHint => '查看对方电脑的摄像头，每次都需要对方同意。';

  @override
  String cameraDeviceFallback(int number) {
    return '摄像头 $number';
  }

  @override
  String get cameraPageTitle => '摄像头';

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
  String get cameraPageCancel => '取消请求';

  @override
  String get cameraPageBack => '返回会话';

  @override
  String get cameraPageEndedTitle => '连接已结束';

  @override
  String get cameraPageEndedBody => '无法再查看对方的摄像头。';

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
  String get sessionToolbarSendClipboard => '发送剪贴板';

  @override
  String get sessionClipCopied => '已复制到手机';

  @override
  String get sessionClipSentNote => '已把剪贴板发送到电脑';

  @override
  String get sessionClipEmpty => '手机剪贴板是空的';

  @override
  String get sessionClipSyncOff => '剪贴板同步已关闭，请在“更多”里开启。';

  @override
  String get sessionClipNotAllowedNote => '对方不允许发送剪贴板';

  @override
  String get sessionClipUnsupportedNote => '电脑上复制的内容无法同步，文件请用文件传输。';

  @override
  String get sessionClipWriteFailed => '无法写入手机剪贴板';

  @override
  String get sessionClipReadFailed => '无法读取手机剪贴板';

  @override
  String get sessionClipImageTooLarge => '图片太大，无法发送';

  @override
  String get sessionClipTooLarge => '内容太大，无法发送';

  @override
  String get sessionClipBusy => '上一项还在发送';

  @override
  String get sessionClipSendFailed => '剪贴板发送失败';

  @override
  String get sessionClipOffSummary => '已关闭。开启后，文字和图片可以在手机和电脑之间复制。';

  @override
  String get sessionClipOnSummary => '已开启。文字和图片双向复制。';

  @override
  String get sessionClipHow => '手机剪贴板会在你回到 App、点「发送剪贴板」、发送粘贴快捷键之前发给电脑。读取时系统可能弹出提示。';

  @override
  String get sessionClipHowManual => '手机剪贴板会在你点「发送剪贴板」、发送粘贴快捷键之前发给电脑。App 每次读取剪贴板时，iOS 都会请你确认。';

  @override
  String get sessionClipImage => '图片';

  @override
  String get sessionClipUnsupportedTitle => '这个内容无法复制';

  @override
  String get sessionClipUnsupportedBody => '剪贴板只同步文字和图片。要传文件，请使用文件传输。';

  @override
  String get sessionClipToggleFailed => '无法更改剪贴板同步，请重试。';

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
  String get sessionElevateEntry => '请求管理员权限';

  @override
  String get sessionElevateEntryHint => '需要对方电脑前的人在 Windows 里确认。';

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
  String get sessionMoreTouchMode => '触控方式';

  @override
  String get sessionPickTouchMode => '触控方式';

  @override
  String get sessionRecommended => '推荐';

  @override
  String get sessionGestureDoubleTap => '双击';

  @override
  String get sessionGestureHoldLift => '长按后松开';

  @override
  String get sessionGestureBarDrag => '拖动滚动条';

  @override
  String get sessionGestureBarTap => '轻点滚动条的箭头';

  @override
  String get sessionGestureBarHold => '按住滚动条的箭头';

  @override
  String get sessionActionMoveCursor => '移动光标，滑得快走得远';

  @override
  String get sessionActionLeftClickAtCursor => '在光标处左键单击';

  @override
  String get sessionActionDoubleClickAtCursor => '在光标处双击';

  @override
  String get sessionActionMagnifier => '轻震，光标处出现放大镜';

  @override
  String get sessionActionRightClickAtCursor => '在光标处右键单击';

  @override
  String get sessionActionDragAtCursor => '按住左键并移动光标，松开放开左键';

  @override
  String get sessionActionMovePicture => '自由移动画面，至少留四分之一在屏幕内';

  @override
  String get sessionActionFitPicture => '画面复位，铺满屏幕';

  @override
  String get sessionActionBarDrag => '滚动，甩动后带惯性；横向拖动横向滚动';

  @override
  String get sessionActionBarTap => '滚动约三行';

  @override
  String get sessionActionBarHold => '持续滚动，越来越快';

  @override
  String get sessionCoachBodyTouchpad => '滑动移动光标，轻点点击。长按不动再松开是右键。双指移动、缩放画面，双指轻点复位。滚动用右侧的滚动条。';

  @override
  String get sessionCoachBodyDirect => '轻点在触点点击，连点两次是双击，长按是右键。单指滑动移动画面。双指滑动或右侧滚动条滚动，双指捏合缩放。';

  @override
  String get sessionCoachChangedTitle => '触控手势有调整';

  @override
  String get sessionCoachChangedSlide => '单指滑动现在是移动光标，像笔记本触控板，不再滚动，滚动请用右侧的滚动条。';

  @override
  String get sessionCoachChangedTwoTap => '双指轻点不再是右键，右键改为长按后松开；双指轻点现在是画面复位。';

  @override
  String get sessionLoupeHolding => '拖动中';

  @override
  String get sessionLoupeRightClick => '右键';

  @override
  String get sessionScrollBar => '滚动条';

  @override
  String get sessionScrollUp => '向上滚动';

  @override
  String get sessionScrollDown => '向下滚动';

  @override
  String get sessionActionPanPicture => '移动画面';

  @override
  String get sessionActionDoubleClickHere => '在触点双击';

  @override
  String get sessionGuideEntry => '查看手势说明';

  @override
  String get sessionToolbarStick => '滚轮摇杆';

  @override
  String get sessionStickHint => '按住后向上下左右滑动即可滚动，滑得越远越快，松手即停。';

  @override
  String get sessionGestureStick => '按住滚轮摇杆后滑动';

  @override
  String get sessionActionStick => '向滑动的方向滚动，滑得越远越快；轻轻一滑可以一行一行地滚';

  @override
  String get sessionPrefShowCursor => '显示光标';

  @override
  String get sessionPrefShowCursorHint => '在画面上显示光标。仅对本次会话生效。';

  @override
  String get sessionPrefShowCursorOffTouchpad => '触控板模式下，关闭后将看不到点击的位置。仅对本次会话生效。';

  @override
  String get sessionPrefSwapButtons => '交换鼠标左右键';

  @override
  String get sessionPrefSwapHint => '轻点变成右键，双指轻点变成左键。仅对本次会话生效。';

  @override
  String get sessionMacShortcuts => 'Mac 风格快捷键';

  @override
  String get sessionMacShortcutsHint => '外接键盘上的 Ctrl 当作 Command。仅对本次会话生效。';

  @override
  String get sessionMacShortcutsFailed => '无法更改快捷键映射';

  @override
  String get openSessionsTitle => '进行中的会话';

  @override
  String get openSessionConnected => '已连接';

  @override
  String get openSessionReconnecting => '正在重连';

  @override
  String get openSessionEnded => '已断开';

  @override
  String get openSessionCurrent => '当前';

  @override
  String openSessionDisconnect(String name) {
    return '断开与 $name 的连接';
  }

  @override
  String openSessionDismiss(String name) {
    return '从列表中移除 $name';
  }

  @override
  String openSessionKept(String name) {
    return '“$name”仍保持连接，可以在首页返回或断开。';
  }

  @override
  String get switchTitle => '切换会话';

  @override
  String get switchTooltip => '切换会话';

  @override
  String get switchHint => '长按工具栏上的切换按钮，可以直接回到上一个会话。';

  @override
  String get switchConnectOther => '连接其他设备';

  @override
  String sessionLimitTitle(int count) {
    return '已经连着 $count 台设备';
  }

  @override
  String get sessionLimitBody => '先断开其中一台，才能连接新设备。';

  @override
  String get sessionLimitDisconnect => '断开';

  @override
  String get sessionVoiceEntry => '语音通话';

  @override
  String get sessionVoiceEntryHint => '用麦克风和对方说话，和「远程声音」是两个独立的开关。';

  @override
  String get sessionVoiceEntryBusy => '已经在通话中';

  @override
  String sessionVoiceCalling(String name) {
    return '正在呼叫 $name…';
  }

  @override
  String get sessionVoiceConnecting => '正在接通…';

  @override
  String sessionVoiceInCallWith(String name) {
    return '正在和 $name 通话';
  }

  @override
  String get sessionVoiceYouMuted => '你已静音';

  @override
  String get sessionVoicePeerMuted => '对方已静音';

  @override
  String get sessionVoiceMute => '静音';

  @override
  String get sessionVoiceUnmute => '取消静音';

  @override
  String get sessionVoiceHangUp => '挂断';

  @override
  String get sessionVoiceCancelCall => '取消呼叫';

  @override
  String get sessionVoiceAnswer => '接听';

  @override
  String get sessionVoiceDecline => '拒绝';

  @override
  String sessionVoiceIncoming(String name) {
    return '$name 来电';
  }

  @override
  String sessionVoiceIncomingCountdown(int seconds) {
    return '$seconds 秒后停止响铃';
  }

  @override
  String get sessionVoiceEndPeerRejected => '对方拒绝了通话。';

  @override
  String get sessionVoiceEndNoAnswer => '对方没有接听。';

  @override
  String get sessionVoiceEndMissed => '错过了一次来电。';

  @override
  String get sessionVoiceEndPeerHungUp => '对方已挂断。';

  @override
  String get sessionVoiceEndBusy => '对方正在通话中，请稍后再试。';

  @override
  String get sessionVoiceEndPeerMic => '对方没有允许 KubeDesk 使用麦克风，通话无法接通。请让对方在系统设置里允许后再试。';

  @override
  String get sessionVoiceEndRevoked => '语音通话权限已被关闭，通话已结束。';

  @override
  String get sessionVoiceEndUnavailable => '对方电脑现在无法通话。';

  @override
  String get sessionVoiceEndMedia => '音频设备出现问题，通话已结束。请检查麦克风和扬声器后再试。';

  @override
  String get sessionVoiceEndMicDenied => 'KubeDesk 没有麦克风权限，通话无法开始。';

  @override
  String get sessionVoiceErrPermission => '这次连接不允许语音通话。';

  @override
  String get sessionVoiceErrBusy => '已经有一个通话在进行中。';

  @override
  String get sessionVoiceErrUnavailable => '对方电脑现在无法通话。';

  @override
  String get sessionVoiceErrGeneric => '通话没有成功，请重试。';

  @override
  String get sessionVoiceMicExplainTitle => '语音通话需要使用麦克风';

  @override
  String get sessionVoiceMicExplainBody => '语音通话要让对方听到你的声音，所以通话期间 KubeDesk 需要使用麦克风。点「继续」后，系统会请你确认。';

  @override
  String get sessionVoiceMicContinue => '继续';

  @override
  String get sessionVoiceMicNotNow => '暂不';

  @override
  String get sessionVoiceMicDeniedTitle => '麦克风权限没有开启';

  @override
  String get sessionVoiceMicDeniedBodyAndroid => 'KubeDesk 没有麦克风权限。请打开应用设置，进入「权限 > 麦克风」并允许，然后重试。';

  @override
  String get sessionVoiceMicDeniedBodyIos => 'KubeDesk 没有麦克风权限。请打开「设置」，找到 KubeDesk，打开「麦克风」，然后重试。';

  @override
  String get sessionVoiceMicOpenSettings => '打开设置';

  @override
  String get sessionVoiceMicSettingsFailed => '没能打开设置，请自己打开，并允许 KubeDesk 使用麦克风。';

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
  String get winSessionDisconnectedShort => '已断开';

  @override
  String get winSessionPickerTitle => '选择 Windows 会话';

  @override
  String get winSessionPickerSwitchTitle => '切换 Windows 会话';

  @override
  String winSessionPickerIntro(String name) {
    return '$name 上有不止一个 Windows 会话，选择你要查看和控制的那一个。';
  }

  @override
  String winSessionPickerSwitchIntro(String name) {
    return '选择 $name 上的另一个 Windows 会话。画面、键盘、文件和剪贴板都会改为那个会话的。';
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
  String get winSessionErrOther => '没能切换。';

  @override
  String get winSessionMenuEntry => '切换 Windows 会话';

  @override
  String get winSessionMenuEntryHint => '选择对方电脑上的另一个登录会话。';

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
  String get settingsTitle => '设置';

  @override
  String get settingsSectionServer => '服务器';

  @override
  String get settingsSectionAppearance => '外观';

  @override
  String get settingsSectionConnection => '连接默认值';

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
  String get settingsQualityHint => '新会话使用此画质，会话中可以随时调整。';

  @override
  String get settingsSectionTouch => '触控';

  @override
  String get settingsTouchMode => '默认触控模式';

  @override
  String get settingsPointerSpeed => '光标速度';

  @override
  String get settingsPointerSpeedHint => '触控板模式下，手指移动时光标跟随的幅度。';

  @override
  String settingsPointerSpeedValue(String value) {
    return '$value×';
  }

  @override
  String get settingsPointerSpeedReset => '恢复默认';

  @override
  String get settingsNaturalScroll => '自然滚动';

  @override
  String get settingsNaturalScrollHint => '直接点击模式下，双指滚动时内容跟随手指移动，和手机一样。关闭后使用传统的鼠标滚轮方向。';

  @override
  String get settingsHaptics => '振动反馈';

  @override
  String get settingsHapticsHint => '长按和右键点击时轻微振动。';

  @override
  String get settingsQualityCustom => '自定义';

  @override
  String get settingsSectionHost => '共享本机';

  @override
  String get settingsExperimental => '实验性';

  @override
  String get settingsHostEntry => '允许他人控制这台手机';

  @override
  String get settingsHostEntryHint => '所需权限、连接二维码和状态。';

  @override
  String get settingsAboutLicenses => '开源许可';

  @override
  String get settingsLockTitle => '设置锁';

  @override
  String get settingsLockHint => '设了 PIN 之后，修改服务器、代理、连接规则和设备名称前要先输入 PIN。它只是防止别人顺手改动，不是严格的保护。';

  @override
  String get settingsLockStatusNone => '未设置 PIN';

  @override
  String get settingsLockStatusLocked => '已锁定';

  @override
  String get settingsLockStatusUnlocked => '已解锁';

  @override
  String settingsLockStatusUnlockedLeft(String time) {
    return '已解锁，剩余 $time';
  }

  @override
  String get settingsLockSet => '设置 PIN…';

  @override
  String get settingsLockChange => '修改 PIN…';

  @override
  String get settingsLockRemove => '清除 PIN…';

  @override
  String get settingsLockNow => '立即锁定';

  @override
  String get settingsLockUnlock => '解锁';

  @override
  String get settingsLockBannerTitle => '设置已锁定';

  @override
  String get settingsLockBannerBody => '输入 PIN 才能修改受保护的设置。';

  @override
  String get settingsLockedBadge => '已锁定';

  @override
  String get settingsLockUnlockTitle => '输入 PIN';

  @override
  String get settingsLockUnlockBody => '解锁后，5 分钟内可以修改受保护的设置。';

  @override
  String get settingsLockPinLabel => 'PIN';

  @override
  String get settingsLockPinHelp => '4 到 12 位数字';

  @override
  String get settingsLockWrong => 'PIN 不对，请再试一次。';

  @override
  String get settingsLockRateLimited => '输错次数太多，请约 1 分钟后再试。';

  @override
  String get settingsLockUnlockedToast => '设置已解锁';

  @override
  String get settingsLockLockedToast => '设置已锁定';

  @override
  String get settingsLockSetTitle => '设置 PIN';

  @override
  String get settingsLockChangeTitle => '修改 PIN';

  @override
  String get settingsLockNewPin => '新 PIN';

  @override
  String get settingsLockConfirmPin => '再输入一次';

  @override
  String get settingsLockPinInvalid => 'PIN 需要是 4 到 12 位数字。';

  @override
  String get settingsLockPinMismatch => '两次输入的 PIN 不一致。';

  @override
  String get settingsLockPinSaved => 'PIN 已保存';

  @override
  String get settingsLockPinRemoved => 'PIN 已清除';

  @override
  String get settingsLockRemoveTitle => '清除 PIN？';

  @override
  String get settingsLockRemoveBody => '清除后，任何能打开这个 App 的人都可以修改这些设置。';

  @override
  String get settingsLockRemoveAction => '清除 PIN';

  @override
  String get settingsErrLocked => '设置已锁定，请先输入 PIN。';

  @override
  String get settingsErrManaged => '这一项由管理员设置，不能修改。';

  @override
  String get settingsErrInvalid => '输入的内容不合法，请检查后重试。';

  @override
  String get settingsErrNetwork => '暂时连不上服务器。';

  @override
  String get settingsErrOffline => '没有连接到服务器。';

  @override
  String get settingsErrGeneric => '没有成功，请稍后重试。';

  @override
  String get settingsAcceptTitle => '接受连接的方式';

  @override
  String get settingsAcceptFixedTitle => '固定密码直接连接，一次性密码需要确认';

  @override
  String get settingsAcceptFixedHint => '用固定密码的连接直接进入，适合无人值守。用一次性密码或不输密码的连接，需要你在这台手机上点允许。';

  @override
  String get settingsAcceptRecommended => '推荐';

  @override
  String get settingsAcceptPasswordTitle => '密码正确就直接连接';

  @override
  String get settingsAcceptPasswordHint => '固定密码和一次性密码都不需要确认。只在一次性密码只会发给可信的人时使用。';

  @override
  String get settingsAcceptAlwaysTitle => '每次都需要我确认';

  @override
  String get settingsAcceptAlwaysHint => '所有连接都要在这台手机上点允许，输对密码也一样。';

  @override
  String get settingsAcceptManaged => '由管理员要求';

  @override
  String get settingsHostSecTitle => '被控端安全';

  @override
  String get settingsFraudTitle => '防诈骗提醒';

  @override
  String get settingsFraudHint =>
      '有从没连过这台手机的新设备请求连接时，会显示防诈骗提醒，“允许”要等 5 秒才能点。24 小时内新设置或修改的固定密码，遇到新设备时也要你在本机确认。';

  @override
  String get settingsFraudNoteTitle => '防诈骗提醒';

  @override
  String get settingsFraudNoteFixed =>
      '不要把 ID 和这个密码告诉不认识的人。自称客服、警察、银行或平台工作人员，让你设置密码再报给他们的，几乎一定是诈骗。';

  @override
  String get settingsFraudNoteAccept =>
      '选了这一项，别人拿到密码就能直接进来，不再需要你确认。不要把密码报给不认识的人，自称客服、警察或银行要密码的几乎一定是诈骗。';

  @override
  String get settingsManagedBadge => '由管理员设置';

  @override
  String get settingsIdleTitle => '空闲自动断开';

  @override
  String get settingsIdleOff => '关闭';

  @override
  String settingsIdleMinutes(String minutes) {
    return '$minutes 分钟';
  }

  @override
  String get settingsIdleHint => '控制端连续这么久没有任何操作（键盘鼠标、剪贴板、文件、聊天等）就断开。只看画面也算空闲。';

  @override
  String get settingsIdleField => '分钟数（0 表示关闭）';

  @override
  String get settingsIdleInvalid => '请输入 0 到 1440 之间的整数。';

  @override
  String settingsIdleServer(String value) {
    return '服务器策略：$value';
  }

  @override
  String settingsIdleEffective(String value) {
    return '实际生效：$value';
  }

  @override
  String get settingsIdleEffectiveNote => '两边都设置时，取较短的时间。';

  @override
  String get settingsIdleNone => '未设置';

  @override
  String get settingsAllowTitle => 'IP 白名单';

  @override
  String get settingsAllowOff => '不限制';

  @override
  String settingsAllowCount(int count) {
    return '$count 条';
  }

  @override
  String get settingsAllowHint => '只有来源地址在名单里的控制端才能连接。留空表示不限制。';

  @override
  String get settingsAllowWarnTitle => '开启前请注意';

  @override
  String get settingsAllowWarn => '经反向代理的服务器可能拿不到真实来源地址，开启后连接会被拒绝。';

  @override
  String get settingsAllowField => 'IP 地址或网段';

  @override
  String get settingsAllowAdd => '添加';

  @override
  String get settingsAllowInvalid => '格式不对，应是 IP 地址或网段，例如 192.0.2.10 或 192.0.2.0/24。';

  @override
  String get settingsAllowDuplicate => '已经在名单里了。';

  @override
  String get settingsAllowFull => '名单已满（最多 256 条）。';

  @override
  String get settingsAllowEmpty => '名单是空的，所以不限制来源地址。';

  @override
  String settingsAllowRemove(String entry) {
    return '移除 $entry';
  }

  @override
  String get settingsAllowOnly => '只有这些地址可以连接：';

  @override
  String get settingsProxyTitle => '网络代理';

  @override
  String get settingsProxyOff => '关闭';

  @override
  String get settingsProxyKindNone => '关闭';

  @override
  String get settingsProxyKindSocks => 'SOCKS5';

  @override
  String get settingsProxyKindHttp => 'HTTP';

  @override
  String get settingsProxyNote => '开启后只经服务器中继，不直连，速度取决于服务器。';

  @override
  String get settingsProxyHost => '代理地址';

  @override
  String get settingsProxyPort => '端口';

  @override
  String get settingsProxyUser => '用户名（可选）';

  @override
  String get settingsProxyPassword => '密码';

  @override
  String get settingsProxyHostRequired => '请填写代理地址。';

  @override
  String get settingsProxyHostInvalid => '这个地址格式不对。';

  @override
  String get settingsProxyPortInvalid => '端口需要在 1 到 65535 之间。';

  @override
  String get settingsProxyLoginInvalid => '账号不被接受：有密码就要有用户名；HTTP 用户名不能含冒号；SOCKS5 的用户名和密码都要填。';

  @override
  String get settingsProxySaved => '代理已保存';

  @override
  String get settingsProxySavedNetwork => '代理已保存，但暂时连不上服务器，请检查代理地址、端口和账号。';

  @override
  String get settingsProxyInvalidArg => '代理设置不合法，请检查后重试。';

  @override
  String get settingsScale => '会话默认缩放方式';

  @override
  String get settingsScaleFit => '适应屏幕';

  @override
  String get settingsScaleOriginal => '原始大小';

  @override
  String get settingsScaleStretch => '拉伸填满';

  @override
  String get settingsScaleHint => '适应屏幕保持比例；原始大小按真实像素显示；拉伸填满会铺满屏幕。只对之后新开的会话生效，会话中仍可临时调整。';

  @override
  String get settingsShowCursor => '显示光标';

  @override
  String get settingsShowCursorHint => '在画面上显示光标。';

  @override
  String get settingsSwapButtons => '交换鼠标左右键';

  @override
  String get settingsSwapButtonsHint => '左键的操作会作为右键发送，右键反之。';

  @override
  String get settingsDeviceNameEdit => '重命名设备';

  @override
  String get settingsDeviceNameSheetTitle => '重命名这台设备';

  @override
  String get settingsDeviceNameHint => '别人会在他们的列表里看到这个名字，不会改变设备 ID。';

  @override
  String get settingsDeviceNameInvalid => '名称不能为空，最长 128 字节（约 40 个汉字）。';

  @override
  String get settingsDeviceNameSaved => '设备名称已修改';

  @override
  String get settingsThisPhone => '这台手机';

  @override
  String get settingsFraudManaged => '管理员已关闭';

  @override
  String inkClearedAll(String name) {
    return '$name 清空了全部笔迹';
  }

  @override
  String get voiceGroupActive => '语音进行中';

  @override
  String voiceGroupCount(int count) {
    return '$count 人';
  }

  @override
  String voiceGroupJoinHint(int count) {
    return '$count 人在语音中，点一下加入';
  }

  @override
  String get voiceGroupJoin => '加入语音';

  @override
  String get voiceGroupLeave => '退出语音';

  @override
  String voiceGroupPanelActive(int count) {
    return '语音进行中，$count 人';
  }

  @override
  String voiceGroupPanelMine(int count) {
    return '你在语音中，$count 人';
  }

  @override
  String get voiceGroupPanelJoining => '正在加入语音…';

  @override
  String get voiceGroupLocalOut => '本机未加入语音';

  @override
  String get voiceGroupTalking => '正在说话';

  @override
  String get voiceGroupInCall => '在语音中';

  @override
  String get voiceGroupMuted => '已静音';

  @override
  String get voiceGroupMutedByHost => '本机把你的麦克风静音了';

  @override
  String get voiceGroupUnmute => '取消静音';

  @override
  String get voiceGroupMute => '静音';

  @override
  String get wsEntryTitle => '窗口工作区';

  @override
  String get wsEntryHint => '一次用一个窗口，调成手机比例';

  @override
  String get wsExitTitle => '退出窗口工作区';

  @override
  String get wsExitHint => '回到整屏画面';

  @override
  String get wsModeLocked => '窗口工作区里固定使用触控板手势';

  @override
  String get wsEnterFailed => '无法进入窗口工作区，请重试';

  @override
  String get wsToolbarWindows => 'App 和窗口';

  @override
  String get wsBarPick => '选择窗口';

  @override
  String get wsBarOriginal => '按原尺寸显示';

  @override
  String wsBarSwitch(String title) {
    return '切换窗口，当前是 $title';
  }

  @override
  String get wsBarShot => '截图';

  @override
  String get wsBarLeave => '退出工作区';

  @override
  String get wsTargetGone => '这个窗口已经关闭了，请选择别的窗口';

  @override
  String get wsResizeFailed => '无法调整这个窗口的大小，按原尺寸显示';

  @override
  String get wsResizeNoInput => '没有键盘和鼠标权限，无法调整窗口大小，按原尺寸显示';

  @override
  String get wsFocusFailed => '没能在被控端把窗口置前，画面仍然可以查看';

  @override
  String get wsSwitcherTitle => 'App 和窗口';

  @override
  String get wsSearchHint => '搜索窗口和 App';

  @override
  String get wsSearchClear => '清除搜索';

  @override
  String get wsTabRunning => '运行中';

  @override
  String get wsTabAll => '全部 App';

  @override
  String get wsSectionWindows => '窗口';

  @override
  String get wsSectionApps => 'App';

  @override
  String wsWindowCount(int count) {
    return '$count 个窗口';
  }

  @override
  String get wsNoWindows => '没有打开的窗口';

  @override
  String get wsMinimized => '已最小化';

  @override
  String get wsCurrent => '当前';

  @override
  String get wsRunningTag => '运行中';

  @override
  String get wsUntitled => '无标题窗口';

  @override
  String get wsOtherApp => '其他';

  @override
  String get wsEmptyRunningTitle => '没有运行中的 App';

  @override
  String get wsEmptyRunningHint => '到「全部 App」里打开一个。';

  @override
  String get wsEmptyAllTitle => '没有可打开的 App';

  @override
  String get wsEmptyAllHint => '被控端没有提供可打开的 App 清单。';

  @override
  String wsEmptySearchTitle(String query) {
    return '没有找到「$query」';
  }

  @override
  String get wsEmptySearchHint => '可以试试名称、拼音全拼或拼音首字母。';

  @override
  String get wsLoadFailedTitle => '无法加载 App 和窗口清单';

  @override
  String get wsLoadFailedStale => '刷新失败，显示的是上一次的清单';

  @override
  String get wsViewOnlyNote => '当前没有键盘和鼠标权限：只能切换窗口，不能打开、新建、关闭或退出。';

  @override
  String wsActionOpen(String name) {
    return '打开 $name';
  }

  @override
  String get wsActionNewWindow => '新建窗口';

  @override
  String get wsActionNewWindowHint => '不是所有 App 都支持';

  @override
  String get wsActionCloseWindow => '关闭窗口';

  @override
  String wsActionQuitApp(String app) {
    return '退出 $app';
  }

  @override
  String wsActionMore(String name) {
    return '「$name」的更多操作';
  }

  @override
  String wsQuitTitle(String app) {
    return '退出 $app？';
  }

  @override
  String get wsQuitBody => 'App 可能会弹出是否保存的询问，需要在画面里处理。';

  @override
  String get wsQuitConfirm => '退出 App';

  @override
  String get wsFailUnsupported => '被控端不支持这个操作';

  @override
  String get wsFailNewWindow => '这个 App 不支持新建窗口（不是所有 App 都支持）';

  @override
  String get wsFailPermission => '权限不足：被控端没有允许键盘和鼠标';

  @override
  String get wsFailWindowGone => '这个窗口已经不存在了';

  @override
  String get wsFailAppGone => '找不到这个 App 了';

  @override
  String get wsFailSystem => '被控端的系统拒绝了这个操作，可能需要先在被控端授权';

  @override
  String get wsFailInvalid => '请求没有被接受，请刷新清单后重试';

  @override
  String get wsFailBusy => '被控端正忙，请稍后再试';

  @override
  String get wsFailConfirm => '这个操作需要先确认';

  @override
  String get wsFailUnavailable => '窗口工作区暂时不可用，请检查连接';

  @override
  String get wsFailTimeout => '被控端没有及时响应，请重试';

  @override
  String get wsFailClipboard => '被控端没有允许写入剪贴板';

  @override
  String get wsFailZoom => '这个 App 不支持从这里放大缩小';

  @override
  String get wsShotTitle => '截图';

  @override
  String get wsShotToPhone => '保存到手机相册';

  @override
  String get wsShotToPhoneHint => '这个窗口的原尺寸 PNG';

  @override
  String get wsShotToClipboard => '放进被控端剪贴板';

  @override
  String get wsShotToClipboardHint => '可以在被控端的任何 App 里粘贴';

  @override
  String get wsShotWorking => '正在截图…';

  @override
  String get wsShotSaved => '已保存到相册';

  @override
  String get wsShotCopied => '已放进被控端剪贴板';

  @override
  String get wsShotNoWindow => '请先选择一个窗口';

  @override
  String get wsShotFailed => '没能截到图';

  @override
  String get wsShotSaveFailed => '没能保存截图';

  @override
  String get wsShotNoSpace => '手机存储空间不足';

  @override
  String get wsShotDeniedTitle => '无法保存到相册';

  @override
  String get wsShotDeniedIos => 'KubeDesk 没有添加照片的权限。请打开系统「设置」，选择 KubeDesk，进入「照片」，允许添加照片，然后再试一次。';

  @override
  String get wsShotDeniedAndroid =>
      'KubeDesk 没有保存到相册的权限。请打开系统「设置」，进入「应用」，选择 KubeDesk，在「权限」里允许访问照片或存储，然后再试一次。';

  @override
  String get wsZoomIn => '放大';

  @override
  String get wsZoomOut => '缩小';

  @override
  String wsZoomLevel(String level) {
    return '放大级数 $level';
  }

  @override
  String get wsZoomRestore => '恢复原大小';

  @override
  String get wsVirtualFallback => '这台电脑的虚拟屏不可用，已改为直接调整窗口大小';
}
