import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Error codes of the account service that [KdErrorCode] does not name.
abstract final class AccountErrorCode {
  /// Wrong user name or password, or a wrong verification code.
  static const invalidCredentials = 'invalid_credentials';

  /// The password was right; the account needs a verification code too.
  static const totpRequired = 'totp_required';

  /// The account may not sign in to this server.
  static const forbidden = 'forbidden';

  /// The server address uses plain `http` outside a private network.
  static const insecureTransport = 'insecure_transport';

  /// An administrator account may not start two-step setup from this session: it did not come
  /// from an allowed network, and the server operator has not allowed it once.
  static const twoStepSetupUntrusted = 'two_step_setup_untrusted';
}

/// The account service of the running client, or null when it has none (the
/// account areas then stay hidden).
AccountService? accountServiceOrNull() {
  final client = KubeDeskClient.instance;
  return client is AccountService ? client as AccountService : null;
}

/// Whether [address] is a plain `http` server address.
bool isPlainHttp(String address) => address.trim().toLowerCase().startsWith('http://');

/// The platform named by an account device (`windows`, `macos`, ...).
DevicePlatform devicePlatformFromName(String name) {
  for (final platform in DevicePlatform.values) {
    if (platform.name == name.trim().toLowerCase()) return platform;
  }
  return DevicePlatform.unknown;
}

/// What to call [user]: the display name, or the user name without one.
String accountLabel(AccountUser user) =>
    user.displayName.trim().isEmpty ? user.username : user.displayName.trim();

/// Shows a short message on [messenger], which the caller took before it
/// started waiting: the message still appears when the widget that started the
/// action has gone away by then (the account area changes as the account does).
void showToastOn(ScaffoldMessengerState? messenger, String message) {
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
}

/// Words for a failed sign-in. [codeStep] is true while the verification code
/// is being checked, where `invalid_credentials` means a wrong code.
String signInErrorText(AppLocalizations l, KdError error, {required bool codeStep}) {
  switch (error.code) {
    case AccountErrorCode.invalidCredentials:
      return codeStep ? l.signInErrorCode : l.signInErrorCredentials;
    case KdErrorCode.network:
      return l.signInErrorNetwork;
    case AccountErrorCode.insecureTransport:
      return l.signInErrorInsecure;
    case AccountErrorCode.forbidden:
      return l.signInErrorForbidden;
    default:
      return l.signInErrorOther(error.code);
  }
}

/// Whether [user] should be told to turn on two-step verification: an administrator
/// without it cannot approve administrator sign-ins from outside the allowed networks.
bool needsTwoStepReminder(AccountUser user) => user.isAdmin && !user.totpEnabled;

/// Whether [user] turned two-step verification on during this session and so has to sign in
/// again: the session was opened without a code, and the server does not let such a session
/// approve administrator sign-ins from outside the allowed networks.
bool needsSignInAgain(AccountUser user) => user.isAdmin && user.totpEnabled && !user.adminTrusted;

/// A short name for the client behind a sign-in: "Chrome · macOS". Text that is not a browser
/// is shortened; an empty one gives an empty string.
String loginClientLabel(String? userAgent) {
  final ua = userAgent?.trim() ?? '';
  if (ua.isEmpty) return '';
  final app = RegExp(r'^KubeDesk(?: [A-Za-z]+)?/([\w.]+)(?: \(([^)]+)\))?').firstMatch(ua);
  if (app != null) {
    final system = app.group(2);
    return ['KubeDesk', app.group(1)!, if (system != null) '($system)'].join(' ');
  }
  final browser = ua.contains('Edg/')
      ? 'Edge'
      : ua.contains('OPR/')
      ? 'Opera'
      : ua.contains('Firefox/')
      ? 'Firefox'
      : ua.contains('Chrome/')
      ? 'Chrome'
      : RegExp(r'Version/[\d.]+.*Safari/').hasMatch(ua)
      ? 'Safari'
      : null;
  final system = RegExp(r'iPhone|iPad|iPod').hasMatch(ua)
      ? 'iOS'
      : ua.contains('Android')
      ? 'Android'
      : ua.contains('Windows')
      ? 'Windows'
      : RegExp(r'Mac OS X|Macintosh').hasMatch(ua)
      ? 'macOS'
      : RegExp(r'Linux|X11').hasMatch(ua)
      ? 'Linux'
      : null;
  if (browser != null) return system == null ? browser : '$browser · $system';
  return ua.length > 40 ? '${ua.substring(0, 39)}…' : ua;
}

