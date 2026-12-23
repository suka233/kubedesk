// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get signInTitle => 'Sign in';

  @override
  String get signInAction => 'Sign in';

  @override
  String get signInBusy => 'Signing in…';

  @override
  String get signInServerLabel => 'Server';

  @override
  String get signInNoServerTitle => 'No server set';

  @override
  String get signInNoServerBody => 'Set a server in Settings before you sign in.';

  @override
  String get signInHttpNotice =>
      'This connection does not use https. Use it only on a local or private network.';

  @override
  String get signInUsername => 'User name';

  @override
  String get signInPassword => 'Password';

  @override
  String get signInCodeTitle => 'Two-step verification';

  @override
  String signInCodeBody(String username) {
    return 'Enter the 6-digit code from your authenticator app to finish signing in as $username.';
  }

  @override
  String get signInCodeLabel => 'Verification code';

  @override
  String get signInVerify => 'Verify';

  @override
  String get signInVerifying => 'Verifying…';

  @override
  String get signInErrorTitle => 'Couldn\'t sign in';

  @override
  String get signInErrorCredentials =>
      'The user name or password is wrong. Check them and try again.';

  @override
  String get signInErrorCode => 'That code is wrong or has expired. Enter the current code.';

  @override
  String get signInErrorNetwork => 'Can\'t reach the server. Check your network and try again.';

  @override
  String get signInErrorInsecure =>
      'This server uses http outside a local or private network, so signing in was refused. Use an https address in Settings.';

  @override
  String get signInErrorForbidden => 'This account isn\'t allowed to sign in on this server.';

  @override
  String signInErrorOther(String code) {
    return 'Sign-in failed ($code). Try again.';
  }

  @override
  String signInDone(String name) {
    return 'Signed in as $name';
  }

  @override
  String get accountSection => 'Account';

  @override
  String get accountRestoring => 'Restoring your account…';

  @override
  String get accountNotSignedIn => 'Not signed in';

  @override
  String get accountNotSignedInHint =>
      'Accounts are created by the server administrator. Sign in to see your devices and create guest links.';

  @override
  String get signInNoAccountNote =>
      'Don\'t have an account? KubeDesk servers don\'t offer self-service sign-up. Accounts are created by the server administrator. You can still connect with an ID and password without signing in.';

  @override
  String accountUsername(String username) {
    return '@$username';
  }

  @override
  String get accountAdmin => 'Administrator';

  @override
  String get accountTwoStep => 'Two-step verification';

  @override
  String get accountSignOut => 'Sign out';

  @override
  String get accountSignedOut => 'Signed out';

  @override
  String get accountSignOutFailed => 'Couldn\'t sign out. Check your network and try again.';

  @override
  String get accountMenuSettings => 'Account settings';

  @override
  String accountHeaderTooltip(String name) {
    return 'Account: $name';
  }

  @override
  String get myDevicesTitle => 'My devices';

  @override
  String get myDevicesSignedOutLead => 'You can connect by ID without signing in.';

  @override
  String get myDevicesSignedOutNote =>
      'Accounts are created by the server administrator. Sign in to sync your device list.';

  @override
  String get myDevicesLoading => 'Loading your devices…';

  @override
  String get myDevicesEmptyTitle => 'No devices yet';

  @override
  String get myDevicesEmptyBody => 'Devices that use this account show up here.';

  @override
  String get myDevicesErrorTitle => 'Couldn\'t load your devices';

  @override
  String get myDevicesErrorNetwork => 'Can\'t reach the server.';

  @override
  String get myDevicesErrorExpired => 'Your sign-in has expired. Sign in again.';

  @override
  String get myDevicesErrorOther => 'Something went wrong. Try again.';

  @override
  String get myDevicesOnline => 'Online';

  @override
  String get myDevicesOffline => 'Offline';

  @override
  String myDevicesLastSeen(String time) {
    return 'Last seen $time';
  }

  @override
  String myDevicesSubtitle(String id, String status) {
    return '$id · $status';
  }

  @override
  String get myDevicesThisDevice => 'This device';

  @override
  String myDevicesShowAll(int count) {
    return 'Show all $count devices';
  }

  @override
  String get myDevicesShowFewer => 'Show fewer';

  @override
  String get signInCaptchaLabel => 'Verification image';

  @override
  String get signInCaptchaHint => 'Not case sensitive.';

  @override
  String get signInCaptchaRefresh => 'Try another';

  @override
  String get signInCaptchaImageLabel => 'Verification image. Tap for a new one.';

  @override
  String get signInCaptchaLoadFailed => 'Couldn\'t load the image';

  @override
  String get signInCaptchaNeededTitle => 'Enter the verification image';

  @override
  String get signInCaptchaNeededBody =>
      'Several attempts failed. Enter the characters in the image to continue.';

  @override
  String get signInCaptchaWrongTitle => 'That wasn\'t right';

  @override
  String get signInCaptchaWrongBody => 'A new image is ready. Try again.';

  @override
  String get signInLockedTitle => 'Too many attempts';

  @override
  String signInLockedBody(String wait) {
    return 'Try again in $wait.';
  }

  @override
  String get signInLockedStatus => 'Signing in is paused for a while because of too many attempts.';

  @override
  String get signInLockEnded => 'The wait is over. You can try again.';

  @override
  String signInWaitSeconds(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n seconds',
      one: '1 second',
    );
    return '$_temp0';
  }

  @override
  String signInWaitMinutes(int minutes, String seconds) {
    return '$minutes min $seconds s';
  }

  @override
  String get recentLoginsTitle => 'Recent sign-ins';

  @override
  String get recentLoginsHint => 'The latest sign-ins to this account, newest first.';

  @override
  String get recentLoginsOpen => 'View';

  @override
  String get recentLoginsEmpty => 'No sign-ins recorded yet';

  @override
  String get recentLoginsFailed => 'Couldn\'t load the sign-in history';

  @override
  String get recentLoginsUnknownDevice => 'Unknown device';

  @override
  String get recentLoginsIpUnknown => 'IP unknown';

  @override
  String get loginResultSuccess => 'Success';

  @override
  String get loginResultFailure => 'Failed';

  @override
  String get loginResultCaptchaRequired => 'Image required';

  @override
  String get loginResultLocked => 'Cooldown';

  @override
  String get loginResultQrApproved => 'Scan approved';

  @override
  String get loginResultQrDenied => 'Scan declined';

  @override
  String get loginResultTotpFailed => 'Two-step failed';

  @override
  String get loginMethodPassword => 'Password';

  @override
  String get loginMethodTotp => 'Two-step code';

  @override
  String get loginMethodQr => 'Scan';

  @override
  String get loginMethodRefresh => 'Renewal';

  @override
  String get loginMethodExternal => 'Identity provider';

  @override
  String get twoStepTitle => 'Two-step verification';

  @override
  String get twoStepRowOff =>
      'Add a code from an authenticator app to your password when you sign in.';

  @override
  String get twoStepRowOn =>
      'On. Signing in needs your password and a code from your authenticator app.';

  @override
  String get twoStepEnableAction => 'Turn on';

  @override
  String get twoStepDisableAction => 'Turn off';

  @override
  String get twoStepOffTitle => 'Two-step verification is off';

  @override
  String get twoStepOffBody =>
      'Two-step verification must be on before your phone can approve admin sign-ins from outside your network.';

  @override
  String get twoStepOffAction => 'Turn on now';

  @override
  String get twoStepAgainTitle => 'Sign in again to finish';

  @override
  String get twoStepAgainBody =>
      'Sign out, then sign in with your password and a verification code. After that your phone can approve admin sign-ins from outside your network.';

  @override
  String get twoStepAgainAction => 'Sign in again now';

  @override
  String get twoStepSetupTitle => 'Turn on two-step verification';

  @override
  String get twoStepSetupPreparing => 'Getting a key from the server…';

  @override
  String get twoStepSetupFailedTitle => 'Couldn\'t start setup';

  @override
  String get twoStepStepAdd => 'Add it to your authenticator app';

  @override
  String get twoStepStepConfirm => 'Enter the code to confirm';

  @override
  String get twoStepKeyLabel => 'Setup key';

  @override
  String get twoStepKeyCopy => 'Copy key';

  @override
  String get twoStepKeyCopied => 'Key copied';

  @override
  String get twoStepQrLabel => 'QR code for your authenticator app';

  @override
  String get twoStepCodeHint => 'The 6-digit code your authenticator app shows right now.';

  @override
  String get twoStepConfirmAction => 'Confirm and turn on';

  @override
  String get twoStepConfirmBusy => 'Turning on…';

  @override
  String get twoStepNewKey => 'Get a new key';

  @override
  String get twoStepDoneTitle => 'Turned on';

  @override
  String get twoStepDoneAgainBody =>
      'Sign out and sign in again with “password + verification code”. Only then can your phone approve admin sign-ins from outside your network.';

  @override
  String get twoStepDonePlainBody =>
      'From now on, signing in needs your password and the 6-digit code from your authenticator app.';

  @override
  String get twoStepDoneLater => 'Later';

  @override
  String get twoStepDisableTitle => 'Turn off two-step verification';

  @override
  String get twoStepDisableBody =>
      'After this, signing in needs only your password, and your account is easier to break into.';

  @override
  String get twoStepDisableAdminTitle => 'Phone approval will stop';

  @override
  String get twoStepDisableAdminBody =>
      'As an administrator you will also no longer be able to approve admin sign-ins from outside your network with your phone.';

  @override
  String get twoStepDisableCodeHint =>
      'Enter the current code from your authenticator app to confirm.';

  @override
  String get twoStepDisableConfirm => 'Turn off';

  @override
  String get twoStepDisableBusy => 'Turning off…';

  @override
  String get twoStepDisabledToast => 'Two-step verification is off';

  @override
  String get twoStepErrorCodeTitle => 'That code didn\'t work';

  @override
  String get twoStepErrorCodeBody =>
      'Enter the current 6-digit code from your authenticator app. If it was just used to sign in or to turn this on, wait for the next one.';

  @override
  String get twoStepErrorExpiredTitle => 'The key has expired';

  @override
  String get twoStepErrorExpiredBody =>
      'A key works for 10 minutes. Get a new one and add it to your authenticator app again.';

  @override
  String get twoStepErrorRateTitle => 'Too many attempts';

  @override
  String get twoStepErrorRateBody => 'Wait a few minutes, then try again.';

  @override
  String get twoStepErrorAlreadyOnTitle => 'Already turned on';

  @override
  String get twoStepErrorAlreadyOnBody => 'Two-step verification is already on for this account.';

  @override
  String get twoStepErrorNotOnTitle => 'It isn\'t turned on';

  @override
  String get twoStepErrorNotOnBody => 'There is nothing to turn off.';

  @override
  String get twoStepErrorSignedOutTitle => 'You\'ve been signed out';

  @override
  String get twoStepErrorSignedOutBody => 'Sign in again, then try once more.';

  @override
  String get twoStepErrorNetworkTitle => 'Can\'t reach the server';

  @override
  String get twoStepErrorNetworkBody => 'Check your network connection and try again.';

  @override
  String get twoStepErrorUntrustedTitle => 'Not available from this network';

  @override
  String get twoStepErrorUntrustedBody =>
      'An administrator account has to turn on two-step verification from your home or office network, or ask your server administrator to allow it once.';

  @override
  String get twoStepErrorOtherTitle => 'Something went wrong';

  @override
  String twoStepErrorOtherBody(String code) {
    return 'Try again. ($code)';
  }

  @override
  String get twoStepPhoneHint =>
      'Is your authenticator app on this phone? Copy the key, open the app, choose “Enter a setup key” and paste it.';

  @override
  String get twoStepScanOther => 'Or scan this code from another device';

  @override
  String get addressBookTitle => 'Address books';

  @override
  String get addressBookLinkHint => 'Devices you saved to your account';

  @override
  String get addressBookLinkSignedOut => 'Sign in to use them';

  @override
  String get addressBookSignedOutTitle => 'Sign in to open your address books';

  @override
  String get addressBookSignedOutBody =>
      'Address books keep your devices under your account, so they are there on every phone and computer you sign in on.';

  @override
  String get addressBookLoading => 'Loading your address books…';

  @override
  String get addressBookLoadErrorTitle => 'Couldn\'t load the address books';

  @override
  String get addressBookNoBooksTitle => 'No address books yet';

  @override
  String get addressBookNoBooksBody => 'Make one to keep your devices together.';

  @override
  String get addressBookCreate => 'New address book';

  @override
  String get addressBookCreateAction => 'Create';

  @override
  String get addressBookSwitchTitle => 'Address books';

  @override
  String get addressBookSwitchTip => 'Choose address book';

  @override
  String addressBookCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count devices',
      one: '1 device',
      zero: 'No devices',
    );
    return '$_temp0';
  }

  @override
  String get addressBookDelete => 'Delete this address book';

  @override
  String addressBookDeleteTitle(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get addressBookDeleteBody =>
      'The devices in it are taken out of the book. The devices themselves are not affected.';

  @override
  String get addressBookEmptyTitle => 'This address book is empty';

  @override
  String get addressBookEmptyBody => 'Add devices you have connected to before.';

  @override
  String get addressBookAddRecent => 'Add from recent connections';

  @override
  String addressBookAliasTitle(String book) {
    return 'Alias in “$book”';
  }

  @override
  String get addressBookAliasHelper =>
      'The alias is saved in the address book, so it follows your account.';

  @override
  String get addressBookRemove => 'Remove from address book';

  @override
  String addressBookRemoveTitle(String name) {
    return 'Remove “$name”?';
  }

  @override
  String get addressBookRemoveBody =>
      'Only this entry is removed. The device and your recent connections are not affected.';

  @override
  String get addressBookRemoved => 'Removed from the address book';

  @override
  String get addressBookPickerTitle => 'Add from recent connections';

  @override
  String addressBookPickerSubtitle(String book) {
    return 'Adding to “$book”';
  }

  @override
  String get addressBookPickerNoRecent =>
      'No recent connections yet. Connect to a device first, then add it here.';

  @override
  String get addressBookPickerAllIn => 'Every recent device is already in this address book.';

  @override
  String get addressBookPickerAlready => 'Already added';

  @override
  String get addressBookPickerAdded => 'Added';

  @override
  String get addressBookPickerFailed => 'Couldn\'t add';

  @override
  String addressBookPickerAdd(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Add $count devices',
      one: 'Add 1 device',
      zero: 'Add',
    );
    return '$_temp0';
  }

  @override
  String addressBookPickerPartial(int added, int failed) {
    return 'Added $added, but $failed could not be added. Try again?';
  }

  @override
  String addressBookDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Added $count devices',
      one: 'Added 1 device',
    );
    return '$_temp0';
  }

  @override
  String get collabActionCancelRequest => 'Cancel request';

  @override
  String collabActionCancelRequestFor(String name) {
    return 'Cancel the request for control from $name';
  }

  @override
  String chatTitle(String name) {
    return 'Chat · $name';
  }

  @override
  String get chatEmptyTitle => 'No messages yet';

  @override
  String get chatEmptyBody => 'Messages sent here are only seen by the other side of this session.';

  @override
  String get chatComposerHint => 'Write a message…';

  @override
  String get chatSend => 'Send';

  @override
  String get chatToday => 'Today';

  @override
  String get chatYesterday => 'Yesterday';

  @override
  String get chatNewMessages => 'New messages';

  @override
  String get chatSendFailed => 'The message was not sent. Try again.';

  @override
  String get chatFromYou => 'You';

  @override
  String chatFromPeer(String name) {
    return '$name said';
  }

  @override
  String get chatCopyMessage => 'Copy message';

  @override
  String get collabYou => 'You';

  @override
  String get collabLocalName => 'This computer';

  @override
  String get collabUnnamed => 'Unnamed device';

  @override
  String get collabPlatformCli => 'Command line';

  @override
  String get collabAgentName => 'Agent';

  @override
  String collabStackLabel(int count) {
    return '$count people in this session. Show who is here.';
  }

  @override
  String collabStackMore(int count) {
    return '+$count';
  }

  @override
  String collabTitle(int count) {
    return 'Collaboration · $count people';
  }

  @override
  String get collabTitleName => 'Collaboration';

  @override
  String collabTitleCount(int count) {
    return '$count people';
  }

  @override
  String get collabListLabel => 'People in this session';

  @override
  String get collabRoleOperating => 'Operating';

  @override
  String get collabRoleLocked => 'Control locked';

  @override
  String get collabRoleViewing => 'Viewing';

  @override
  String get collabRoleLocal => 'At the computer';

  @override
  String get collabRoleAgent => 'Agent';

  @override
  String get collabRoleRequesting => 'Asking for control';

  @override
  String get collabRoleViewOnly => 'View only';

  @override
  String collabStatusOperating(String name) {
    return '$name is operating';
  }

  @override
  String collabStatusLocked(String name) {
    return '$name locked control';
  }

  @override
  String get collabStatusLocal => 'Someone at the computer is using it';

  @override
  String get collabStatusMine => 'You are operating';

  @override
  String get collabStatusMineLocked => 'You hold control';

  @override
  String get collabActionRequest => 'Request control';

  @override
  String get collabActionTake => 'Take control';

  @override
  String collabActionWaiting(String name) {
    return 'Waiting for $name to approve…';
  }

  @override
  String get collabActionGiveBack => 'Give back control';

  @override
  String get collabActionLock => 'Lock my control';

  @override
  String get collabActionUnlock => 'Unlock my control';

  @override
  String get collabActionAllow => 'Allow';

  @override
  String get collabActionDecline => 'Decline';

  @override
  String collabActionAllowFor(String name) {
    return 'Allow $name to take control';
  }

  @override
  String collabActionDeclineFor(String name) {
    return 'Decline $name\'s request';
  }

  @override
  String get collabHintMine =>
      'You are operating. Others can point, but cannot click until you hand over.';

  @override
  String get collabHintMineLocked => 'Control is locked. Others have to ask you first.';

  @override
  String get collabHintTakeOver => 'Once they stop, tap the screen to take over.';

  @override
  String collabHintLocked(String name) {
    return '$name locked control. Ask to take it over.';
  }

  @override
  String get collabHintIdle => 'Nobody is operating. Tap the screen to start.';

  @override
  String get collabHintLocal =>
      'Someone at the computer is using it. Your input resumes once they stop.';

  @override
  String get collabHintViewOnly => 'You can only view this computer.';

  @override
  String collabRequestTitle(String name) {
    return '$name wants control';
  }

  @override
  String collabBlockedOperating(String name) {
    return '$name is operating · tap again once they stop';
  }

  @override
  String get collabBlockedLocal =>
      'Someone at the computer is using it · input resumes when they stop';

  @override
  String collabBlockedLocked(String name) {
    return '$name locked control';
  }

  @override
  String collabRejected(String name) {
    return '$name declined your request';
  }

  @override
  String get collabFailed => 'That did not work. Please try again.';

  @override
  String collabJoinedOne(String a) {
    return '$a joined';
  }

  @override
  String collabJoinedTwo(String a, String b) {
    return '$a and $b joined';
  }

  @override
  String collabJoinedMany(String a, int count) {
    return '$count people joined, including $a';
  }

  @override
  String collabLeftOne(String a) {
    return '$a left';
  }

  @override
  String collabLeftTwo(String a, String b) {
    return '$a and $b left';
  }

  @override
  String collabLeftMany(String a, int count) {
    return '$count people left, including $a';
  }

  @override
  String collabSharedMatchWindow(String name) {
    return '$name matched the picture to a window';
  }

  @override
  String collabSharedVirtualDisplay(String name) {
    return '$name changed a virtual display';
  }

  @override
  String collabSharedSwitchDirection(String name) {
    return '$name swapped the control direction';
  }

  @override
  String collabSharedLockScreen(String name) {
    return '$name locked the screen';
  }

  @override
  String collabSharedLogout(String name) {
    return '$name signed out of the computer';
  }

  @override
  String collabSharedRestart(String name) {
    return '$name restarted the computer';
  }

  @override
  String collabSharedOther(String name) {
    return '$name changed the computer';
  }

  @override
  String collabElsewhere(String name, String display) {
    return '$name is on $display';
  }

  @override
  String collabDisplayNumber(int number) {
    return 'display $number';
  }

  @override
  String get collabSharedRestricted =>
      'While several people are connected, the person operating uses this.';

  @override
  String collabPowerOthers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'This will disconnect $count other people.',
      one: 'This will disconnect 1 other person.',
    );
    return '$_temp0';
  }

  @override
  String get collabHostTitle => 'People connected';

  @override
  String get collabHostStatusIdle => 'Nobody is operating';

  @override
  String get collabHostStatusLocalSelf => 'You are operating';

  @override
  String get collabHostTransfer => 'Hand over';

  @override
  String collabHostTransferFor(String name) {
    return 'Hand control over to $name';
  }

  @override
  String get collabHostReclaim => 'Take back';

  @override
  String collabHostReclaimFor(String name) {
    return 'Take control back from $name';
  }

  @override
  String get collabHostUnlock => 'Unlock';

  @override
  String collabHostUnlockFor(String name) {
    return 'Unlock $name\'s control';
  }

  @override
  String get collabHostNoInput => 'View only';

  @override
  String collabInUse(String name, String what) {
    return '$name is using: $what';
  }

  @override
  String collabInUseSomeone(String what) {
    return 'Someone else is using: $what';
  }

  @override
  String collabUseApps(int count, String apps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'remote apps',
      one: 'remote app',
    );
    return '$_temp0 $apps';
  }

  @override
  String get collabUseMatch => 'window size matching';

  @override
  String collabUsing(String what) {
    return 'Using $what';
  }

  @override
  String get collabInUseHint =>
      'Taking over disconnects them and puts this computer’s windows and displays back.';

  @override
  String get collabInUseNotAllowed =>
      'To take over, connect with the fixed password, or sign in to the account that owns this computer.';

  @override
  String get collabActionTakeOver => 'Take over';

  @override
  String collabActionTakeOverFrom(String name) {
    return 'Take over from $name';
  }

  @override
  String get collabActionUseTogether => 'Use together';

  @override
  String get collabActionDisconnect => 'Disconnect';

  @override
  String collabActionDisconnectFor(String name) {
    return 'Disconnect $name';
  }

  @override
  String collabDisconnectTitle(String name) {
    return 'Disconnect $name?';
  }

  @override
  String collabTakeOverTitle(String name) {
    return 'Take over from $name?';
  }

  @override
  String get collabDisconnectBody =>
      'They are disconnected right away and do not reconnect by themselves. If they use remote apps or window size matching, this computer’s windows and displays go back.';

  @override
  String sessionEndedByParticipant(String name) {
    return '$name is also controlling this computer and disconnected you.';
  }

  @override
  String get sessionEndedByParticipantHint =>
      'You can connect again if you still need this computer.';

  @override
  String hostEndByParticipant(String by, String name) {
    return '$by disconnected $name.';
  }

  @override
  String get appName => 'KubeDesk';

  @override
  String get actionCancel => 'Cancel';

  @override
  String get actionOk => 'OK';

  @override
  String get actionClose => 'Close';

  @override
  String get actionSave => 'Save';

  @override
  String get actionRetry => 'Retry';

  @override
  String get startupFailedTitle => 'Couldn\'t start';

  @override
  String get startupFailedBody =>
      'The app didn\'t finish starting. Try again; if it keeps failing, close and reopen the app.';

  @override
  String get actionContinue => 'Continue';

  @override
  String get actionBack => 'Back';

  @override
  String get actionDelete => 'Delete';

  @override
  String get actionRename => 'Rename';

  @override
  String get actionCopy => 'Copy';

  @override
  String get actionCopied => 'Copied';

  @override
  String get actionRefresh => 'Refresh';

  @override
  String get actionShow => 'Show';

  @override
  String get actionHide => 'Hide';

  @override
  String get actionDone => 'Done';

  @override
  String get actionDisconnect => 'Disconnect';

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
  String get platformWeb => 'Web';

  @override
  String get platformUnknown => 'Unknown system';

  @override
  String get permissionView => 'View screen';

  @override
  String get permissionInput => 'Keyboard and mouse';

  @override
  String get permissionClipboard => 'Clipboard';

  @override
  String get permissionFile => 'File transfer';

  @override
  String get permissionAudio => 'Audio';

  @override
  String get permissionVoice => 'Voice calls';

  @override
  String get permissionCamera => 'Camera';

  @override
  String get permissionTerminal => 'Terminal';

  @override
  String get permissionTunnel => 'Port forwarding';

  @override
  String get permissionRestart => 'Restart device';

  @override
  String get permissionAgent => 'Agent access';

  @override
  String get deviceUnnamed => 'Unnamed device';

  @override
  String deviceUnnamedPlatform(String platform) {
    return '$platform device';
  }

  @override
  String connectProgressTitle(String id) {
    return 'Connecting to $id';
  }

  @override
  String get connectStageConnecting => 'Contacting the server and the device…';

  @override
  String get connectStageAuthenticating => 'Verifying identity…';

  @override
  String get connectStageWaiting => 'Waiting for the other side to accept…';

  @override
  String get connectStageWaitingHint => 'Ask the person at that device to accept the connection.';

  @override
  String get connectOpenServerSettings => 'Open server settings';

  @override
  String get connectOfflineTitle => 'Device is offline';

  @override
  String connectOfflineBody(String id) {
    return '$id cannot be reached through the server right now.';
  }

  @override
  String get connectOfflineHint =>
      'Make sure it is powered on, awake and connected to the internet, then try again.';

  @override
  String get connectNotFoundTitle => 'Device not found';

  @override
  String connectNotFoundBody(String id) {
    return 'No device is registered with the ID $id.';
  }

  @override
  String get connectNotFoundHint =>
      'Check the ID for typos. IDs may contain letters, digits, hyphens and underscores.';

  @override
  String get connectWrongPasswordTitle => 'Password required';

  @override
  String get connectWrongPasswordRetryTitle => 'Wrong password';

  @override
  String connectWrongPasswordBody(String id) {
    return 'Enter the password of $id to continue.';
  }

  @override
  String get connectWrongPasswordHint => 'Use its one-time password or its fixed password.';

  @override
  String get connectPasswordLabel => 'Password';

  @override
  String get connectPasswordRejected => 'That password was not accepted. Check it and try again.';

  @override
  String get connectPasswordShow => 'Show password';

  @override
  String get connectPasswordHide => 'Hide password';

  @override
  String get connectRejectedTitle => 'Connection declined';

  @override
  String connectRejectedBody(String id) {
    return 'The person using $id declined the request.';
  }

  @override
  String get connectRejectedHint => 'Ask them to accept the request, then try again.';

  @override
  String get connectPendingApprovalTitle => 'This device is not approved yet';

  @override
  String get connectPendingApprovalBody =>
      'The server requires device approval, and this device cannot be connected to until it is approved.';

  @override
  String get connectPendingApprovalHint =>
      'Ask an administrator to approve it in the admin console, or switch device registration to open.';

  @override
  String get connectTimeoutTitle => 'No answer';

  @override
  String connectTimeoutBody(String id) {
    return '$id did not respond in time.';
  }

  @override
  String get connectTimeoutHint =>
      'Check that the device is awake and that someone is there to accept the connection, then retry.';

  @override
  String get connectPeerKeyChangedTitle => 'Device identity changed';

  @override
  String connectPeerKeyChangedBody(String id) {
    return 'The security key of $id is different from the one you connected to before. The device may have been reinstalled, or someone may be pretending to be it.';
  }

  @override
  String get connectPeerKeyChangedHint =>
      'Verify the new identity with the device owner through another channel, such as a phone call, before you connect.';

  @override
  String get connectPeerKeyChangedConfirm =>
      'I verified the new identity through a trusted channel';

  @override
  String get connectPeerKeyChangedAnyway => 'Connect anyway';

  @override
  String get connectServerKeyTitle => 'Server identity does not match';

  @override
  String get connectServerKeyBody =>
      'The server presented a key that differs from the one you trusted. Continuing could expose your connection to an impostor.';

  @override
  String get connectServerKeyHint =>
      'Do not continue. Check the server address in the settings and ask your administrator whether the key was changed.';

  @override
  String get connectRateLimitedTitle => 'Too many attempts';

  @override
  String connectRateLimitedBody(String id) {
    return 'The server is limiting connection attempts to $id.';
  }

  @override
  String get connectRateLimitedHint =>
      'Please wait a while before trying again. If this keeps happening, contact the server administrator.';

  @override
  String get connectBlockedTitle => 'Disabled by the server';

  @override
  String connectBlockedBody(String id) {
    return 'This device, its network or the other device ($id) has been disabled by the server, so the connection can\'t be made.';
  }

  @override
  String get connectBlockedHint => 'If you have questions, contact the server administrator.';

  @override
  String get connectNetworkTitle => 'Network problem';

  @override
  String connectNetworkBody(String id) {
    return 'The connection to the server or to $id was interrupted.';
  }

  @override
  String get connectNetworkHint =>
      'Check your internet connection and the server address, then retry.';

  @override
  String get connectGuestLabel => 'guest link';

  @override
  String get connectGuestUnavailableBody => 'This guest link is invalid, expired or already used.';

  @override
  String get connectGuestUnavailableHint => 'Ask the other side to send a new guest link.';

  @override
  String get connectUnknownTitle => 'Could not connect';

  @override
  String connectUnknownBody(String code) {
    return 'Something unexpected happened (code: $code).';
  }

  @override
  String get connectUnknownHint =>
      'Try again. If it keeps happening, check the server address in the settings.';

  @override
  String get connectSwitchToPassword => 'Use a password instead';

  @override
  String get connectRememberPassword => 'Remember this device\'s password';

  @override
  String get connectRememberPasswordHint =>
      'Only a fixed password is remembered, and it stays on this device.';

  @override
  String connectPasswordRemembered(String name) {
    return 'Remembered the password of $name';
  }

  @override
  String get connectSavedPasswordRejected =>
      'The saved password no longer works. Asking the other side to confirm instead.';

  @override
  String get connectSavedPasswordRejectedAsk =>
      'The saved password no longer works. Enter the password again to continue.';

  @override
  String get forgetPasswordAction => 'Forget password';

  @override
  String forgetPasswordTitle(String name) {
    return 'Forget the saved password of $name?';
  }

  @override
  String get forgetPasswordBody =>
      'Next time you will have to enter the password again or ask the other side to confirm.';

  @override
  String get forgetPasswordDone => 'Password forgotten';

  @override
  String get forgetPasswordFailed => 'Could not forget the password. Try again.';

  @override
  String get connectLinuxWaylandSignInTitle => 'The sign-in screen can’t be controlled';

  @override
  String get connectLinuxWaylandSignInBody =>
      'The other computer is at the Wayland sign-in screen, which can’t be controlled remotely right now.';

  @override
  String get connectLinuxWaylandSignInHint =>
      'Sign in on that computer and try again. Or ask its administrator to turn on “Screen capture at sign-in and lock screens” in KubeDesk settings.';

  @override
  String get connectLinuxTextConsoleTitle => 'The computer is at a text console';

  @override
  String get connectLinuxTextConsoleBody =>
      'The other computer is on a text console (TTY), not a graphical desktop.';

  @override
  String get connectLinuxTextConsoleHint =>
      'Switch it back to the graphical desktop, then try again.';

  @override
  String get connectLinuxNoGraphicalSessionTitle => 'There is no desktop to control';

  @override
  String get connectLinuxNoGraphicalSessionBody =>
      'The other computer has no graphical desktop available.';

  @override
  String get connectLinuxNoGraphicalSessionHint =>
      'Sign in to a desktop on that computer, then try again.';

  @override
  String get connectLinuxDesktopHelperPendingTitle => 'The desktop is getting ready';

  @override
  String get connectLinuxDesktopHelperPendingBody =>
      'The desktop of the other computer is still getting ready and can’t be controlled yet.';

  @override
  String get connectLinuxDesktopHelperPendingHint => 'Wait a moment, then try again.';

  @override
  String get connectLinuxConfirmationUnavailableTitle => 'No one can confirm this connection';

  @override
  String get connectLinuxConfirmationUnavailableBody =>
      'The other computer is locked or at the sign-in screen, so nobody there can confirm this connection.';

  @override
  String get connectLinuxConfirmationUnavailableHint =>
      'Connect with its fixed password instead, or ask them to unlock the computer, then try again.';

  @override
  String targetsCandCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count matching devices',
      one: '1 matching device',
    );
    return '$_temp0';
  }

  @override
  String get targetsCandPick => 'Several devices match. Tap the one you mean.';

  @override
  String get targetsCandPickOne => 'Not an exact match. Tap the device you mean.';

  @override
  String get targetsCandList => 'Matching devices';

  @override
  String get targetsCandSourceId => 'ID';

  @override
  String get targetsCandSourceAlias => 'Alias';

  @override
  String get targetsCandSourceAddressBook => 'Address book';

  @override
  String get targetsCandSourceMyDevice => 'My device';

  @override
  String get targetsCandSourceRecent => 'Recent';

  @override
  String get targetsCandNone => 'No matches. Tap Connect to use it as an ID.';

  @override
  String get targetsCandNoneName => 'No matching device.';

  @override
  String targetsCandNotFound(String name) {
    return 'No device named “$name”. Check the name, or enter the device ID.';
  }

  @override
  String get targetsRecentPinned => 'Pinned';

  @override
  String get targetsActionAlias => 'Set alias…';

  @override
  String get targetsActionAliasEdit => 'Edit alias…';

  @override
  String get targetsActionPin => 'Pin to top';

  @override
  String get targetsActionUnpin => 'Unpin';

  @override
  String get targetsActionAddBook => 'Add to address book…';

  @override
  String targetsPinned(String name) {
    return '“$name” pinned to the top';
  }

  @override
  String targetsUnpinned(String name) {
    return '“$name” unpinned';
  }

  @override
  String get targetsPinFailed => 'Couldn\'t change the pin. Try again.';

  @override
  String get targetsAliasTitle => 'Alias';

  @override
  String get targetsAliasLabel => 'Alias';

  @override
  String get targetsAliasHint => 'For example: Dad\'s laptop';

  @override
  String targetsAliasHelper(String name) {
    return 'Device name: $name. Only you see the alias, and it stays on this phone.';
  }

  @override
  String get targetsAliasRemove => 'Remove alias';

  @override
  String get targetsAliasSaved => 'Alias saved';

  @override
  String get targetsAliasRemoved => 'Alias removed';

  @override
  String get targetsAliasFailed => 'Couldn\'t save the alias. Try again.';

  @override
  String get targetsBookTitle => 'Add to address book';

  @override
  String get targetsBookPick => 'Which address book?';

  @override
  String get targetsBookAlias => 'Alias in the address book';

  @override
  String get targetsBookAliasHint => 'Optional';

  @override
  String get targetsBookAlreadyAdded => 'Already in this book';

  @override
  String get targetsBookAdd => 'Add';

  @override
  String targetsBookAdded(String book) {
    return 'Added to “$book”';
  }

  @override
  String get targetsBookNone =>
      'You don\'t have an address book yet. Create one to save this device.';

  @override
  String get targetsBookNameLabel => 'Address book name';

  @override
  String get targetsBookNameDefault => 'Favorites';

  @override
  String get targetsBookCreate => 'Create and add';

  @override
  String get targetsBookLoadFailed => 'Couldn\'t load your address books.';

  @override
  String get targetsBookErrNetwork =>
      'Couldn\'t reach the server. Check the connection and try again.';

  @override
  String get targetsBookErrExists => 'This device is already in that address book.';

  @override
  String get targetsBookErrSignedOut => 'You\'ve been signed out. Sign in again and retry.';

  @override
  String get targetsBookErrForbidden => 'You can\'t change that address book.';

  @override
  String get targetsBookErrOther => 'Couldn\'t add the device. Try again.';

  @override
  String get targetsBookSignInTitle => 'Sign in to use address books';

  @override
  String get targetsBookSignInBody =>
      'Address books belong to your account, so you need to sign in first. Your recent connections stay on this phone.';

  @override
  String get targetsBookSignInAction => 'Sign in';

  @override
  String get targetsBookNotNow => 'Not now';

  @override
  String get deviceClaimAction => 'Add this phone to My devices';

  @override
  String get deviceClaimAdded => 'This phone is now in My devices.';

  @override
  String get deviceClaimOwnedByAnother =>
      'This phone belongs to another account. Ask an administrator.';

  @override
  String get deviceClaimPending =>
      'Can\'t reach the server. It will be added when the connection is back.';

  @override
  String get deviceClaimFailed => 'Couldn\'t add this phone to My devices.';

  @override
  String get myDevicesRemove => 'Remove from My devices';

  @override
  String get myDevicesRemoveConfirm => 'Remove';

  @override
  String myDevicesRemoveTitle(String name) {
    return 'Remove “$name” from My devices?';
  }

  @override
  String get myDevicesRemoveBody =>
      'Removing it from My devices doesn\'t delete the device or disconnect it. It just stops showing in your list. Sign in on that device again, or add it manually, to bring it back.';

  @override
  String get myDevicesRemoved => 'Removed from My devices';

  @override
  String get myDevicesRemoveFailed => 'Couldn\'t remove it. Try again.';

  @override
  String get myDevicesControlOnly => 'Can only control other devices';

  @override
  String filesPageTitle(String name) {
    return 'Files · $name';
  }

  @override
  String get filesTabLocal => 'This phone';

  @override
  String get filesTabRemote => 'Remote';

  @override
  String get filesRefresh => 'Refresh';

  @override
  String get filesNewFolder => 'New folder';

  @override
  String get filesRename => 'Rename';

  @override
  String get filesDelete => 'Delete';

  @override
  String get filesSelectAll => 'Select all';

  @override
  String get filesCancelSelection => 'Cancel selection';

  @override
  String get filesPathBar => 'Current folder';

  @override
  String filesItemsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
      zero: 'Empty',
    );
    return '$_temp0';
  }

  @override
  String filesSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String get filesEmptyFolder => 'This folder is empty';

  @override
  String get filesEmptyFolderHint => 'Pull down to refresh.';

  @override
  String get filesLoading => 'Loading…';

  @override
  String get filesErrorTitleNotFound => 'Folder not found';

  @override
  String get filesErrorBodyNotFound => 'It may have been moved or deleted.';

  @override
  String get filesErrorTitleConnection => 'Connection problem';

  @override
  String get filesErrorBodyConnection => 'Check the connection to the remote device and try again.';

  @override
  String get filesErrorTitleGeneric => 'Can\'t open this folder';

  @override
  String get filesErrorBodyGeneric => 'Something went wrong while reading the folder.';

  @override
  String get filesGoUp => 'Up one level';

  @override
  String get filesUpload => 'Upload';

  @override
  String get filesUploadHere => 'Upload to the remote folder';

  @override
  String get filesDownload => 'Download';

  @override
  String get filesDownloadHere => 'Download to this phone';

  @override
  String get filesNewFolderTitle => 'New folder';

  @override
  String get filesNewFolderDefault => 'New folder';

  @override
  String get filesNewFolderCreate => 'Create';

  @override
  String get filesNameLabel => 'Name';

  @override
  String get filesRenameTitle => 'Rename';

  @override
  String get filesNameInvalid => 'Enter a name without slashes.';

  @override
  String get filesNameExists => 'An item with this name already exists.';

  @override
  String filesDeleteTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Delete $count items?',
      one: 'Delete 1 item?',
    );
    return '$_temp0';
  }

  @override
  String get filesDeleteBody =>
      'The selected items will be permanently deleted on the remote device. This can\'t be undone.';

  @override
  String get filesOpFailed => 'That didn\'t work. Check the connection and try again.';

  @override
  String get filesDetailsKindFolder => 'Folder';

  @override
  String get filesDetailsKindFile => 'File';

  @override
  String get filesDetailsKind => 'Type';

  @override
  String get filesDetailsSize => 'Size';

  @override
  String get filesDetailsModified => 'Modified';

  @override
  String get filesDetailsPath => 'Location';

  @override
  String get filesDetailsCopyPath => 'Copy path';

  @override
  String get filesTransfers => 'Transfers';

  @override
  String get filesTransfersOpen => 'Show transfers';

  @override
  String get filesTransfersEmpty => 'No transfers yet';

  @override
  String get filesTransfersEmptyHint => 'Select items and tap Upload or Download.';

  @override
  String get filesClearFinished => 'Clear finished';

  @override
  String filesStripActive(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transfers running',
      one: '1 transfer running',
    );
    return '$_temp0';
  }

  @override
  String get filesStripPaused => 'Transfers paused';

  @override
  String get filesStripConflict => 'A transfer needs a decision';

  @override
  String filesStripFailed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transfers failed',
      one: '1 transfer failed',
    );
    return '$_temp0';
  }

  @override
  String get filesStripDone => 'All transfers finished';

  @override
  String filesJobTo(String path) {
    return 'to $path';
  }

  @override
  String filesJobProgress(String done, String total) {
    return '$done of $total';
  }

  @override
  String filesJobEta(String time) {
    return '$time left';
  }

  @override
  String filesDurationS(int s) {
    return '$s s';
  }

  @override
  String filesDurationMS(int m, int s) {
    return '$m min $s s';
  }

  @override
  String filesDurationHM(int h, int m) {
    return '$h h $m min';
  }

  @override
  String get filesStateQueued => 'Queued';

  @override
  String get filesStateRunning => 'Transferring';

  @override
  String get filesStatePaused => 'Paused';

  @override
  String get filesStateDone => 'Done';

  @override
  String get filesStateFailed => 'Failed';

  @override
  String get filesStateConflict => 'Needs a decision';

  @override
  String get filesJobUploading => 'Upload';

  @override
  String get filesJobDownloading => 'Download';

  @override
  String get filesPause => 'Pause';

  @override
  String get filesResume => 'Resume';

  @override
  String get filesCancelJob => 'Cancel transfer';

  @override
  String get filesResolve => 'Resolve';

  @override
  String get filesJobErrorNotFound => 'The file or folder was not found.';

  @override
  String get filesJobErrorConnection => 'The connection was lost.';

  @override
  String get filesJobErrorCancelled => 'The transfer was cancelled.';

  @override
  String get filesJobErrorGeneric => 'The transfer could not be completed.';

  @override
  String get filesConflictTitle => 'File already exists';

  @override
  String filesConflictBody(String name) {
    return '“$name” already exists in the destination folder.';
  }

  @override
  String get filesConflictExisting => 'Existing file';

  @override
  String get filesConflictIncoming => 'Incoming file';

  @override
  String get filesConflictNewer => 'Newer';

  @override
  String get filesConflictOverwrite => 'Replace';

  @override
  String get filesConflictSkip => 'Skip';

  @override
  String get filesConflictKeepBoth => 'Keep both';

  @override
  String get filesConflictHint => '“Keep both” saves the incoming file under a new name.';

  @override
  String get filesConflictApplyAll => 'Apply to all remaining conflicts';

  @override
  String get followTitle => 'Follow the operator';

  @override
  String followFollowing(String name) {
    return 'Following $name';
  }

  @override
  String get followFollowingLocal => 'Following this computer';

  @override
  String get followNobody => 'The view stays put while no one is operating';

  @override
  String get followMine => 'You are operating, so you are not following anyone';

  @override
  String get followPaused => 'Paused because you moved the view yourself';

  @override
  String get followOff => 'With this off, the view never switches by itself';

  @override
  String get followResume => 'Resume';

  @override
  String followSwitched(String name, int number) {
    return 'Following $name to display $number';
  }

  @override
  String followPausedPill(String name) {
    return 'Paused following $name';
  }

  @override
  String get followResumeAction => 'Resume following';

  @override
  String get chatGroupTitleName => 'Group chat';

  @override
  String chatGroupTitleCount(int count) {
    return '$count people';
  }

  @override
  String chatGroupTitle(int count) {
    return 'Group chat, $count people';
  }

  @override
  String get chatGroupBeforeJoin => 'Messages from before you joined are not shown';

  @override
  String get chatGroupEmptyBody => 'Messages here go to everyone connected to this computer';

  @override
  String get chatTagLocal => 'This computer';

  @override
  String get chatTagAgent => 'Agent';

  @override
  String get chatRateLimited => 'Sending too fast. Try again in a moment.';

  @override
  String chatUnreadCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count unread messages',
      one: '1 unread message',
    );
    return '$_temp0';
  }

  @override
  String chatPreviewReading(String name, String text) {
    return '$name: $text';
  }

  @override
  String get chatPreviewOpenHint => 'Open the chat';

  @override
  String get homeServerOnline => 'Server connected';

  @override
  String get homeServerConnecting => 'Reconnecting…';

  @override
  String get homeServerOffline => 'Not connected';

  @override
  String get homeServerNotSet => 'No server set';

  @override
  String get homeServerError => 'Can\'t reach the server';

  @override
  String get homeServerSettings => 'Server settings';

  @override
  String get homeYourId => 'Your ID';

  @override
  String get homeIdCopy => 'Copy ID';

  @override
  String get homeIdCopied => 'ID copied';

  @override
  String get homeIdMissing => 'Not registered';

  @override
  String get homeIdRegistering => 'Registering…';

  @override
  String get homeOtpLabel => 'One-time password';

  @override
  String get homeOtpShow => 'Show password';

  @override
  String get homeOtpHide => 'Hide password';

  @override
  String get homeOtpRefresh => 'Generate a new password';

  @override
  String get homeOtpCopy => 'Copy password';

  @override
  String get homeOtpCopied => 'Password copied';

  @override
  String get homeConnectTitle => 'Connect to a remote device';

  @override
  String get homeConnectHint => 'Remote ID';

  @override
  String get homeConnectButton => 'Connect';

  @override
  String get homeConnectClear => 'Clear';

  @override
  String get homeOptionViewOnly => 'View only';

  @override
  String get homeOptionViewOnlyTip => 'Watch the screen without sending keyboard or mouse input.';

  @override
  String get homeOptionPath => 'Route';

  @override
  String get homePathAuto => 'Auto';

  @override
  String get homePathDirect => 'Direct';

  @override
  String get homePathRelay => 'Relay';

  @override
  String get homePathTip =>
      'Auto picks the best route and upgrades it when possible. Direct only tries a peer-to-peer link. Relay always goes through the server.';

  @override
  String get homeRecentTitle => 'Recent connections';

  @override
  String get homeRecentEmptyTitle => 'No recent connections';

  @override
  String get homeRecentEmptyBody => 'Devices you connect to will appear here.';

  @override
  String get homeRecentConnect => 'Connect';

  @override
  String get homeRecentConnectViewOnly => 'Connect (view only)';

  @override
  String get homeRecentFill => 'Use this ID';

  @override
  String get homeRecentRemove => 'Remove from list';

  @override
  String get homeRecentMore => 'More actions';

  @override
  String get homeRecentOnline => 'Online';

  @override
  String get homeRecentOffline => 'Offline';

  @override
  String get homeTimeNow => 'Just now';

  @override
  String homeTimeMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count minutes ago',
      one: '1 minute ago',
    );
    return '$_temp0';
  }

  @override
  String homeTimeHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hours ago',
      one: '1 hour ago',
    );
    return '$_temp0';
  }

  @override
  String get homeTimeYesterday => 'Yesterday';

  @override
  String homeTimeDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days ago',
      one: '1 day ago',
    );
    return '$_temp0';
  }

  @override
  String get homeSettingsTooltip => 'Settings';

  @override
  String get homeThisDevice => 'This device';

  @override
  String get homeConnectSubtitle => 'Enter the ID shown on the other device, or scan its QR code.';

  @override
  String get homeConnectPaste => 'Paste ID';

  @override
  String get homeScanButton => 'Scan QR code';

  @override
  String get homeScanTooltip => 'Scan a QR code';

  @override
  String get homeOptionsToggle => 'Connection options';

  @override
  String get homeIdMissingHint => 'Connect to a server to get an ID for this phone.';

  @override
  String get homeOtpHelp =>
      'Give it to the person who connects to this phone. Refresh it to invalidate the old one.';

  @override
  String get homeHostEntryTitle => 'Let others control this phone';

  @override
  String get homeHostEntrySubtitle => 'Share the screen with a connection code';

  @override
  String get homeExperimental => 'Experimental';

  @override
  String homeRecentSubtitle(String id, String time) {
    return '$id · $time';
  }

  @override
  String homeServerStatusSemantics(String status) {
    return 'Server status: $status. Opens the server settings.';
  }

  @override
  String get serverErrorShow => 'Show details';

  @override
  String get serverErrorHide => 'Hide details';

  @override
  String get hostEntryTitle => 'Share this phone';

  @override
  String get hostExperimental => 'Experimental';

  @override
  String get hostIntroTitle => 'Let others control this phone';

  @override
  String get hostIntroBody =>
      'Share your screen and allow taps, swipes and text in focused fields. This experimental mode stops when sharing ends or the screen rotates.';

  @override
  String get hostStepsTitle => 'Permissions';

  @override
  String get hostScreenTitle => 'Screen capture';

  @override
  String get hostScreenWhy =>
      'Lets the other person see this screen. Android asks for your consent every time sharing starts and shows a recording indicator while it runs.';

  @override
  String get hostAccessibilityTitle => 'Accessibility service';

  @override
  String get hostAccessibilityWhy =>
      'Lets the other person tap and type on this phone. Nothing is installed, and you can turn it off at any time in the system accessibility settings.';

  @override
  String get hostGranted => 'Granted';

  @override
  String get hostMissing => 'Not granted';

  @override
  String get hostAuthorise => 'Authorise';

  @override
  String get hostOpenSettings => 'Open settings';

  @override
  String get hostRecheck => 'Check again';

  @override
  String get hostChecking => 'Checking…';

  @override
  String get hostPrivacyTitle => 'What the other person can see';

  @override
  String get hostPrivacyBody =>
      'While sharing, the other person sees everything on this screen, including notifications, and can tap and type. You can stop at any time, from the notification or from this page.';

  @override
  String get hostPhoneTitle => 'This phone';

  @override
  String get hostPhoneId => 'Device ID';

  @override
  String get hostPhoneIdMissing => 'Not registered yet';

  @override
  String get hostPhoneOtp => 'One-time password';

  @override
  String get hostQrTitle => 'Connection code';

  @override
  String get hostQrBody =>
      'Another device scans this code to connect without typing the ID and password. The code is short-lived; refresh it if a scan fails.';

  @override
  String get hostQrLoading => 'Creating the code…';

  @override
  String get hostQrError => 'Could not create the code';

  @override
  String get hostQrRefresh => 'Refresh code';

  @override
  String get hostQrSemantics => 'QR code for connecting to this phone';

  @override
  String get hostStart => 'Start sharing';

  @override
  String get hostStartBlocked => 'Grant both permissions above to start sharing.';

  @override
  String get hostNotReadyTitle => 'Sharing is not available yet';

  @override
  String get hostNotReadyBody =>
      'Screen sharing and remote input are delivered by the native module, which is not part of this build. Nothing was started.';

  @override
  String get hostUnsupportedTitle => 'This device cannot be controlled';

  @override
  String get hostUnsupportedBody =>
      'iPhone and iPad can control other devices but cannot be controlled.';

  @override
  String get hostStop => 'Stop sharing';

  @override
  String get hostWorking => 'Updating sharing…';

  @override
  String get hostActiveTitle => 'Screen sharing is active';

  @override
  String get hostActiveBody =>
      'Only approved connections can view and control this phone. Stop sharing here or from the notification.';

  @override
  String get hostErrorTitle => 'Could not update screen sharing';

  @override
  String get hostErrorBody => 'Check the permissions and server connection, then try again.';

  @override
  String hostApprovalHeadline(String name) {
    return '$name wants to control this phone';
  }

  @override
  String get hostFieldId => 'ID';

  @override
  String get hostFieldFingerprint => 'Fingerprint';

  @override
  String get hostSasLabel => 'Security code';

  @override
  String get hostSasHint =>
      'Check that the other person sees the same code. If it differs, reject the request.';

  @override
  String get hostApprovalPermissions => 'Permissions to grant';

  @override
  String get hostPermissionLocked => 'Required for every connection';

  @override
  String hostCountdown(int seconds) {
    return 'Auto-rejects in $seconds s';
  }

  @override
  String get hostReject => 'Reject';

  @override
  String get hostAllow => 'Allow';

  @override
  String hostAllowLocked(int seconds) {
    return 'Allow ($seconds)';
  }

  @override
  String get hostScamTitle => 'Scam warning';

  @override
  String get hostScamBody =>
      'This device has never connected to your phone before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Reject.';

  @override
  String hostEndIdle(String name) {
    return '$name had no activity for a long time and was disconnected automatically.';
  }

  @override
  String hostEndIdleMinutes(String name, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return '$name had no activity for $_temp0 and was disconnected automatically.';
  }

  @override
  String hostEndPolicy(String name) {
    return '$name was disconnected by an administrator policy.';
  }

  @override
  String hostEndEndedHere(String name) {
    return 'You disconnected $name.';
  }

  @override
  String hostEndShutdown(String name) {
    return '$name was disconnected because KubeDesk closed.';
  }

  @override
  String hostEndControllerLeft(String name) {
    return '$name ended the connection.';
  }

  @override
  String hostEndNetwork(String name) {
    return 'The connection to $name dropped (network problem).';
  }

  @override
  String hostEndProtocol(String name) {
    return 'The connection with $name ended because of a protocol error.';
  }

  @override
  String hostEndAuth(String name) {
    return 'The connection with $name ended because authentication failed.';
  }

  @override
  String hostEndPermission(String name) {
    return 'The connection with $name ended because a permission was denied.';
  }

  @override
  String hostEndInternal(String name) {
    return 'The connection with $name ended because of an internal error.';
  }

  @override
  String hostEndOther(String name) {
    return 'The connection with $name has ended.';
  }

  @override
  String get hostEndDismiss => 'Dismiss';

  @override
  String get hostRejectIp => 'A connection was refused: it is not on the IP allowlist.';

  @override
  String hostRejectIpFrom(String address) {
    return 'A connection from $address was refused: it is not on the IP allowlist.';
  }

  @override
  String get hostRejectLimit => 'A connection was refused: too many connections are already open.';

  @override
  String hostRejectLimitFrom(String address) {
    return 'A connection from $address was refused: too many connections are already open.';
  }

  @override
  String get hostRejectDenied =>
      'A connection request was refused: it was declined or does not fit the policy of this device.';

  @override
  String hostRejectDeniedFrom(String address) {
    return 'A connection request from $address was refused: it was declined or does not fit the policy of this device.';
  }

  @override
  String get hostRejectTimeout => 'A connection request was refused: nobody confirmed it in time.';

  @override
  String hostRejectTimeoutFrom(String address) {
    return 'A connection request from $address was refused: nobody confirmed it in time.';
  }

  @override
  String get hostRejectAuth => 'A connection was refused: authentication failed.';

  @override
  String hostRejectAuthFrom(String address) {
    return 'A connection from $address was refused: authentication failed.';
  }

  @override
  String hostRejectAuthMany(int count) {
    return '$count connections in a row failed to authenticate and were refused.';
  }

  @override
  String hostRejectAuthManyFrom(String address, int count) {
    return '$count connections in a row from $address failed to authenticate and were refused.';
  }

  @override
  String get hostRejectOther => 'A connection was refused.';

  @override
  String hostRejectOtherFrom(String address) {
    return 'A connection from $address was refused.';
  }

  @override
  String get nearbyEntryTooltip => 'Nearby devices';

  @override
  String get nearbyTitle => 'Nearby devices';

  @override
  String get nearbySubtitle =>
      'Cast, extend your screen and share a keyboard and mouse between devices close to you.';

  @override
  String get nearbySecondScreenTitle => 'Second screen';

  @override
  String get nearbySecondScreenBody => 'Use this device as an extra screen of a computer.';

  @override
  String get nearbyKeyboardTitle => 'Keyboard and mouse across screens';

  @override
  String get nearbyKeyboardBody =>
      'Move one keyboard and mouse between several computers as if they were one.';

  @override
  String get castTitle => 'Cast';

  @override
  String get castBody =>
      'Show a screen or a window of this device on another one nearby, or receive what others cast to this one.';

  @override
  String get castSendTitle => 'Cast to another device';

  @override
  String get castSearching => 'Looking for devices…';

  @override
  String get castGroupLan => 'On this network';

  @override
  String get castGroupBook => 'Your devices';

  @override
  String get castReachLan => 'On this network';

  @override
  String get castReachServer => 'Over the internet';

  @override
  String get castTargetReady => 'Ready to receive';

  @override
  String get castTargetNotReady => 'Receiving is off';

  @override
  String get castTargetNotReadyTip =>
      'This device doesn\'t say it is receiving casts. It may need “Receive casts” turned on first.';

  @override
  String get castTargetOffline => 'Offline';

  @override
  String get castTargetTrusted => 'Trusted';

  @override
  String get castTargetAction => 'Cast';

  @override
  String get castEmptyTitle => 'No devices to cast to yet';

  @override
  String get castEmptyBody =>
      'On the other device, turn on “Receive casts” and it will show up here. Both devices need to be on the same network, or signed in to the same account.';

  @override
  String castDialogTitle(String name) {
    return 'Cast to $name';
  }

  @override
  String get castContentTitle => 'What to cast';

  @override
  String get castContentScreens => 'Screens';

  @override
  String get castContentWindows => 'Windows';

  @override
  String get castContentSingle => 'The whole screen';

  @override
  String get castContentLoading => 'Reading what can be cast…';

  @override
  String get castContentNone =>
      'Nothing can be cast from this device right now. Check that KubeDesk may record the screen.';

  @override
  String castContentSize(int width, int height) {
    return '$width × $height';
  }

  @override
  String get castOptionsTitle => 'Options';

  @override
  String get castOptionAudio => 'Include sound';

  @override
  String get castOptionAudioBody => 'Play the sound of this device on the other one.';

  @override
  String get castOptionControl => 'Let them control this device';

  @override
  String get castOptionControlBody =>
      'They can use their keyboard and mouse on this device. Only turn this on for someone you fully trust. Off by default.';

  @override
  String get castCodeTitle => 'Cast code';

  @override
  String get castCodeHint =>
      'Find the 6 digits on the other device, under “Receive casts”. Leave it empty and the other side has to tap Allow.';

  @override
  String get castCodeTrusted =>
      'This is one of your trusted devices, so you can start without a code. If it has not turned on “Trusted devices cast directly”, the other side has to tap Allow.';

  @override
  String get castCodeUse => 'Use a code instead';

  @override
  String get castCodeInvalid => 'A cast code has 6 digits.';

  @override
  String get castCodeSemantics => 'Cast code, 6 digits';

  @override
  String get castStart => 'Start casting';

  @override
  String castPhaseConnecting(String name) {
    return 'Connecting to $name…';
  }

  @override
  String castPhaseWaiting(String name) {
    return 'Waiting for $name to accept…';
  }

  @override
  String get castPhaseWaitingBody => 'Ask them to tap Allow on their screen.';

  @override
  String castPhaseLive(String name) {
    return 'Casting to $name';
  }

  @override
  String get castPhaseEnded => 'Cast ended';

  @override
  String get castEndedLocal => 'You stopped casting.';

  @override
  String get castEndedRemote => 'The other device stopped the cast.';

  @override
  String get castEndedBroadcast => 'The screen broadcast ended.';

  @override
  String get castEndedOther => 'The connection to the other device ended.';

  @override
  String get nearbySasTitle => 'Security code';

  @override
  String nearbySasSenderHint(String name) {
    return 'Ask $name to check that its screen shows the same code before it allows.';
  }

  @override
  String nearbySasReceiverHint(String name) {
    return 'Check that $name\'s screen shows the same code. If it differs, decline.';
  }

  @override
  String get castEndedReplaced =>
      'The other device started receiving a cast from another device, so this cast has ended.';

  @override
  String get castErrorReplacedTitle => 'The other device switched to another cast';

  @override
  String get castErrorReplacedBody =>
      'It accepted a cast from another device while yours was still connecting. Cast again if you want your screen shown there.';

  @override
  String castScanWaitingSas(String name, String code) {
    return 'Waiting for $name to accept · code $code';
  }

  @override
  String get castSendingTitle => 'Casting now';

  @override
  String castSendingScreen(int width, int height, int rate) {
    return 'Their screen: $width × $height, $rate Hz';
  }

  @override
  String get castStopShort => 'Stop';

  @override
  String get castStopAll => 'Stop all';

  @override
  String get castDismiss => 'Dismiss';

  @override
  String get castRetry => 'Try again';

  @override
  String get castChangeCode => 'Enter the code again';

  @override
  String get castErrorCodeWrongTitle => 'That cast code is wrong';

  @override
  String get castErrorCodeWrongBody =>
      'Check the 6 digits on the other screen and try again. After 5 wrong tries the other device switches to a new code.';

  @override
  String get castErrorCodeExpiredTitle => 'The cast code has expired';

  @override
  String get castErrorCodeExpiredBody =>
      'The code was used or has been replaced. Look at the code on the other screen now and try again.';

  @override
  String get castErrorRejectedTitle => 'The other side declined the cast';

  @override
  String get castErrorRejectedBody =>
      'They tapped Decline, or didn\'t answer in time. Talk to them first, then try again.';

  @override
  String get castErrorBusyTitle => 'The other device is busy';

  @override
  String get castErrorBusyBody =>
      'It is answering another request or receiving another cast. Try again in a moment.';

  @override
  String get castErrorReceiveDisabledTitle => 'The other device hasn\'t enabled receiving casts';

  @override
  String get castErrorReceiveDisabledBody =>
      'Turn on Receive casts on the other device, then try again.';

  @override
  String get castErrorUnsupportedTitle => 'Casting isn\'t supported here';

  @override
  String get castErrorUnsupportedBody =>
      'The other device is on a version that can\'t receive casts, or this device has no screen encoder it can use. Update both devices to the latest version.';

  @override
  String get castErrorPolicyTitle => 'Casting is turned off by policy';

  @override
  String get castErrorPolicyBody =>
      'An administrator has turned off sending or receiving casts. Contact your administrator.';

  @override
  String get castErrorUnreachableTitle => 'Can\'t reach the other device';

  @override
  String get castErrorUnreachableBody =>
      'Make sure it is online, on the same network or able to reach the server, and that no firewall blocks it.';

  @override
  String get nearAppClosedTitle => 'KubeDesk isn\'t open on the other computer';

  @override
  String get nearAppClosedBody =>
      'The computer is on, but the KubeDesk app on it is closed. Open KubeDesk there and try again.';

  @override
  String get castErrorUnknownTitle => 'Couldn\'t start the cast';

  @override
  String get castErrorUnknownBody => 'Something went wrong while connecting. Try again.';

  @override
  String get castReceiveTitle => 'Receive casts';

  @override
  String get castReceiveBody => 'While on, devices nearby can show their screen on this one.';

  @override
  String get castReceiveOffNote =>
      'While it is off, this device doesn\'t appear in other devices\' cast lists.';

  @override
  String get castCodeLabel => 'Cast code';

  @override
  String get castCodeHow =>
      'Ask the sender to type this code under Cast, or to scan the QR code with a phone. A code works once and changes after it is used.';

  @override
  String get castCodeFresh => 'New code';

  @override
  String get castCodeCopy => 'Copy code';

  @override
  String get castCodeCopied => 'Code copied';

  @override
  String get castQrLabel => 'QR code with the cast code';

  @override
  String get castTrustedTitle => 'Trusted devices cast directly';

  @override
  String get castTrustedBody =>
      'Devices on your account and devices you allowed before can cast here without a code or a confirmation. Off by default.';

  @override
  String castReceivingNow(String name) {
    return 'Receiving $name';
  }

  @override
  String get castReceivingShow => 'Show';

  @override
  String get castStopReceiving => 'Stop receiving';

  @override
  String castOfferHeadline(String name) {
    return '$name wants to cast to this device';
  }

  @override
  String get castOfferSource => 'Showing';

  @override
  String get castOfferSound => 'Sound';

  @override
  String get castOfferSoundOn => 'Plays on this device';

  @override
  String get castOfferSoundOff => 'No sound';

  @override
  String get castOfferControl => 'Control';

  @override
  String get castOfferControlOn =>
      'The sender lets you operate the picture with your keyboard and mouse.';

  @override
  String get castOfferControlOff => 'View only';

  @override
  String get castOfferReplaces => 'Allowing ends the cast you are receiving now.';

  @override
  String get castOfferFirstContact =>
      'This device has never cast to you before. Allow it only if you know who it is.';

  @override
  String get castOfferAllow => 'Allow cast';

  @override
  String get castViewerCanControl => 'You can operate this screen';

  @override
  String get castViewerViewOnly => 'View only';

  @override
  String get castViewerWaiting => 'Waiting for the picture…';

  @override
  String get castViewerEnded => 'The cast has ended';

  @override
  String castBarOne(String name) {
    return 'Casting to $name';
  }

  @override
  String castBarMany(String name, int total, int others) {
    String _temp0 = intl.Intl.pluralLogic(
      others,
      locale: localeName,
      other: '$others other devices',
      one: '1 other device',
    );
    return 'Casting to $name and $_temp0';
  }

  @override
  String get nearbyEntrySubtitle => 'Cast, second screen, keyboard and mouse';

  @override
  String get nearbyStatusCasting => 'Casting';

  @override
  String get nearbyStatusReceiving => 'Receiving on';

  @override
  String get castScan => 'Scan to cast';

  @override
  String get scanTitleCast => 'Scan to cast';

  @override
  String get scanHintCast => 'Scan the code under “Receive casts” on the other device';

  @override
  String get castDone => 'Done';

  @override
  String get castCancel => 'Cancel';

  @override
  String castBarStopSemantics(String name) {
    return 'Stop casting to $name';
  }

  @override
  String get castBarOpenSemantics => 'Open Nearby devices';

  @override
  String get castTargetsError => 'Couldn\'t look for devices';

  @override
  String get castScanConnecting => 'Connecting…';

  @override
  String get castScanAgain => 'Scan again';

  @override
  String get scanNoticeNeedCast =>
      'This isn\'t a cast code. Scan the code under “Receive casts” on the other device.';

  @override
  String get castScanBody => 'Scan the QR code shown under “Receive casts” on the other device.';

  @override
  String get castReceiveSectionTitle => 'Receive from another device';

  @override
  String get castViewerCanControlShort => 'Can operate';

  @override
  String get castPhaseBroadcast => 'Waiting for the broadcast to start…';

  @override
  String get castPhaseBroadcastBody =>
      'Tap Start Broadcast to begin. You can stop it any time from Control Center.';

  @override
  String castBarBroadcast(String name) {
    return 'Waiting to start the broadcast · $name';
  }

  @override
  String castBarBroadcastSemantics(String name) {
    return 'Start the broadcast to $name';
  }

  @override
  String get castViewerStopTitle => 'Stop receiving this cast?';

  @override
  String get castViewerStopBody =>
      'The cast ends and the sender\'s screen is no longer shown here.';

  @override
  String get castViewerStopConfirm => 'Stop';

  @override
  String get castViewerKeepWatching => 'Keep watching';

  @override
  String get nearbyKvmOnlyDesktop =>
      'Keyboard and mouse sharing is only available on Windows and Mac computers. Open Nearby devices on a computer to set it up.';

  @override
  String get nearbyKvmOnlyDesktopTitle => 'Desktop only';

  @override
  String get castBroadcastPickerSemantics => 'System broadcast button';

  @override
  String get nearbyStatusBroadcast => 'Waiting';

  @override
  String get serverSetupAddressLabel => 'Server address';

  @override
  String get serverSetupAddressHint => 'example.com';

  @override
  String get serverSetupAddressHelp =>
      'A domain name or an http(s) address. Nothing else needs to be filled in.';

  @override
  String get serverSetupCheck => 'Check server';

  @override
  String get serverSetupChecking => 'Checking…';

  @override
  String get serverSetupVerifyBody =>
      'Compare this fingerprint with the one published by the server\'s owner. If they match, you are talking to the right server.';

  @override
  String get serverSetupServerName => 'Server';

  @override
  String get serverSetupAddress => 'Address';

  @override
  String get serverSetupFingerprint => 'Fingerprint';

  @override
  String get serverSetupCopyFingerprint => 'Copy fingerprint';

  @override
  String get serverSetupHttpTitle => 'This address uses plain http';

  @override
  String get serverSetupHttpBody =>
      'The connection is not encrypted, so the fingerprint cannot be authenticated by the transport. Verify it through another trusted channel before you continue.';

  @override
  String get serverSetupHttpConfirm => 'I compared this fingerprint through a trusted channel';

  @override
  String get serverSetupAlreadyTrusted =>
      'This server is already trusted. Its fingerprint matches the one you confirmed before.';

  @override
  String get serverSetupSelfSignedTitle => 'This server uses a self-signed certificate';

  @override
  String get serverSetupSelfSignedBody =>
      'Its identity is vouched for by the fingerprint above. Ask the server\'s administrator to confirm that fingerprint first. If it matches, choose Trust and continue.';

  @override
  String get serverSetupSelfSignedTrusted => 'Self-signed · fingerprint confirmed';

  @override
  String get serverSetupTrust => 'Trust and continue';

  @override
  String get serverSetupContinue => 'Continue';

  @override
  String get serverSetupSaving => 'Saving…';

  @override
  String get serverSetupErrorNetworkTitle => 'Cannot reach the server';

  @override
  String get serverSetupErrorNetworkBody =>
      'The server did not answer. Check the address for typos and make sure this device is online. If the server only offers plain http, type the address with http:// in front.';

  @override
  String get serverSetupErrorKeyTitle => 'The server key does not match';

  @override
  String get serverSetupErrorKeyBody =>
      'This server presents a different key than the one pinned for it. The key was either replaced on purpose or someone is intercepting the connection. Do not continue; ask the server\'s owner for the current fingerprint.';

  @override
  String get serverSetupErrorGenericTitle => 'The server check failed';

  @override
  String serverSetupErrorGenericBody(String code) {
    return 'Something went wrong (code: $code). Try again in a moment.';
  }

  @override
  String onboardingWelcome(String product) {
    return 'Welcome to $product';
  }

  @override
  String get onboardingWelcomeBody =>
      'Point the app at your server and you are ready to connect. It takes about a minute.';

  @override
  String get onboardingStepServer => 'Server';

  @override
  String get onboardingStepVerify => 'Verify';

  @override
  String onboardingStepSemantics(int current, int total, String name) {
    return 'Step $current of $total: $name';
  }

  @override
  String get onboardingLater => 'Set up later';

  @override
  String get serverSetupBack => 'Use another address';

  @override
  String get serverSetupPrivacy =>
      'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. You can enter your own server instead.';

  @override
  String privacyNoticeAt(String url) {
    return 'Privacy notice: $url';
  }

  @override
  String get privacyPageUrl => 'https://desk.usekube.com/en/privacy/';

  @override
  String get powerCountChanged => 'The number of people connected changed. Please confirm again';

  @override
  String get remoteAppsTitle => 'Apps';

  @override
  String get remoteAppsOpen => 'Open app';

  @override
  String get remoteAppsSearch => 'Search apps';

  @override
  String get remoteAppsCurrent => 'On this phone';

  @override
  String get remoteAppsRecent => 'Recently used';

  @override
  String get remoteAppsRunning => 'Running';

  @override
  String get remoteAppsOthers => 'Other apps';

  @override
  String get remoteAppsNotLaunchable => 'Not running, and cannot be started from here';

  @override
  String get remoteAppsUntitled => 'Untitled window';

  @override
  String get remoteAppsNewWindow => 'New window';

  @override
  String get remoteAppsDesktop => 'Full desktop';

  @override
  String get remoteAppsDesktopHint => 'The app keeps running on the computer';

  @override
  String remoteAppsQuit(String app) {
    return 'Quit $app';
  }

  @override
  String remoteAppsQuitTitle(String app) {
    return 'Quit $app?';
  }

  @override
  String get remoteAppsQuitBody =>
      'It closes on the computer. If something is not saved, the app may ask about it on the screen.';

  @override
  String get remoteAppsQuitConfirm => 'Quit';

  @override
  String get remoteAppsEmpty => 'No apps to open';

  @override
  String remoteAppsNoMatch(String query) {
    return 'No app is called “$query”';
  }

  @override
  String get remoteAppsFailed => 'Could not read the app list';

  @override
  String get remoteAppsUnavailable => 'Apps cannot be opened now';

  @override
  String remoteAppsOccupied(String name) {
    return '$name is using a remote app';
  }

  @override
  String get remoteAppsOccupiedUnknown => 'Another connection is using a remote app';

  @override
  String get remoteAppsOccupiedHint => 'You can open one here once that is over.';

  @override
  String get remoteAppsOccupiedTakeOver =>
      'Choose an app to take over and open it here. That disconnects them.';

  @override
  String get remoteAppsTakeOver => 'Take over and open';

  @override
  String remoteAppsTakeOverTitle(String app) {
    return 'Take over and open $app?';
  }

  @override
  String remoteAppsTakeOverBody(String name) {
    return '$name is disconnected right away and does not reconnect automatically. This computer’s windows and displays go back.';
  }

  @override
  String remoteAppsTakingOver(String name) {
    return 'Disconnecting $name…';
  }

  @override
  String remoteAppsTakeOverFailed(String name, String reason) {
    return 'Could not take over from $name: $reason';
  }

  @override
  String remoteAppOpening(String app) {
    return 'Opening $app…';
  }

  @override
  String get remoteAppOpeningHint =>
      'The computer is getting its windows ready. This can take a few seconds.';

  @override
  String remoteAppUnsupported(String reason) {
    return 'Single apps cannot be opened: $reason';
  }

  @override
  String remoteAppOpenFailed(String app, String reason) {
    return '$app could not be opened: $reason';
  }

  @override
  String remoteAppWindowFailed(String reason) {
    return 'Could not switch windows: $reason';
  }

  @override
  String remoteAppLeaveFailed(String reason) {
    return 'Could not go back to the desktop: $reason';
  }

  @override
  String remoteAppQuitFailed(String reason) {
    return 'Could not quit the app: $reason';
  }

  @override
  String get remoteAppWhyUnsupported =>
      'the other computer cannot do it yet (it needs macOS 14 or later and the latest KubeDesk)';

  @override
  String get remoteAppWhyDisabled =>
      'the other computer has not allowed virtual displays (turn on “Allow controllers to use virtual displays” in its Settings › Host security)';

  @override
  String get remoteAppWhyViewDenied => 'this connection may not view the other computer\'s screen';

  @override
  String get remoteAppWhyInputDenied => 'this connection may not control the other computer';

  @override
  String get remoteAppWhyScreenRecording =>
      'the other computer has not given KubeDesk the Screen Recording permission (System Settings › Privacy & Security)';

  @override
  String get remoteAppWhyAccessibility =>
      'the other computer has not given KubeDesk the Accessibility permission, so it cannot move the app\'s windows';

  @override
  String get remoteAppWhyOccupied => 'another connection is using a remote app';

  @override
  String get remoteAppWhyControl => 'you do not have control, take control first';

  @override
  String get remoteAppWhyAppNotFound => 'the app is no longer on the other computer\'s list';

  @override
  String get remoteAppWhyLaunch => 'the other computer could not open the app';

  @override
  String get remoteAppWhyNoWindow => 'the app did not open a window in time';

  @override
  String get remoteAppWhyWindowGone => 'the window is closed already';

  @override
  String get remoteAppWhyBusy =>
      'the app\'s windows are in use by another feature of the other computer, or are still being put back; try again in a moment';

  @override
  String get remoteAppWhyCreation =>
      'the other computer could not create the screen; KubeDesk may need a restart there';

  @override
  String get remoteAppWhyMove => 'the other computer could not move the app\'s windows';

  @override
  String get remoteAppWhyCapture => 'the other computer could not capture the app';

  @override
  String get remoteAppWhyNotActive => 'no remote app is open any more';

  @override
  String get remoteAppWhyNotAllowed => 'this connection is not allowed to do that';

  @override
  String get remoteAppWhyTimeout => 'the other computer did not finish in time, try again';

  @override
  String get remoteAppWhyOther => 'something went wrong';

  @override
  String get remoteAppNoticeBlocked => 'That tap was not on this app, so it was not sent';

  @override
  String remoteAppNoticeBlockedBy(String owner) {
    return 'That tap landed on “$owner”, so it was not sent';
  }

  @override
  String remoteAppNoticeForeground(String name) {
    return '“$name” came to the front on the other computer, so keys cannot reach this app for now';
  }

  @override
  String get remoteAppNoticeForegroundUnknown =>
      'Another app came to the front on the other computer, so keys cannot reach this app for now';

  @override
  String remoteAppNoticeSystem(String name) {
    return 'The other computer shows a “$name” dialog that cannot be seen here. Go back to the full desktop to see it.';
  }

  @override
  String get remoteAppNoticeSystemUnknown =>
      'The other computer shows a system dialog that cannot be seen here. Go back to the full desktop to see it.';

  @override
  String remoteAppEndedExited(String app) {
    return '$app has quit on the other computer';
  }

  @override
  String remoteAppEndedTakenOver(String name) {
    return '$name took over the remote app';
  }

  @override
  String get remoteAppEndedTakenOverUnknown => 'Another connection took over the remote app';

  @override
  String get remoteAppEndedHost => 'The other computer ended the remote app';

  @override
  String get remoteAppEndedDisconnected =>
      'The connection was interrupted, so the app went back to the computer';

  @override
  String remoteAppEndedFailed(String reason) {
    return 'The remote app ended: $reason';
  }

  @override
  String get scanTitleAny => 'Scan QR code';

  @override
  String get scanTitleLogin => 'Scan sign-in code';

  @override
  String get scanTitleConnect => 'Scan to connect';

  @override
  String get scanHintAny => 'Scan a KubeDesk QR code';

  @override
  String get scanHintLogin => 'Scan the sign-in code on the web console';

  @override
  String get scanHintConnect => 'Scan the code on the device you want to control';

  @override
  String get scanClose => 'Close scanner';

  @override
  String get scanTorchOn => 'Turn on flashlight';

  @override
  String get scanTorchOff => 'Turn off flashlight';

  @override
  String get scanEnterManually => 'Enter code manually';

  @override
  String get scanManualTitle => 'Enter code manually';

  @override
  String get scanManualLabel => 'Code text';

  @override
  String get scanManualHint => 'Paste the text of the code';

  @override
  String get scanManualPaste => 'Paste';

  @override
  String get scanResolving => 'Reading code…';

  @override
  String get scanCameraStarting => 'Starting camera…';

  @override
  String get scanDeniedTitle => 'Camera access is off';

  @override
  String get scanDeniedBody =>
      'KubeDesk uses the camera only to read QR codes. Open the system Settings, find this app, allow Camera, then come back here.';

  @override
  String get scanDeniedRetry => 'I allowed it, try again';

  @override
  String get scanNoCameraTitle => 'No camera available';

  @override
  String get scanNoCameraBody => 'This device has no camera. You can still enter the code by hand.';

  @override
  String get scanFailedTitle => 'The camera could not start';

  @override
  String get scanFailedBody =>
      'Another app may be using it. Close other camera apps and try again.';

  @override
  String get scanNoticeInvalid => 'This is not a KubeDesk code.';

  @override
  String get scanNoticeExpired => 'This code has expired. Show a new one and scan again.';

  @override
  String scanNoticeGeneric(String code) {
    return 'Could not read the code ($code).';
  }

  @override
  String get scanNoticeNeedLogin =>
      'That is a connection code. Scan the sign-in code shown on the web console instead.';

  @override
  String get scanNoticeNeedConnect =>
      'That is a sign-in code. Scan the code shown on the device you want to control instead.';

  @override
  String get scanLoginTitle => 'Sign in to web console';

  @override
  String get scanLoginBody =>
      'A web page is asking to sign in with your account. Approve only if you opened it yourself.';

  @override
  String get scanLoginClient => 'Browser';

  @override
  String get scanLoginServer => 'Server';

  @override
  String get scanLoginAccount => 'Account';

  @override
  String scanLoginExpiresIn(String time) {
    return 'Expires in $time';
  }

  @override
  String get scanLoginExpired => 'This code has expired. Refresh the web page and scan again.';

  @override
  String get scanLoginNoAccountTitle => 'This phone is not signed in';

  @override
  String get scanLoginNoAccountBody => 'Sign in to an account in this app first, then scan again.';

  @override
  String get scanLoginApprove => 'Approve sign-in';

  @override
  String get scanLoginReject => 'Reject';

  @override
  String get scanLoginApproving => 'Signing in…';

  @override
  String get scanLoginDone => 'Signed in on the web console';

  @override
  String get scanLoginDoneBody => 'You can go back to your browser.';

  @override
  String get scanLoginErrorTitle => 'Sign-in did not go through';

  @override
  String get scanLoginErrorExpired => 'Code expired, refresh the page and scan again.';

  @override
  String get scanLoginErrorNotSignedIn => 'This phone is not signed in to an account.';

  @override
  String get scanLoginErrorNetwork => 'Network problem. Check the connection and try again.';

  @override
  String scanLoginErrorGeneric(String code) {
    return 'Sign-in failed ($code).';
  }

  @override
  String get scanConnectTitle => 'Connect to this device?';

  @override
  String get scanConnectId => 'ID';

  @override
  String get scanConnectOneTime =>
      'The code includes a one-time password, so you will not be asked for one.';

  @override
  String get scanConnectNoCode => 'The code has no password. You may be asked for one.';

  @override
  String get scanConnectServerTitle => 'Different server';

  @override
  String scanConnectServerBody(String server) {
    return 'This device is registered on $server, which is not the server set up in this app. The connection may fail.';
  }

  @override
  String get scanConnectButton => 'Connect';

  @override
  String get scanAdminTitle => 'Approve admin sign-in';

  @override
  String get scanAdminWarnTitle =>
      'If you approve, this browser can manage the whole server for 30 minutes.';

  @override
  String get scanAdminWarnBody =>
      'Approve only if you started this sign-in yourself, from the browser described below.';

  @override
  String get scanAdminIp => 'IP address';

  @override
  String get scanAdminUnknown => 'Not provided';

  @override
  String get scanAdminApprove => 'Approve';

  @override
  String get scanAdminConfirmTitle => 'Approve admin sign-in?';

  @override
  String scanAdminConfirmBody(String ip) {
    return 'The browser at $ip will be able to manage the whole server for 30 minutes.';
  }

  @override
  String get scanAdminConfirmBodyNoIp =>
      'This browser will be able to manage the whole server for 30 minutes.';

  @override
  String get scanAdminDone => 'Admin sign-in approved';

  @override
  String get scanAdminDoneBody =>
      'The browser can manage the server for 30 minutes. You can go back to it now.';

  @override
  String get scanAdminNeedTwoStepTitle =>
      'Approving from outside your network needs two-step verification';

  @override
  String get scanAdminNeedTwoStepBody =>
      'Turn it on, then sign out and sign in again with your password and a code.';

  @override
  String get scanAdminNeedTwoStepOr =>
      'You can also sign in to the app on your home or office network.';

  @override
  String get scanAdminNeedTwoStepAction => 'Turn on two-step verification';

  @override
  String get scanAdminNeedCodeTitle => 'This sign-in did not use a code';

  @override
  String get scanAdminNeedCodeBody =>
      'Sign out, sign in again with your password and a code, then scan again.';

  @override
  String get scanAdminNeedCodeAction => 'Sign out and sign in again';

  @override
  String get scanAdminNotAdminTitle => 'This account is not an administrator';

  @override
  String get scanAdminNotAdminBody =>
      'Sign in to an administrator account on your home or office network first, then scan again to approve.';

  @override
  String get secondDisplayTitle => 'Be the second screen of a computer';

  @override
  String get secondDisplayBody =>
      'Connect to a computer and show an extra screen of it on this device.';

  @override
  String get secondDisplayAction => 'Connect to a computer…';

  @override
  String get secondNeedsHostTitle => 'This device can only be a second screen';

  @override
  String get secondSessionsTitle => 'Second screens now';

  @override
  String secondSessionDisplay(String name) {
    return 'This device is a second screen of $name';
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
  String get secondPhaseConnecting => 'Connecting…';

  @override
  String get secondPhaseWaiting => 'Waiting for the other side to accept';

  @override
  String get secondPhaseLive => 'In use';

  @override
  String get secondPhaseReconnecting => 'Reconnecting…';

  @override
  String get secondPhaseEnded => 'Ended';

  @override
  String get secondStop => 'Stop';

  @override
  String get secondEndedLocal => 'You stopped the second screen.';

  @override
  String get secondEndedRemote => 'The other device ended the second screen.';

  @override
  String get secondEndedOther => 'The connection to the other device ended.';

  @override
  String get secondSideLeft => 'Left';

  @override
  String get secondSideRight => 'Right';

  @override
  String get secondSideTop => 'Above';

  @override
  String get secondSideBottom => 'Below';

  @override
  String get secondSideMain => 'Main screen';

  @override
  String get secondSideDisplayPrompt => 'Choose a direction in the other computer’s display layout';

  @override
  String get secondSideHint =>
      'Other displays in that direction may sit between the main screen and the second screen.';

  @override
  String get secondBecomeDialogTitle => 'Be the second screen of a computer';

  @override
  String get secondBecomeComputer => 'Computer';

  @override
  String get secondBecomeIdLabel => 'Device ID or address';

  @override
  String get secondBecomeNearby => 'Found on this network';

  @override
  String get secondBecomeBook => 'Your devices';

  @override
  String get secondBecomePassword => 'Password';

  @override
  String get secondBecomePasswordHint =>
      'The password of that computer. Without one, the person there has to tap Allow.';

  @override
  String get secondBecomeStart => 'Connect';

  @override
  String secondBecomeConnecting(String name) {
    return 'Connecting to $name…';
  }

  @override
  String secondBecomeWaiting(String name) {
    return 'Waiting for $name to accept…';
  }

  @override
  String get secondBecomeNoHost => 'Pick a computer or type its ID.';

  @override
  String get secondErrorNoDriverTitle => 'No virtual display driver';

  @override
  String get secondErrorNoDriverBody =>
      'The computer that would host the screen has no virtual display driver installed.';

  @override
  String get secondErrorDisabledTitle => 'Virtual displays are turned off';

  @override
  String get secondErrorDisabledBody =>
      'Turn on “Allow controllers to add virtual displays” in Settings on the computer that hosts the screen.';

  @override
  String get secondErrorPolicyTitle => 'Second screens are turned off by policy';

  @override
  String get secondErrorPolicyBody =>
      'An administrator has turned off second screens. Contact your administrator.';

  @override
  String get secondErrorBusyTitle => 'Already in use';

  @override
  String get secondErrorBusyBody =>
      'That computer or device is busy with another second screen. Try again in a moment.';

  @override
  String get secondErrorDisplayFailedTitle => 'Couldn\'t add a virtual display';

  @override
  String get secondErrorDisplayFailedBody => 'Try again in a moment.';

  @override
  String get secondErrorRejectedTitle => 'The other side declined';

  @override
  String get secondErrorRejectedBody =>
      'They tapped Decline, or didn\'t answer in time. Talk to them first, then try again.';

  @override
  String get secondErrorUnsupportedTitle => 'Second screens are not supported here';

  @override
  String get secondErrorUnsupportedBody =>
      'The other device is on a version that can\'t do this, or this system can\'t host a second screen. Update both devices to the latest version.';

  @override
  String get secondErrorUnknownTitle => 'Couldn\'t set up the second screen';

  @override
  String get secondErrorUnknownBody => 'Something went wrong while connecting. Try again.';

  @override
  String get secondViewerExit => 'Leave';

  @override
  String secondViewerReconnecting(String name) {
    return 'Reconnecting to $name…';
  }

  @override
  String get secondViewerReconnectingBody =>
      'The extra screen stays open for a short while. It is closed if the connection does not come back.';

  @override
  String get secondViewerEnded => 'The second screen has ended';

  @override
  String get secondSupportPhoneBody =>
      'Phones and tablets can only be the second screen of a computer. They can\'t use another device as a second screen.';

  @override
  String get secondBecomeSearching => 'Looking for computers on this network…';

  @override
  String get secondBecomeNoneFound =>
      'No computer found on this network. Type the ID of one below.';

  @override
  String get secondBecomeSelected => 'Selected';

  @override
  String get secondBecomeCancel => 'Cancel';

  @override
  String get secondRetry => 'Try again';

  @override
  String get secondViewerHandle => 'Show the way out of the second screen';

  @override
  String secondViewerTitle(String name) {
    return 'Second screen of $name';
  }

  @override
  String get homeServerRetryNow => 'Retry now';

  @override
  String get settingsServerReconnect => 'Reconnect';

  @override
  String get connectServerUnavailableTitle => 'Can\'t reach the server';

  @override
  String connectServerUnavailableBody(String id) {
    return 'The connection to your server is down, so $id couldn\'t be looked up. The device itself may be fine.';
  }

  @override
  String get connectServerUnavailableHint =>
      'The app keeps trying to reconnect. Try again in a moment, or check the network and the server address.';

  @override
  String get accountListStale => 'Can\'t reach the server. Showing the last list.';

  @override
  String get serverErrorKeyMismatch =>
      'The server\'s identity doesn\'t match the one this device remembers. The server may have been reinstalled, or someone may be posing as it. Check with your administrator, then trust it again in the server settings.';

  @override
  String get serverErrorProtocol =>
      'The server\'s version isn\'t compatible with this app. Update the app or the server.';

  @override
  String get serverErrorRejected => 'The server refused this device. Contact your administrator.';

  @override
  String get serverErrorInvalidArgument =>
      'The server address or device ID is invalid. Check the server settings.';

  @override
  String get serverErrorInvalidKey =>
      'The server doesn\'t accept this device\'s identity. Contact your administrator.';

  @override
  String get serverErrorIdTaken =>
      'This device\'s ID is already in use. Contact your administrator.';

  @override
  String get serverErrorBlocked =>
      'This device or its network has been disabled by the server, so it can\'t register. If you have questions, contact the server administrator.';

  @override
  String get serverErrorRateLimited =>
      'The server is limiting registrations from this network for now. Try again later, or contact the server administrator.';

  @override
  String get serverErrorGeneric =>
      'Can\'t reach the server, and the app has stopped retrying. Check the network and the server settings, then try again.';

  @override
  String get sessionQualityAuto => 'Automatic';

  @override
  String get sessionQualitySpeed => 'Speed first';

  @override
  String get sessionQualityBalanced => 'Balanced';

  @override
  String get sessionQualityQuality => 'Quality first';

  @override
  String get sessionKeyboardMapped => 'Mapped keys';

  @override
  String get sessionKeyboardMappedHint => 'Sends physical keys. Best for shortcuts and games.';

  @override
  String get sessionKeyboardTranslate => 'Translate characters';

  @override
  String get sessionKeyboardTranslateHint =>
      'Sends the characters you type, following your own layout.';

  @override
  String get sessionClipboardOn => 'Clipboard sync is on';

  @override
  String get sessionClipboardOff => 'Clipboard sync is off';

  @override
  String get sessionInfoPeer => 'Remote device';

  @override
  String get sessionInfoPath => 'Connection';

  @override
  String get sessionPathDirect => 'Direct';

  @override
  String get sessionPathRelayQuic => 'Relay (QUIC)';

  @override
  String get sessionPathRelayWs => 'Relay (WebSocket)';

  @override
  String get sessionPathLan => 'LAN direct';

  @override
  String get sessionPathInternet => 'Internet direct';

  @override
  String get sessionPathOverlay => 'Overlay network';

  @override
  String get sessionPathHintLan =>
      'A direct link inside the same local network. Usually the fastest kind.';

  @override
  String get sessionPathHintInternet =>
      'A direct link between the two devices, made by punching through NAT. No server forwards the data.';

  @override
  String get sessionPathHintOverlay =>
      'Data goes through an overlay network tool, VPN or proxy (such as Tailscale). They may be relaying as well, so this is not always faster than a relay.';

  @override
  String get sessionPathHintDirect =>
      'A direct link between the two devices. No server forwards the data.';

  @override
  String get sessionPathHintRelayQuic =>
      'Data is forwarded by a relay server over QUIC. Used when no direct link works.';

  @override
  String get sessionPathHintRelayWs =>
      'Data is forwarded by a relay server over WebSocket, for networks that block UDP. Latency is usually higher.';

  @override
  String get sessionInfoRtt => 'Latency';

  @override
  String get sessionInfoFps => 'Frame rate';

  @override
  String get sessionInfoBitrate => 'Bitrate';

  @override
  String get sessionInfoTraffic => 'Traffic (approx.)';

  @override
  String sessionTrafficValue(String sent, String received) {
    return '↑ $sent  ↓ $received';
  }

  @override
  String get sessionTrafficHint =>
      'Data sent (↑) and received (↓) in this session. Counted after encryption, without the overhead of the connection itself, so the figure is approximate.';

  @override
  String sessionTrafficSpoken(String sent, String received) {
    return 'Sent $sent, received $received';
  }

  @override
  String get sessionInfoCodec => 'Codec';

  @override
  String get sessionInfoDecode => 'Decode time';

  @override
  String get sessionInfoSas => 'Security code';

  @override
  String get sessionSasHint =>
      'Compare this code with the one shown on the other computer. If they differ, someone may be intercepting the connection.';

  @override
  String sessionUnitMs(int value) {
    return '$value ms';
  }

  @override
  String sessionUnitFps(int value) {
    return '$value fps';
  }

  @override
  String sessionUnitKbps(int value) {
    return '$value kbps';
  }

  @override
  String sessionUnitDecodeMs(String value) {
    return '$value ms';
  }

  @override
  String get sessionWaitingPicture => 'Waiting for the first picture…';

  @override
  String get sessionEndedTitle => 'Session ended';

  @override
  String get sessionEndedLocal => 'You disconnected.';

  @override
  String get sessionEndedRemote => 'The other side ended the session.';

  @override
  String get sessionEndedOffline => 'The device went offline.';

  @override
  String get sessionEndedNotFound => 'The device could not be found.';

  @override
  String get sessionEndedWrongPassword => 'The password was rejected.';

  @override
  String get sessionEndedRejected => 'The request was declined.';

  @override
  String get sessionEndedTimeout => 'The other side did not respond in time.';

  @override
  String get sessionEndedPeerKeyChanged =>
      'The identity key of the device changed. Reconnect and review the warning.';

  @override
  String get sessionEndedServerKeyMismatch => 'The server identity does not match the trusted one.';

  @override
  String get sessionEndedRateLimited => 'Too many attempts. Try again later.';

  @override
  String get sessionEndedNetwork => 'The network connection was lost.';

  @override
  String get sessionEndedPermissionDenied =>
      'The other side withdrew your access. Ask them to allow it again, then reconnect.';

  @override
  String get sessionEndedVideoDecode => 'The remote video could not be decoded.';

  @override
  String get sessionEndedUnknown => 'The session ended unexpectedly.';

  @override
  String get sessionCtrlAltDelSent => 'Ctrl+Alt+Del sent';

  @override
  String sessionDisplayItem(String name, int width, int height) {
    return '$name ($width×$height)';
  }

  @override
  String get sessionDisplayPrimary => 'primary';

  @override
  String get sessionDisplayNameMatch => 'Window match display';

  @override
  String sessionDisplayNameVirtual(int number) {
    return 'Virtual display $number';
  }

  @override
  String sessionDisplayNameUnnamed(int number) {
    return 'Display $number';
  }

  @override
  String sessionDisplayNumbered(String name, int number) {
    return '$name ($number)';
  }

  @override
  String sessionClipboardSent(String summary) {
    return 'Last sent: $summary';
  }

  @override
  String sessionClipboardReceived(String summary) {
    return 'Last received: $summary';
  }

  @override
  String get sessionModeTouchpad => 'Touchpad mode';

  @override
  String get sessionModeDirect => 'Direct tap';

  @override
  String get sessionModeTouchpadHint =>
      'Slide to move the cursor like on a laptop touchpad, tap to click. Hold still and lift for a right click, or hold and slide to drag. Scroll with the bar on the right.';

  @override
  String get sessionModeDirectHint =>
      'The cursor jumps to where your finger touches. Slide one finger to move the picture. Scroll with the bar on the right.';

  @override
  String sessionToolbarMode(String mode) {
    return 'Touch mode: $mode. Tap to change.';
  }

  @override
  String get sessionToolbarKeyboardShow => 'Show keyboard';

  @override
  String get sessionToolbarKeyboardHide => 'Hide keyboard';

  @override
  String get sessionToolbarKeys => 'Special keys';

  @override
  String get sessionToolbarKeysHide => 'Hide special keys';

  @override
  String get sessionToolbarMore => 'More';

  @override
  String get sessionToolbarCollapse => 'Hide toolbar';

  @override
  String get sessionToolbarExpand => 'Show toolbar';

  @override
  String get sessionToolbarZoomReset => 'Fit to screen';

  @override
  String get sessionKeysMore => 'More keys';

  @override
  String get sessionKeysLess => 'Fewer keys';

  @override
  String get sessionKeysModifierHint =>
      'Tap a modifier for the next key only. Press and hold to keep it down.';

  @override
  String get sessionKeyOnce => 'on for the next key';

  @override
  String get sessionKeyLocked => 'held down';

  @override
  String get sessionMoreTitle => 'Session options';

  @override
  String get sessionMoreSectionPicture => 'Picture';

  @override
  String get sessionMoreSectionInput => 'Input';

  @override
  String get sessionMoreSectionTools => 'Tools';

  @override
  String get sessionMoreDisplays => 'Display';

  @override
  String get sessionMoreQuality => 'Picture quality';

  @override
  String get sessionMoreViewOnly => 'View only';

  @override
  String get sessionMoreViewOnlyHint => 'Block touch and keyboard input.';

  @override
  String get sessionMoreKeyboardMode => 'Keyboard mode';

  @override
  String get sessionMoreClipboard => 'Clipboard sync';

  @override
  String get sessionMoreFiles => 'File transfer';

  @override
  String get sessionMoreChat => 'Chat';

  @override
  String sessionMoreZoom(int percent) {
    return 'Zoom $percent%';
  }

  @override
  String get sessionMoreFit => 'Fit to screen';

  @override
  String get sessionMoreActual => 'Actual size';

  @override
  String get sessionMoreSpeed => 'Cursor speed';

  @override
  String get sessionMoreNatural => 'Natural scrolling';

  @override
  String get sessionMoreNaturalHint =>
      'In direct tap mode, two fingers scroll the content the way they move.';

  @override
  String get sessionMoreHelp => 'Touch gestures';

  @override
  String get sessionMoreInfo => 'Connection details';

  @override
  String get sessionMoreCtrlAltDel => 'Send Ctrl+Alt+Del';

  @override
  String get sessionMoreDisconnect => 'Disconnect';

  @override
  String sessionDisconnectTitle(String name) {
    return 'Disconnect from $name?';
  }

  @override
  String get sessionDisconnectBody => 'The remote session will end.';

  @override
  String get sessionKeepConnected => 'Stay connected';

  @override
  String get sessionEndedBack => 'Back to home';

  @override
  String get sessionViewOnlyBadge => 'View only';

  @override
  String get sessionPickQuality => 'Picture quality';

  @override
  String get sessionPickDisplay => 'Choose a display';

  @override
  String get sessionHelpTitle => 'Touch gestures';

  @override
  String get sessionGestureSlide => 'Slide one finger';

  @override
  String get sessionGestureTap => 'Tap';

  @override
  String get sessionGestureTwoTap => 'Tap with two fingers';

  @override
  String get sessionGestureHold => 'Touch and hold';

  @override
  String get sessionGestureHoldSlide => 'Touch and hold, then slide';

  @override
  String get sessionGestureTwoSlide => 'Slide two fingers';

  @override
  String get sessionGesturePinch => 'Pinch';

  @override
  String get sessionActionLeftClickHere => 'Left click where you touch';

  @override
  String get sessionActionRightClick => 'Right click';

  @override
  String get sessionActionScrollOrMove =>
      'Scroll; a zoomed-in picture moves first, then scrolls at its edge';

  @override
  String get sessionActionZoom => 'Zoom and move the picture';

  @override
  String get sessionCoachMore => 'All gestures';

  @override
  String get sessionCoachGotIt => 'Got it';

  @override
  String get sessionAssistSection => 'Remote computer';

  @override
  String get sessionAssistAudio => 'Remote sound';

  @override
  String get sessionAssistAudioHint => 'Hear what the other computer plays';

  @override
  String get sessionAssistVolume => 'Volume';

  @override
  String sessionAssistVolumePercent(int percent) {
    return '$percent%';
  }

  @override
  String get sessionAssistPrivacy => 'Privacy mode';

  @override
  String get sessionAssistPrivacyHint => 'Blacks out the other computer\'s screen while you work';

  @override
  String get sessionAssistPrivacyBlock => 'Also lock their keyboard and mouse';

  @override
  String get sessionAssistPrivacyBlockHint =>
      'Anyone at that computer cannot use it until you turn this off.';

  @override
  String get sessionAssistPrivacyUnsupported => 'The other computer does not support privacy mode.';

  @override
  String get sessionAssistPrivacyBadge => 'Privacy mode on';

  @override
  String get sessionAssistPower => 'Power';

  @override
  String get sessionAssistPowerHint => 'Lock, sign out or restart';

  @override
  String get sessionAssistLock => 'Lock screen';

  @override
  String get sessionAssistLogout => 'Sign out';

  @override
  String get sessionAssistRestart => 'Restart';

  @override
  String sessionAssistConfirmLockTitle(String name) {
    return 'Lock the screen of $name?';
  }

  @override
  String sessionAssistConfirmLogoutTitle(String name) {
    return 'Sign out on $name?';
  }

  @override
  String sessionAssistConfirmRestartTitle(String name) {
    return 'Restart $name?';
  }

  @override
  String get sessionAssistConfirmLockBody =>
      'The other computer shows its lock screen. The password is needed to continue there.';

  @override
  String get sessionAssistConfirmLogoutBody =>
      'The current user on the other computer is signed out. Unsaved work there may be lost.';

  @override
  String get sessionAssistConfirmRestartBody =>
      'The other computer restarts and this connection drops. Unsaved work there may be lost.';

  @override
  String get sessionAssistReconnect => 'Reconnect automatically after restart';

  @override
  String get sessionAssistReconnectHint => 'Waits up to 5 minutes for the computer to come back.';

  @override
  String get sessionAssistWaitingTitle => 'Waiting for the other computer to restart…';

  @override
  String get sessionAssistWaitingBody =>
      'The session continues by itself once it is back. It gives up after 5 minutes.';

  @override
  String get sessionAssistWaitingCancel => 'Cancel and disconnect';

  @override
  String get sessionAssistLockSent => 'Lock request sent';

  @override
  String get sessionAssistLogoutSent => 'Sign-out request sent';

  @override
  String get sessionAssistRestartSent => 'Restart request sent';

  @override
  String get sessionAssistNotAllowed => 'Not allowed by the other side';

  @override
  String get sessionAssistUnsupported => 'The other computer does not support this.';

  @override
  String get sessionAssistFailed => 'That did not work. Please try again.';

  @override
  String get sessionAssistRecording => 'Recording';

  @override
  String get sessionAssistViewOnlyByHost => 'The other side allows viewing only';

  @override
  String sessionAssistPermsOff(String list) {
    return 'The other side turned off: $list';
  }

  @override
  String sessionAssistPermsOn(String list) {
    return 'The other side turned on: $list';
  }

  @override
  String get sessionAssistListSeparator => ', ';

  @override
  String get sessionAssistPermView => 'View screen';

  @override
  String get sessionAssistPermInput => 'Keyboard and mouse';

  @override
  String get sessionAssistPermClipboardRead => 'Read clipboard';

  @override
  String get sessionAssistPermClipboardWrite => 'Write clipboard';

  @override
  String get sessionAssistPermFileRead => 'Read files';

  @override
  String get sessionAssistPermFileWrite => 'Write files';

  @override
  String get sessionAssistPermAudio => 'Sound';

  @override
  String get sessionAssistPermRestart => 'Lock, sign out, restart';

  @override
  String get sessionAssistPermPrivacy => 'Privacy mode';

  @override
  String get sessionAssistPermAnnotation => 'Annotations';

  @override
  String get sessionAssistPermChat => 'Chat';

  @override
  String get sessionAssistPermTerminal => 'Terminal';

  @override
  String get sessionAssistPermTunnel => 'Port forwarding';

  @override
  String get sessionEndedDisconnectedByHost => 'The person at the other computer disconnected you.';

  @override
  String get sessionEndedDisconnectedByHostHint =>
      'They did it on purpose. If you still need access, talk to them first.';

  @override
  String get sessionEndedHostShutdown =>
      'The other computer’s app or service quit, or the computer is shutting down.';

  @override
  String get sessionEndedHostShutdownHint =>
      'You can connect again once it is switched back on and the app is running.';

  @override
  String get sessionEndedConnectionLost =>
      'You were disconnected for too long, so the other side ended this session.';

  @override
  String get sessionEndedPeerSessionLost => 'The session was lost and could not be restored.';

  @override
  String get sessionReconnect => 'Reconnect';

  @override
  String get sessionRestoring => 'Restoring the connection…';

  @override
  String get sessionEndedByPolicy => 'A server or administrator rule ended this session.';

  @override
  String get sessionEndedByPolicyHint =>
      'It is a rule, not a network fault. Ask your administrator if you need to continue.';

  @override
  String get sessionLinkStalled => 'Network unstable, waiting for the other side…';

  @override
  String get sessionLinkReconnecting => 'Network unstable, reconnecting…';

  @override
  String sessionLinkReconnectingAttempt(int attempt) {
    return 'Network unstable, reconnecting… (attempt $attempt)';
  }

  @override
  String get sessionLinkWillResume =>
      'The picture carries on by itself once the connection recovers.';

  @override
  String get sessionHostInputBadge => 'Your actions may not arrive';

  @override
  String get sessionTouchViewOnly => 'View-only mode is on, so touches are not sent.';

  @override
  String get sessionTouchHostDenied =>
      'The other side has not allowed control. Ask them to switch on “Keyboard and mouse”.';

  @override
  String get sessionTouchIssueSecure =>
      'The other computer is showing a sign-in or administrator prompt. Your touches are still sent, but they may not reach it: only a computer with the background service installed can be controlled there.';

  @override
  String get sessionTouchIssueAccess =>
      'The other Mac has not allowed Accessibility yet. Your touches are still sent, but may not arrive. Ask them to allow the app in System Settings → Privacy & Security.';

  @override
  String get sessionTouchIssueElevated =>
      'The other computer is showing an administrator window. Your touches are still sent, but the system there may block them. Ask them to close it, or to install the background service.';

  @override
  String get sessionTouchIssueFailed =>
      'The other computer may not be receiving your touches. They are still sent; ask them to check the system permissions and restart the app.';

  @override
  String get cameraEntry => 'View camera';

  @override
  String get cameraEntryHint =>
      'Look at a camera of the other computer. They have to agree each time.';

  @override
  String cameraDeviceFallback(int number) {
    return 'Camera $number';
  }

  @override
  String get cameraPageTitle => 'Camera';

  @override
  String get cameraPickerIntro =>
      'Choose the camera to look at. The other side has to agree every time you open one. You get the picture only, no sound; to talk, use a voice call.';

  @override
  String get cameraPickerLoading => 'Asking for the cameras…';

  @override
  String get cameraPickerEmptyTitle => 'No camera found';

  @override
  String get cameraPickerEmptyBody =>
      'The other computer has no camera it can use, or none is plugged in.';

  @override
  String get cameraPickerError => 'The other computer\'s cameras could not be listed.';

  @override
  String get cameraPickerPolicy =>
      'An administrator rule on the other computer does not allow looking at its camera.';

  @override
  String cameraResolutionUpTo(String size) {
    return 'Up to $size';
  }

  @override
  String get cameraRequestFailed => 'The request to see the camera could not be sent.';

  @override
  String get cameraPageSwitch => 'Switch camera';

  @override
  String get cameraPageClose => 'Close camera';

  @override
  String get cameraPageLive => 'Camera of the other computer';

  @override
  String get cameraPageRequesting => 'Sending the request…';

  @override
  String cameraPageWaiting(String name) {
    return 'Waiting for $name to agree…';
  }

  @override
  String get cameraPageWaitingHint =>
      'A question is on their screen. It is cancelled after 30 seconds without an answer.';

  @override
  String get cameraPageStarting => 'Opening the camera…';

  @override
  String get cameraPageStartingHint =>
      'If their system asks whether KubeDesk may use the camera, they have to allow it there.';

  @override
  String get cameraPageNoPicture => 'Waiting for the first picture…';

  @override
  String get cameraPageClosedTitle => 'Camera closed';

  @override
  String get cameraPageClosedBody =>
      'Choose a camera to look again. The other side has to agree again.';

  @override
  String get cameraPageChoose => 'Choose a camera';

  @override
  String get cameraPageAskAgain => 'Ask again';

  @override
  String get cameraPageCancel => 'Cancel request';

  @override
  String get cameraPageBack => 'Back to the session';

  @override
  String get cameraPageEndedTitle => 'The connection ended';

  @override
  String get cameraPageEndedBody => 'The camera cannot be seen any more.';

  @override
  String get cameraFailDeniedTitle => 'They declined';

  @override
  String cameraFailDeniedBody(String name) {
    return '$name did not agree to show their camera.';
  }

  @override
  String get cameraFailPermissionTitle => 'KubeDesk has no camera access there';

  @override
  String cameraFailPermissionBody(String name) {
    return 'The system on $name has not allowed KubeDesk to use the camera. They can allow it in the system settings (macOS: Privacy & Security > Camera; Windows: Settings > Privacy & security > Camera). Then ask again.';
  }

  @override
  String get cameraFailBusyTitle => 'The camera is used by another program';

  @override
  String get cameraFailBusyBody =>
      'Ask them to close the program that uses it (a video call, for example), then ask again.';

  @override
  String get cameraFailRevokedTitle => 'They turned the camera off';

  @override
  String cameraFailRevokedBody(String name) {
    return '$name closed the camera on their computer, or took the permission back. Looking again needs their agreement again.';
  }

  @override
  String get cameraFailNotFoundTitle => 'Camera not found';

  @override
  String get cameraFailNotFoundBody =>
      'It may have been unplugged or switched off. Choose another one.';

  @override
  String get cameraFailPolicyTitle => 'Cameras are off by policy';

  @override
  String cameraFailPolicyBody(String name) {
    return 'An administrator rule on $name does not allow looking at its camera.';
  }

  @override
  String get cameraFailTimeoutTitle => 'No answer';

  @override
  String cameraFailTimeoutBody(String name) {
    return '$name did not answer in time. Ask again when they are at their computer.';
  }

  @override
  String get cameraFailUnavailableTitle => 'The camera cannot be seen right now';

  @override
  String get cameraFailUnavailableBody =>
      'The connection changed, or the other side does not support it at the moment.';

  @override
  String get cameraFailTitle => 'The camera did not work';

  @override
  String get cameraFailBody =>
      'Something went wrong on the other computer while opening it. You can try again or choose another camera.';

  @override
  String get sessionToolbarSendClipboard => 'Send clipboard';

  @override
  String get sessionClipCopied => 'Copied to this phone';

  @override
  String get sessionClipSentNote => 'Clipboard sent to the computer';

  @override
  String get sessionClipEmpty => 'This phone’s clipboard is empty';

  @override
  String get sessionClipSyncOff => 'Clipboard sync is off. Turn it on under More.';

  @override
  String get sessionClipNotAllowedNote => 'The other side doesn’t allow sending the clipboard';

  @override
  String get sessionClipUnsupportedNote =>
      'What the computer copied can’t be synced. For files, use file transfer.';

  @override
  String get sessionClipWriteFailed => 'Couldn’t copy to this phone’s clipboard';

  @override
  String get sessionClipReadFailed => 'Couldn’t read this phone’s clipboard';

  @override
  String get sessionClipImageTooLarge => 'The image is too large to send';

  @override
  String get sessionClipTooLarge => 'Too large to send';

  @override
  String get sessionClipBusy => 'The last item is still being sent';

  @override
  String get sessionClipSendFailed => 'Couldn’t send the clipboard';

  @override
  String get sessionClipOffSummary =>
      'Off. Turn on to copy text and images between this phone and the computer.';

  @override
  String get sessionClipOnSummary => 'On. Text and images are copied both ways.';

  @override
  String get sessionClipHow =>
      'This phone’s clipboard is sent when you come back to the app, when you tap Send clipboard, and before a paste shortcut. The system may show a notice when the app reads it.';

  @override
  String get sessionClipHowManual =>
      'This phone’s clipboard is sent when you tap Send clipboard and before a paste shortcut. iOS asks you to allow each time the app reads the clipboard.';

  @override
  String get sessionClipImage => 'Image';

  @override
  String get sessionClipUnsupportedTitle => 'This can’t be copied';

  @override
  String get sessionClipUnsupportedBody =>
      'The clipboard syncs text and images only. To move files, use file transfer.';

  @override
  String get sessionClipToggleFailed => 'Couldn’t change clipboard sync. Try again.';

  @override
  String get sessionCodecTitle => 'Codec';

  @override
  String get sessionCodecAuto => 'Auto';

  @override
  String get sessionCodecVp9 => 'VP9';

  @override
  String get sessionCodecVp8 => 'VP8';

  @override
  String get sessionCodecAv1 => 'AV1';

  @override
  String get sessionCodecH264 => 'H.264';

  @override
  String get sessionCodecHevc => 'HEVC (H.265)';

  @override
  String get sessionCodecInUse => 'In use';

  @override
  String sessionCodecCurrent(String codec) {
    return 'Using $codec';
  }

  @override
  String sessionCodecSwitching(String chosen, String current) {
    return '$chosen selected, still on $current';
  }

  @override
  String sessionCodecNextTime(String chosen) {
    return '$chosen selected for the next connection';
  }

  @override
  String get sessionCodecSingleNote =>
      'The other computer supports only this codec, so there is nothing else to pick.';

  @override
  String get sessionCodecLegacyNote =>
      'The other computer runs an older version. A choice applies on the next connection.';

  @override
  String get sessionCodecNextToast =>
      'The other computer is an older version. This applies on the next connection.';

  @override
  String get sessionCodecFailed => 'Could not change the codec';

  @override
  String get sessionElevateEntry => 'Request administrator permission';

  @override
  String get sessionElevateEntryHint => 'Windows asks the person at the computer to confirm.';

  @override
  String get sessionElevateEntryBusy => 'A request is in progress';

  @override
  String get sessionElevateWaiting => 'Waiting for the other side to approve…';

  @override
  String get sessionElevateRejected => 'The other side declined the request.';

  @override
  String get sessionElevateWorking =>
      'Switching to administrator mode. The other side has to confirm the Windows prompt (UAC).';

  @override
  String get sessionElevateReconnecting => 'Reconnecting…';

  @override
  String get sessionElevateOn => 'Administrator mode is on';

  @override
  String get sessionElevateFailedConsent =>
      'The other side did not respond in time, so the request was cancelled.';

  @override
  String get sessionElevateFailedUacCancelled =>
      'The other side cancelled the Windows confirmation (UAC).';

  @override
  String get sessionElevateFailedUacTimeout =>
      'The other side did not finish the Windows confirmation (UAC) in time.';

  @override
  String get sessionElevateFailedLauncher =>
      'The program file on the other computer changed, so it cannot switch to administrator mode. Ask them to reopen the program and try again.';

  @override
  String get sessionElevateFailedService =>
      'Administrator mode did not start. Try again later, or ask them to reopen the program.';

  @override
  String get sessionElevateFailedHostState =>
      'The other computer changed state, so the request was cancelled. Try again later.';

  @override
  String get sessionElevateFailed => 'Could not turn on administrator mode. Try again later.';

  @override
  String get sessionElevateBadge => 'Administrator';

  @override
  String get sessionMoreTouchMode => 'Touch mode';

  @override
  String get sessionPickTouchMode => 'Touch mode';

  @override
  String get sessionRecommended => 'Recommended';

  @override
  String get sessionGestureDoubleTap => 'Double tap';

  @override
  String get sessionGestureHoldLift => 'Touch and hold, then lift';

  @override
  String get sessionGestureBarDrag => 'Drag the scroll bar';

  @override
  String get sessionGestureBarTap => 'Tap an arrow of the scroll bar';

  @override
  String get sessionGestureBarHold => 'Hold an arrow of the scroll bar';

  @override
  String get sessionActionMoveCursor => 'Move the cursor; quick strokes go further';

  @override
  String get sessionActionLeftClickAtCursor => 'Left click at the cursor';

  @override
  String get sessionActionDoubleClickAtCursor => 'Double click at the cursor';

  @override
  String get sessionActionMagnifier => 'A buzz and a magnifier round the cursor';

  @override
  String get sessionActionRightClickAtCursor => 'Right click at the cursor';

  @override
  String get sessionActionDragAtCursor =>
      'Hold the left button and move the cursor; lift to let go';

  @override
  String get sessionActionMovePicture =>
      'Move the picture anywhere; a quarter of it stays on screen';

  @override
  String get sessionActionFitPicture => 'Fit the picture to the screen';

  @override
  String get sessionActionBarDrag =>
      'Scroll, and glide on after a flick; drag sideways to scroll sideways';

  @override
  String get sessionActionBarTap => 'Scroll about three lines';

  @override
  String get sessionActionBarHold => 'Keep scrolling, faster and faster';

  @override
  String get sessionCoachBodyTouchpad =>
      'Slide to move the cursor, tap to click. Hold still, then lift for a right click. Two fingers move and zoom the picture; tapping with two fingers fits it. Scroll with the bar on the right.';

  @override
  String get sessionCoachBodyDirect =>
      'Tap to click where you touch, tap twice to double-click, touch and hold to right-click. Slide one finger to move the picture. Scroll with two fingers or the bar on the right; pinch to zoom.';

  @override
  String get sessionCoachChangedTitle => 'Touch gestures have changed';

  @override
  String get sessionCoachChangedSlide =>
      'Sliding one finger now moves the cursor, like a laptop touchpad, and no longer scrolls: use the bar on the right.';

  @override
  String get sessionCoachChangedTwoTap =>
      'Tapping with two fingers is no longer a right click: touch and hold, then lift. It now fits the picture to the screen.';

  @override
  String get sessionLoupeHolding => 'Dragging';

  @override
  String get sessionLoupeRightClick => 'Right click';

  @override
  String get sessionScrollBar => 'Scroll bar';

  @override
  String get sessionScrollUp => 'Scroll up';

  @override
  String get sessionScrollDown => 'Scroll down';

  @override
  String get sessionActionPanPicture => 'Move the picture';

  @override
  String get sessionActionDoubleClickHere => 'Double click where you touch';

  @override
  String get sessionGuideEntry => 'Gesture guide';

  @override
  String get sessionToolbarStick => 'Scroll stick';

  @override
  String get sessionStickHint =>
      'Press and hold, then slide up, down, left or right to scroll. The further you slide, the faster it goes; lift to stop.';

  @override
  String get sessionGestureStick => 'Hold the scroll stick, then slide';

  @override
  String get sessionActionStick =>
      'Scroll that way, faster the further you slide; a slight slide goes a line at a time';

  @override
  String get sessionPrefShowCursor => 'Show cursor';

  @override
  String get sessionPrefShowCursorHint => 'Draws the cursor on the picture. This session only.';

  @override
  String get sessionPrefShowCursorOffTouchpad =>
      'In touchpad mode you will not see where a click lands. This session only.';

  @override
  String get sessionPrefSwapButtons => 'Swap mouse buttons';

  @override
  String get sessionPrefSwapHint =>
      'A tap acts as a right click and a two-finger tap as a left click. This session only.';

  @override
  String get sessionMacShortcuts => 'Mac-style shortcuts';

  @override
  String get sessionMacShortcutsHint =>
      'On a hardware keyboard, Ctrl acts as Command. This session only.';

  @override
  String get sessionMacShortcutsFailed => 'Could not change the shortcut mapping';

  @override
  String get openSessionsTitle => 'Open sessions';

  @override
  String get openSessionConnected => 'Connected';

  @override
  String get openSessionReconnecting => 'Reconnecting';

  @override
  String get openSessionEnded => 'Disconnected';

  @override
  String get openSessionCurrent => 'Current';

  @override
  String openSessionDisconnect(String name) {
    return 'Disconnect from $name';
  }

  @override
  String openSessionDismiss(String name) {
    return 'Remove $name from the list';
  }

  @override
  String openSessionKept(String name) {
    return '“$name” stays connected. Return to it or disconnect it on the home page.';
  }

  @override
  String get switchTitle => 'Switch session';

  @override
  String get switchTooltip => 'Switch session';

  @override
  String get switchHint => 'Touch and hold the switch button to go back to the previous session.';

  @override
  String get switchConnectOther => 'Connect to another device';

  @override
  String sessionLimitTitle(int count) {
    return '$count sessions are open already';
  }

  @override
  String get sessionLimitBody => 'Disconnect one of them to connect to another device.';

  @override
  String get sessionLimitDisconnect => 'Disconnect';

  @override
  String get sessionVoiceEntry => 'Voice call';

  @override
  String get sessionVoiceEntryHint =>
      'Talk with the other side through your microphone. Separate from Remote audio.';

  @override
  String get sessionVoiceEntryBusy => 'A call is already going';

  @override
  String sessionVoiceCalling(String name) {
    return 'Calling $name…';
  }

  @override
  String get sessionVoiceConnecting => 'Connecting the call…';

  @override
  String sessionVoiceInCallWith(String name) {
    return 'In a call with $name';
  }

  @override
  String get sessionVoiceYouMuted => 'You are muted';

  @override
  String get sessionVoicePeerMuted => 'The other side is muted';

  @override
  String get sessionVoiceMute => 'Mute microphone';

  @override
  String get sessionVoiceUnmute => 'Unmute microphone';

  @override
  String get sessionVoiceHangUp => 'Hang up';

  @override
  String get sessionVoiceCancelCall => 'Cancel call';

  @override
  String get sessionVoiceAnswer => 'Answer';

  @override
  String get sessionVoiceDecline => 'Decline';

  @override
  String sessionVoiceIncoming(String name) {
    return '$name is calling you';
  }

  @override
  String sessionVoiceIncomingCountdown(int seconds) {
    return 'Stops ringing in $seconds s';
  }

  @override
  String get sessionVoiceEndPeerRejected => 'The other side declined the call.';

  @override
  String get sessionVoiceEndNoAnswer => 'The other side did not answer.';

  @override
  String get sessionVoiceEndMissed => 'Missed call.';

  @override
  String get sessionVoiceEndPeerHungUp => 'The other side hung up.';

  @override
  String get sessionVoiceEndBusy => 'The other side is busy with another call. Try again later.';

  @override
  String get sessionVoiceEndPeerMic =>
      'The other side has not allowed KubeDesk to use the microphone, so the call could not connect. Ask them to allow it in the system settings.';

  @override
  String get sessionVoiceEndRevoked => 'Voice calls were turned off, so the call ended.';

  @override
  String get sessionVoiceEndUnavailable => 'The other computer cannot take calls right now.';

  @override
  String get sessionVoiceEndMedia =>
      'The audio device failed and the call ended. Check the microphone and speakers, then try again.';

  @override
  String get sessionVoiceEndMicDenied =>
      'KubeDesk is not allowed to use the microphone, so the call could not start.';

  @override
  String get sessionVoiceErrPermission => 'Voice calls are not allowed in this session.';

  @override
  String get sessionVoiceErrBusy => 'A call is already in progress.';

  @override
  String get sessionVoiceErrUnavailable => 'The other computer cannot take calls right now.';

  @override
  String get sessionVoiceErrGeneric => 'The call did not work. Try again.';

  @override
  String get sessionVoiceMicExplainTitle => 'Use your microphone for calls?';

  @override
  String get sessionVoiceMicExplainBody =>
      'A call lets the other side hear you, so KubeDesk needs your microphone while the call is on. Next, the system asks you to confirm.';

  @override
  String get sessionVoiceMicContinue => 'Continue';

  @override
  String get sessionVoiceMicNotNow => 'Not now';

  @override
  String get sessionVoiceMicDeniedTitle => 'Microphone access is off';

  @override
  String get sessionVoiceMicDeniedBodyAndroid =>
      'KubeDesk is not allowed to use the microphone. Open the app settings, go to Permissions > Microphone and allow it, then try again.';

  @override
  String get sessionVoiceMicDeniedBodyIos =>
      'KubeDesk is not allowed to use the microphone. Open Settings, find KubeDesk and turn on Microphone, then try again.';

  @override
  String get sessionVoiceMicOpenSettings => 'Open settings';

  @override
  String get sessionVoiceMicSettingsFailed =>
      'Could not open the settings. Open them yourself and allow the microphone for KubeDesk.';

  @override
  String get winSessionConsole => 'Console';

  @override
  String get winSessionRdp => 'Remote Desktop';

  @override
  String get winSessionConsoleLogin => 'Console (login screen)';

  @override
  String winSessionLabel(String kind, String user) {
    return '$kind · $user';
  }

  @override
  String get winSessionDisconnectedShort => 'disconnected';

  @override
  String get winSessionPickerTitle => 'Choose a Windows session';

  @override
  String get winSessionPickerSwitchTitle => 'Switch Windows session';

  @override
  String winSessionPickerIntro(String name) {
    return '$name has more than one Windows session. Choose the one you want to see and control.';
  }

  @override
  String winSessionPickerSwitchIntro(String name) {
    return 'Choose another Windows session on $name. The picture, keyboard, files and clipboard then belong to that session.';
  }

  @override
  String get winSessionStatusActive => 'Active';

  @override
  String get winSessionStatusDisconnected => 'Disconnected';

  @override
  String winSessionLoggedOn(String time) {
    return 'Signed in $time';
  }

  @override
  String get winSessionNobody => 'Nobody is signed in';

  @override
  String get winSessionDisconnectedWhy =>
      'Disconnected, so there is no picture. It can be chosen again once the person reconnects.';

  @override
  String get winSessionCurrent => 'Current';

  @override
  String get winSessionErrDisconnected => 'That session just disconnected.';

  @override
  String get winSessionErrStale => 'The list has changed. Choose again.';

  @override
  String get winSessionErrRejected => 'The other side did not allow switching to that session.';

  @override
  String get winSessionErrBusy => 'A switch is already in progress. Try again in a moment.';

  @override
  String get winSessionErrUnavailable => 'That session cannot be used right now.';

  @override
  String get winSessionErrOther => 'Switching did not work.';

  @override
  String get winSessionMenuEntry => 'Switch Windows session';

  @override
  String get winSessionMenuEntryHint => 'Choose another sign-in on the other computer.';

  @override
  String get winSessionNoticeDisconnected =>
      'The other side\'s remote desktop disconnected. The picture is paused.';

  @override
  String get winSessionNoticeDisconnectedHint => 'It carries on by itself when they reconnect.';

  @override
  String get winSessionNoticePreparing => 'Getting that session\'s desktop ready…';

  @override
  String get sessionEndedWindowsSession => 'The Windows session you chose has ended.';

  @override
  String get sessionEndedWindowsSessionHint =>
      'The person signed out there, or the session was replaced by another sign-in. Connect again to choose a session.';

  @override
  String get winSessionWhyVoiceRdp =>
      'Voice calls do not work in a Remote Desktop session. Switch to the console session to use them.';

  @override
  String get winSessionWhyVoiceLogin =>
      'The console is at the sign-in screen. Voice calls work once somebody has signed in.';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsSectionServer => 'Server';

  @override
  String get settingsSectionAppearance => 'Appearance';

  @override
  String get settingsSectionConnection => 'Connection defaults';

  @override
  String get settingsSectionAbout => 'About';

  @override
  String get settingsServerAddress => 'Server address';

  @override
  String get settingsServerNotConfigured => 'Not configured';

  @override
  String get settingsServerChange => 'Change server…';

  @override
  String get settingsServerSetUp => 'Set up server…';

  @override
  String get settingsServerChangeTitle => 'Change server';

  @override
  String get settingsServerChanged => 'Server updated';

  @override
  String get settingsServerNote =>
      'The address is the only thing to configure; everything else is discovered from it.';

  @override
  String get settingsServerOnline => 'Online';

  @override
  String get settingsServerConnecting => 'Connecting…';

  @override
  String get settingsServerOffline => 'Offline';

  @override
  String get settingsServerError => 'Connection problem';

  @override
  String get settingsTheme => 'Theme';

  @override
  String get settingsThemeHint => 'Follow the system setting or keep a fixed look.';

  @override
  String get settingsThemeSystem => 'System';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsLanguageHint => 'Applies immediately.';

  @override
  String get settingsLanguageSystem => 'System';

  @override
  String get settingsLanguageZh => '中文';

  @override
  String get settingsLanguageEn => 'English';

  @override
  String get settingsQuality => 'Default quality';

  @override
  String get settingsQualityAuto => 'Auto';

  @override
  String get settingsQualitySpeed => 'Speed';

  @override
  String get settingsQualityBalanced => 'Balanced';

  @override
  String get settingsQualityQuality => 'Quality';

  @override
  String get settingsKeyboard => 'Keyboard mode';

  @override
  String get settingsKeyboardHint =>
      'Mapped sends the physical keys; translate sends the characters you type.';

  @override
  String get settingsKeyboardMapped => 'Mapped';

  @override
  String get settingsKeyboardTranslate => 'Translate';

  @override
  String get settingsOtpLength => 'One-time password length';

  @override
  String get settingsOtpLengthHint => 'Applies to newly generated passwords.';

  @override
  String get settingsFixedPassword => 'Fixed password';

  @override
  String get settingsFixedPasswordHint => 'Stays valid until you change or clear it.';

  @override
  String get settingsFixedPasswordIsSet => 'Set';

  @override
  String get settingsFixedPasswordNotSet => 'Not set';

  @override
  String get settingsFixedPasswordClearAction => 'Clear';

  @override
  String get settingsFixedPasswordClearTitle => 'Clear the fixed password?';

  @override
  String get settingsFixedPasswordClearBody =>
      'The old password stops working. Connections that are already open are not affected.';

  @override
  String get settingsFixedPasswordCleared => 'Fixed password cleared';

  @override
  String get settingsFixedPasswordSaved => 'Fixed password saved';

  @override
  String get settingsFixedPasswordDialogTitle => 'Fixed password';

  @override
  String get settingsFixedPasswordNew => 'New password';

  @override
  String get settingsFixedPasswordConfirm => 'Confirm password';

  @override
  String settingsFixedPasswordTooShort(int min) {
    return 'Use at least $min characters';
  }

  @override
  String get settingsFixedPasswordMismatch => 'The passwords do not match';

  @override
  String settingsFixedPasswordRequirement(int min) {
    return 'At least $min characters. The current password is never shown.';
  }

  @override
  String get settingsFixedPasswordRemove => 'Remove fixed password';

  @override
  String get settingsFixedPasswordKeep => 'Keep it';

  @override
  String get settingsAboutProduct => 'Product';

  @override
  String get settingsAboutVersion => 'Version';

  @override
  String get settingsAboutDeviceName => 'Device name';

  @override
  String get settingsAboutDeviceId => 'Device ID';

  @override
  String get settingsAboutNotRegistered => 'Not registered';

  @override
  String get settingsAboutPlatform => 'System';

  @override
  String get settingsAboutFingerprint => 'Device fingerprint';

  @override
  String get settingsAboutFingerprintHint =>
      'Others can compare it to be sure they reach this device.';

  @override
  String get settingsAboutDescription => 'Remote desktop for your own devices and your team.';

  @override
  String get settingsQualityHint => 'Used by new sessions; you can change it during a session.';

  @override
  String get settingsSectionTouch => 'Touch control';

  @override
  String get settingsTouchMode => 'Default touch mode';

  @override
  String get settingsPointerSpeed => 'Cursor speed';

  @override
  String get settingsPointerSpeedHint =>
      'How far the cursor travels for a finger movement in touchpad mode.';

  @override
  String settingsPointerSpeedValue(String value) {
    return '$value×';
  }

  @override
  String get settingsPointerSpeedReset => 'Reset';

  @override
  String get settingsNaturalScroll => 'Natural scrolling';

  @override
  String get settingsNaturalScrollHint =>
      'In direct tap mode, scrolling with two fingers moves the content with them, like on a phone. Turn it off for the classic mouse-wheel direction.';

  @override
  String get settingsHaptics => 'Vibration feedback';

  @override
  String get settingsHapticsHint => 'A short vibration on a long press and a right click.';

  @override
  String get settingsQualityCustom => 'Custom';

  @override
  String get settingsSectionHost => 'Share this phone';

  @override
  String get settingsExperimental => 'Experimental';

  @override
  String get settingsHostEntry => 'Let others control this phone';

  @override
  String get settingsHostEntryHint => 'Permissions, connection code and status.';

  @override
  String get settingsAboutLicenses => 'Open-source licences';

  @override
  String get settingsLockTitle => 'Settings lock';

  @override
  String get settingsLockHint =>
      'A PIN is asked for before the server, proxy, connection rules and device name are changed. It stops someone who picks up your phone from changing them; it is not strong protection.';

  @override
  String get settingsLockStatusNone => 'No PIN set';

  @override
  String get settingsLockStatusLocked => 'Locked';

  @override
  String get settingsLockStatusUnlocked => 'Unlocked';

  @override
  String settingsLockStatusUnlockedLeft(String time) {
    return 'Unlocked, $time left';
  }

  @override
  String get settingsLockSet => 'Set a PIN…';

  @override
  String get settingsLockChange => 'Change PIN…';

  @override
  String get settingsLockRemove => 'Remove PIN…';

  @override
  String get settingsLockNow => 'Lock now';

  @override
  String get settingsLockUnlock => 'Unlock';

  @override
  String get settingsLockBannerTitle => 'Settings are locked';

  @override
  String get settingsLockBannerBody => 'Enter the PIN to change protected settings.';

  @override
  String get settingsLockedBadge => 'Locked';

  @override
  String get settingsLockUnlockTitle => 'Enter the PIN';

  @override
  String get settingsLockUnlockBody =>
      'Protected settings stay open for 5 minutes after you unlock.';

  @override
  String get settingsLockPinLabel => 'PIN';

  @override
  String get settingsLockPinHelp => '4 to 12 digits';

  @override
  String get settingsLockWrong => 'That PIN is not right.';

  @override
  String get settingsLockRateLimited => 'Too many wrong attempts. Try again in about a minute.';

  @override
  String get settingsLockUnlockedToast => 'Settings unlocked';

  @override
  String get settingsLockLockedToast => 'Settings locked';

  @override
  String get settingsLockSetTitle => 'Set a PIN';

  @override
  String get settingsLockChangeTitle => 'Change the PIN';

  @override
  String get settingsLockNewPin => 'New PIN';

  @override
  String get settingsLockConfirmPin => 'Enter it again';

  @override
  String get settingsLockPinInvalid => 'Use 4 to 12 digits.';

  @override
  String get settingsLockPinMismatch => 'The two PINs do not match.';

  @override
  String get settingsLockPinSaved => 'PIN saved';

  @override
  String get settingsLockPinRemoved => 'PIN removed';

  @override
  String get settingsLockRemoveTitle => 'Remove the PIN?';

  @override
  String get settingsLockRemoveBody =>
      'Anyone who can open the app will be able to change these settings.';

  @override
  String get settingsLockRemoveAction => 'Remove PIN';

  @override
  String get settingsErrLocked => 'The settings are locked. Enter the PIN first.';

  @override
  String get settingsErrManaged => 'Your administrator controls this setting.';

  @override
  String get settingsErrInvalid => 'That value is not valid. Check it and try again.';

  @override
  String get settingsErrNetwork => 'The server cannot be reached right now.';

  @override
  String get settingsErrOffline => 'Not connected to the server.';

  @override
  String get settingsErrGeneric => 'That did not work. Please try again.';

  @override
  String get settingsAcceptTitle => 'Accepting connections';

  @override
  String get settingsAcceptFixedTitle =>
      'Fixed password connects directly; one-time passwords need confirmation';

  @override
  String get settingsAcceptFixedHint =>
      'A connection that uses the fixed password goes straight in, which suits unattended access. Anyone using a one-time password, or no password, needs you to tap Allow on this phone.';

  @override
  String get settingsAcceptRecommended => 'Recommended';

  @override
  String get settingsAcceptPasswordTitle => 'Connect directly when the password is correct';

  @override
  String get settingsAcceptPasswordHint =>
      'Neither the fixed nor the one-time password needs a confirmation. Use this only if one-time passwords go to people you trust.';

  @override
  String get settingsAcceptAlwaysTitle => 'Always ask me to confirm';

  @override
  String get settingsAcceptAlwaysHint =>
      'Every connection needs a tap on this phone, even with the right password.';

  @override
  String get settingsAcceptManaged => 'Required by your administrator';

  @override
  String get settingsHostSecTitle => 'Host security';

  @override
  String get settingsFraudTitle => 'Scam warnings';

  @override
  String get settingsFraudHint =>
      'When a device that has never connected to this phone asks to connect, you are shown a scam warning and Allow stays locked for 5 seconds. A fixed password set or changed in the last 24 hours also needs your confirmation when a new device uses it.';

  @override
  String get settingsFraudNoteTitle => 'Scam warning';

  @override
  String get settingsFraudNoteFixed =>
      'Never give your ID and this password to someone you don\'t know. People claiming to be support staff, police, a bank or a platform who ask you to set a password and read it out are almost certainly scammers.';

  @override
  String get settingsFraudNoteAccept =>
      'With this option, anyone who has the password gets in without your confirmation. Never read the password out to someone you don\'t know: people claiming to be support staff, police or a bank who ask for it are almost certainly scammers.';

  @override
  String get settingsManagedBadge => 'Set by your administrator';

  @override
  String get settingsIdleTitle => 'Disconnect when idle';

  @override
  String get settingsIdleOff => 'Off';

  @override
  String settingsIdleMinutes(String minutes) {
    return '$minutes min';
  }

  @override
  String get settingsIdleHint =>
      'End a session when the other side sends no input, clipboard, files or chat for this long. Only watching the screen counts as idle.';

  @override
  String get settingsIdleField => 'Minutes (0 turns it off)';

  @override
  String get settingsIdleInvalid => 'Enter a whole number from 0 to 1440.';

  @override
  String settingsIdleServer(String value) {
    return 'Server policy: $value';
  }

  @override
  String settingsIdleEffective(String value) {
    return 'In effect: $value';
  }

  @override
  String get settingsIdleEffectiveNote => 'When both are set, the shorter time applies.';

  @override
  String get settingsIdleNone => 'none';

  @override
  String get settingsAllowTitle => 'IP allowlist';

  @override
  String get settingsAllowOff => 'No limit';

  @override
  String settingsAllowCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entries',
      one: '1 entry',
    );
    return '$_temp0';
  }

  @override
  String get settingsAllowHint =>
      'Only controllers whose address is on the list can connect. Leave it empty for no limit.';

  @override
  String get settingsAllowWarnTitle => 'Check this before you turn it on';

  @override
  String get settingsAllowWarn =>
      'Through a server behind a reverse proxy the real source address may be unavailable, and then every connection is refused.';

  @override
  String get settingsAllowField => 'IP address or range';

  @override
  String get settingsAllowAdd => 'Add';

  @override
  String get settingsAllowInvalid =>
      'Not a valid IP address or range, for example 192.0.2.10 or 192.0.2.0/24.';

  @override
  String get settingsAllowDuplicate => 'Already on the list.';

  @override
  String get settingsAllowFull => 'The list is full (256 entries).';

  @override
  String get settingsAllowEmpty =>
      'The list is empty, so connections from any address are accepted.';

  @override
  String settingsAllowRemove(String entry) {
    return 'Remove $entry';
  }

  @override
  String get settingsAllowOnly => 'Only these addresses can connect:';

  @override
  String get settingsProxyTitle => 'Network proxy';

  @override
  String get settingsProxyOff => 'Off';

  @override
  String get settingsProxyKindNone => 'Off';

  @override
  String get settingsProxyKindSocks => 'SOCKS5';

  @override
  String get settingsProxyKindHttp => 'HTTP';

  @override
  String get settingsProxyNote =>
      'When on, connections go only through the server relay, never directly, so speed depends on the server.';

  @override
  String get settingsProxyHost => 'Proxy address';

  @override
  String get settingsProxyPort => 'Port';

  @override
  String get settingsProxyUser => 'Username (optional)';

  @override
  String get settingsProxyPassword => 'Password';

  @override
  String get settingsProxyHostRequired => 'Enter the proxy address.';

  @override
  String get settingsProxyHostInvalid => 'That address does not look right.';

  @override
  String get settingsProxyPortInvalid => 'Use a port from 1 to 65535.';

  @override
  String get settingsProxyLoginInvalid =>
      'Login not accepted: a password needs a username, an HTTP username cannot contain a colon, and a SOCKS5 login needs both parts.';

  @override
  String get settingsProxySaved => 'Proxy saved';

  @override
  String get settingsProxySavedNetwork =>
      'Proxy saved, but the server cannot be reached through it yet. Check the address, port and login.';

  @override
  String get settingsProxyInvalidArg =>
      'The proxy settings are not valid. Check them and try again.';

  @override
  String get settingsScale => 'Default view of a session';

  @override
  String get settingsScaleFit => 'Fit';

  @override
  String get settingsScaleOriginal => 'Original';

  @override
  String get settingsScaleStretch => 'Stretch';

  @override
  String get settingsScaleHint =>
      'Fit keeps the proportions, Original shows real pixels, Stretch fills the screen. Applies to sessions you open from now on; you can still change it during a session.';

  @override
  String get settingsShowCursor => 'Show cursor';

  @override
  String get settingsShowCursorHint => 'Draw the cursor on the picture.';

  @override
  String get settingsSwapButtons => 'Swap left and right mouse buttons';

  @override
  String get settingsSwapButtonsHint =>
      'Left-button actions are sent as right-button actions and the other way round.';

  @override
  String get settingsDeviceNameEdit => 'Rename device';

  @override
  String get settingsDeviceNameSheetTitle => 'Rename this device';

  @override
  String get settingsDeviceNameHint =>
      'Other people see this name in their lists. It does not change the device ID.';

  @override
  String get settingsDeviceNameInvalid =>
      'The name cannot be empty and can be at most 128 bytes (about 40 Chinese characters).';

  @override
  String get settingsDeviceNameSaved => 'Device name changed';

  @override
  String get settingsThisPhone => 'This phone';

  @override
  String get settingsFraudManaged => 'Turned off by your administrator';

  @override
  String inkClearedAll(String name) {
    return '$name cleared all ink';
  }

  @override
  String get voiceGroupActive => 'Voice in progress';

  @override
  String voiceGroupCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return '$_temp0';
  }

  @override
  String voiceGroupJoinHint(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people are',
      one: '1 person is',
    );
    return '$_temp0 in the voice call. Tap to join';
  }

  @override
  String get voiceGroupJoin => 'Join voice';

  @override
  String get voiceGroupLeave => 'Leave voice';

  @override
  String voiceGroupPanelActive(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return 'Voice call in progress, $_temp0';
  }

  @override
  String voiceGroupPanelMine(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return 'You are in the voice call, $_temp0';
  }

  @override
  String get voiceGroupPanelJoining => 'Joining the voice call…';

  @override
  String get voiceGroupLocalOut => 'This computer has not joined the voice call';

  @override
  String get voiceGroupTalking => 'Talking';

  @override
  String get voiceGroupInCall => 'In the call';

  @override
  String get voiceGroupMuted => 'Muted';

  @override
  String get voiceGroupMutedByHost => 'This computer muted your microphone';

  @override
  String get voiceGroupUnmute => 'Unmute';

  @override
  String get voiceGroupMute => 'Mute';

  @override
  String get wsEntryTitle => 'Window workspace';

  @override
  String get wsEntryHint => 'One window at a time, resized for your phone';

  @override
  String get wsExitTitle => 'Leave window workspace';

  @override
  String get wsExitHint => 'Back to the whole screen';

  @override
  String get wsModeLocked => 'The window workspace always uses touchpad gestures';

  @override
  String get wsEnterFailed => 'Couldn’t start the window workspace. Try again.';

  @override
  String get wsToolbarWindows => 'Apps and windows';

  @override
  String get wsBarPick => 'Choose a window';

  @override
  String get wsBarOriginal => 'Shown at original size';

  @override
  String wsBarSwitch(String title) {
    return 'Switch window. Now showing $title';
  }

  @override
  String get wsBarShot => 'Screenshot';

  @override
  String get wsBarLeave => 'Leave workspace';

  @override
  String get wsTargetGone => 'That window was closed. Choose another one.';

  @override
  String get wsResizeFailed => 'Can’t resize this window, so it’s shown at its original size.';

  @override
  String get wsResizeNoInput =>
      'No keyboard and mouse permission, so the window can’t be resized and is shown at its original size.';

  @override
  String get wsFocusFailed =>
      'Couldn’t bring the window to the front on the computer, but you can still see it.';

  @override
  String get wsSwitcherTitle => 'Apps and windows';

  @override
  String get wsSearchHint => 'Search windows and apps';

  @override
  String get wsSearchClear => 'Clear search';

  @override
  String get wsTabRunning => 'Running';

  @override
  String get wsTabAll => 'All apps';

  @override
  String get wsSectionWindows => 'Windows';

  @override
  String get wsSectionApps => 'Apps';

  @override
  String wsWindowCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count windows',
      one: '1 window',
    );
    return '$_temp0';
  }

  @override
  String get wsNoWindows => 'No open windows';

  @override
  String get wsMinimized => 'Minimized';

  @override
  String get wsCurrent => 'Current';

  @override
  String get wsRunningTag => 'Running';

  @override
  String get wsUntitled => 'Untitled window';

  @override
  String get wsOtherApp => 'Other';

  @override
  String get wsEmptyRunningTitle => 'No apps are running';

  @override
  String get wsEmptyRunningHint => 'Open one from All apps.';

  @override
  String get wsEmptyAllTitle => 'No apps to open';

  @override
  String get wsEmptyAllHint => 'The computer didn’t list any apps.';

  @override
  String wsEmptySearchTitle(String query) {
    return 'Nothing matches “$query”';
  }

  @override
  String get wsEmptySearchHint => 'Try the name, its pinyin or the first letters of the pinyin.';

  @override
  String get wsLoadFailedTitle => 'Couldn’t load the apps and windows';

  @override
  String get wsLoadFailedStale => 'Couldn’t refresh. Showing the last list.';

  @override
  String get wsViewOnlyNote =>
      'Keyboard and mouse aren’t allowed right now. You can switch windows, but not open, create, close or quit.';

  @override
  String wsActionOpen(String name) {
    return 'Open $name';
  }

  @override
  String get wsActionNewWindow => 'New window';

  @override
  String get wsActionNewWindowHint => 'Not every app supports this';

  @override
  String get wsActionCloseWindow => 'Close window';

  @override
  String wsActionQuitApp(String app) {
    return 'Quit $app';
  }

  @override
  String wsActionMore(String name) {
    return 'More for $name';
  }

  @override
  String wsQuitTitle(String app) {
    return 'Quit $app?';
  }

  @override
  String get wsQuitBody =>
      'The app may ask whether to save changes. You’ll need to answer on the screen.';

  @override
  String get wsQuitConfirm => 'Quit app';

  @override
  String get wsFailUnsupported => 'The computer doesn’t support this.';

  @override
  String get wsFailNewWindow => 'This app doesn’t support new windows. Not every app does.';

  @override
  String get wsFailPermission => 'Not allowed: the computer hasn’t granted keyboard and mouse.';

  @override
  String get wsFailWindowGone => 'That window no longer exists.';

  @override
  String get wsFailAppGone => 'That app can’t be found any more.';

  @override
  String get wsFailSystem =>
      'The computer’s system refused this. You may need to allow it on the computer first.';

  @override
  String get wsFailInvalid => 'The request wasn’t accepted. Refresh the list and try again.';

  @override
  String get wsFailBusy => 'The computer is busy. Try again in a moment.';

  @override
  String get wsFailConfirm => 'This needs your confirmation first.';

  @override
  String get wsFailUnavailable => 'The workspace isn’t available right now. Check the connection.';

  @override
  String get wsFailTimeout => 'The computer didn’t answer in time. Try again.';

  @override
  String get wsFailClipboard => 'The computer hasn’t allowed writing to its clipboard.';

  @override
  String get wsFailZoom => 'This app can’t be zoomed from here.';

  @override
  String get wsShotTitle => 'Screenshot';

  @override
  String get wsShotToPhone => 'Save to Photos';

  @override
  String get wsShotToPhoneHint => 'A full-size PNG of this window';

  @override
  String get wsShotToClipboard => 'Put on the computer’s clipboard';

  @override
  String get wsShotToClipboardHint => 'Paste it into any app on the computer';

  @override
  String get wsShotWorking => 'Taking a screenshot…';

  @override
  String get wsShotSaved => 'Saved to Photos';

  @override
  String get wsShotCopied => 'Put on the computer’s clipboard';

  @override
  String get wsShotNoWindow => 'Choose a window first.';

  @override
  String get wsShotFailed => 'Couldn’t take the screenshot.';

  @override
  String get wsShotSaveFailed => 'Couldn’t save the screenshot.';

  @override
  String get wsShotNoSpace => 'Not enough storage on this phone.';

  @override
  String get wsShotDeniedTitle => 'Can’t save to Photos';

  @override
  String get wsShotDeniedIos =>
      'KubeDesk isn’t allowed to add photos. Open Settings, choose KubeDesk, then Photos, allow adding photos, and try again.';

  @override
  String get wsShotDeniedAndroid =>
      'KubeDesk isn’t allowed to save to your gallery. Open Settings, choose Apps, then KubeDesk, then Permissions, allow access to photos or storage, and try again.';

  @override
  String get wsZoomIn => 'Bigger text';

  @override
  String get wsZoomOut => 'Smaller text';

  @override
  String wsZoomLevel(String level) {
    return 'Zoom level $level';
  }

  @override
  String get wsZoomRestore => 'Restore original size';

  @override
  String get wsVirtualFallback =>
      'This computer’s virtual display isn’t available, so windows are resized directly instead.';
}