/// The label of a sign-in result as the server names it (`success`, `failure`, ...).
String loginResultLabel(AppLocalizations l, String result) => switch (result) {
  'success' => l.loginResultSuccess,
  'failure' => l.loginResultFailure,
  'captcha_required' => l.loginResultCaptchaRequired,
  'login_locked' => l.loginResultLocked,
  'qr_approved' => l.loginResultQrApproved,
  'qr_denied' => l.loginResultQrDenied,
  'totp_failed' => l.loginResultTotpFailed,
  _ => result,
};

/// How a sign-in result is drawn: the colour family and the icon beside the word.
({KdTone tone, IconData icon}) loginResultStyle(String result) => switch (result) {
  'success' => (tone: KdTone.success, icon: Icons.check_rounded),
  'qr_approved' => (tone: KdTone.accent, icon: Icons.qr_code_scanner_rounded),
  'captcha_required' => (tone: KdTone.warning, icon: Icons.shield_outlined),
  'qr_denied' => (tone: KdTone.warning, icon: Icons.block_rounded),
  'login_locked' => (tone: KdTone.danger, icon: Icons.lock_clock_rounded),
  _ => (tone: KdTone.danger, icon: Icons.close_rounded),
};

/// The label of a sign-in method (`password`, `totp`, `qr`, `refresh`, `external`).
String loginMethodLabel(AppLocalizations l, String method) => switch (method) {
  'password' => l.loginMethodPassword,
  'totp' => l.loginMethodTotp,
  'qr' => l.loginMethodQr,
  'refresh' => l.loginMethodRefresh,
  'external' => l.loginMethodExternal,
  _ => method,
};

/// "45 seconds", or "2 min 05 s" once it is a minute or more.
String waitLabel(AppLocalizations l, int seconds) {
  final s = seconds < 1 ? 1 : seconds;
  if (s < 60) return l.signInWaitSeconds(s);
  return l.signInWaitMinutes(s ~/ 60, (s % 60).toString().padLeft(2, '0'));
}

/// A round badge with the first letter of the account's name.
class AccountAvatar extends StatelessWidget {
  const AccountAvatar({super.key, required this.user, this.size = 40});

  final AccountUser user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final label = accountLabel(user);
    final initial = label.isEmpty ? '?' : String.fromCharCode(label.runes.first).toUpperCase();
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
        child: Text(
          initial,
          style: Theme.of(context).textTheme.titleSmall!.copyWith(
            color: t.accent,
            fontWeight: FontWeight.w700,
            fontSize: size * 0.42,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// What to tell the user about the outcome of adding this phone to My devices:
/// the sentence, and whether trying again can help.
typedef ClaimNotice = ({String text, bool retry});

/// The notice for [result], or null when there is nothing to say (no attempt was made, or the
/// phone was in the account already). A phone has no background service, so every result that
/// is not a clear answer reads as a failed attempt that may work next time.
ClaimNotice? claimNoticeFor(AppLocalizations l, DeviceClaimResult? result) => switch (result) {
  null || DeviceClaimResult.alreadyOwned => null,
  DeviceClaimResult.added => (text: l.deviceClaimAdded, retry: false),
  DeviceClaimResult.ownedByAnotherAccount => (text: l.deviceClaimOwnedByAnother, retry: false),
  DeviceClaimResult.pending => (text: l.deviceClaimPending, retry: false),
  DeviceClaimResult.serviceUnavailable ||
  DeviceClaimResult.unsupported ||
  DeviceClaimResult.differentServer ||
  DeviceClaimResult.failed => (text: l.deviceClaimFailed, retry: true),
};

/// Shows how adding this phone to My devices went on [messenger], which the caller took before
/// it started waiting: [lead] (such as "Signed in as ...") and the notice for [result] as one
/// toast. Says nothing when both are empty. A result that can be tried again carries a retry
/// button that calls [retry].
void announceClaimResult(
  ScaffoldMessengerState? messenger,
  AppLocalizations l,
  DeviceClaimResult? result, {
  String? lead,
  VoidCallback? retry,
}) {
  final notice = claimNoticeFor(l, result);
  if (messenger == null || (lead == null && notice == null)) return;
  final canRetry = notice != null && notice.retry && retry != null;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text([?lead, ?notice?.text].join('\n')),
        duration: Duration(seconds: canRetry ? 6 : (notice == null ? 3 : 4)),
        persist: false,
        action: canRetry ? SnackBarAction(label: l.actionRetry, onPressed: retry) : null,
      ),
    );
}

/// Adds this phone again and tells the user the result, with a retry button again when that
/// can help.
Future<void> retryDeviceClaim(
  ScaffoldMessengerState? messenger,
  AppLocalizations l,
  AccountService account,
) async {
  DeviceClaimResult result;
  try {
    result = await account.claimThisDevice();
  } on KdError {
    result = DeviceClaimResult.failed;
  }
  announceClaimResult(
    messenger,
    l,
    result,
    retry: () => unawaited(retryDeviceClaim(messenger, l, account)),
  );
}
