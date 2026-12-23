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
  String get signInServerNote =>
      'This is the server from Settings. Change it there if it is not yours.';

  @override
  String get signInNoAccountNote =>
      'Don\'t have an account? KubeDesk servers don\'t offer self-service sign-up. Accounts are created by the server administrator. You can still connect with an ID and password without signing in.';

  @override
  String get signInNoServerTitle => 'Set up a server first';

  @override
  String get signInNoServerBody => 'Signing in needs the address of your server.';

  @override
  String get signInOpenSettings => 'Open settings';

  @override
  String get signInHttpTitle => 'This connection does not use https';

  @override
  String get signInHttpBody => 'Use it only on a local or private network.';

  @override
  String get signInUsername => 'User name';

  @override
  String get signInPassword => 'Password';

  @override
  String get signInCodeTitle => 'Enter the verification code';

  @override
  String signInCodeBody(String user) {
    return '$user uses two-step verification. Open your authenticator app and enter the 6-digit code.';
  }

  @override
  String get signInCodeLabel => 'Verification code';

  @override
  String get signInCodeVerify => 'Verify';

  @override
  String get signInCodeBusy => 'Verifying…';

  @override
  String get signInErrorCredentialsTitle => 'Wrong user name or password';

  @override
  String get signInErrorCredentialsBody => 'Check them and try again.';

  @override
  String get signInErrorCodeTitle => 'The code is wrong or has expired';

  @override
  String get signInErrorCodeBody => 'Enter the current 6-digit code from your authenticator app.';

  @override
  String get signInErrorNetworkTitle => 'Can\'t reach the server';

  @override
  String get signInErrorNetworkBody =>
      'Check your network connection and the server address in Settings.';

  @override
  String get signInErrorInsecureTitle => 'Signing in over plain http is refused';

  @override
  String get signInErrorInsecureBody =>
      'This server is outside a local or private network. Use an https address instead.';

  @override
  String get signInChangeServer => 'Change server in Settings';

  @override
  String get signInErrorForbiddenTitle => 'This account can\'t sign in here';

  @override
  String get signInErrorForbiddenBody => 'Ask the administrator of the server for access.';

  @override
  String get signInErrorUnknownTitle => 'Couldn\'t sign in';

  @override
  String signInErrorUnknownBody(String code) {
    return 'Something went wrong ($code). Try again.';
  }

  @override
  String get accountSectionTitle => 'Account';

  @override
  String get accountRestoring => 'Restoring your account…';

  @override
  String get accountSignedOutTitle => 'Not signed in';

  @override
  String get accountSignedOutHint =>
      'Accounts are created by the server administrator. Sign in to see your devices and address books on the home page, and to create guest links.';

  @override
  String get accountAdminPill => 'Administrator';

  @override
  String get accountTotpPill => 'Two-step verification on';

  @override
  String get accountSignOutAction => 'Sign out';

  @override
  String get accountSigningOut => 'Signing out…';

  @override
  String accountSignedInToast(String name) {
    return 'Signed in as $name';
  }

  @override
  String get accountSignedOutToast => 'Signed out';

  @override
  String get accountSignOutFailed => 'Couldn\'t sign out. Check your network and try again.';

  @override
  String get accountMenuSettings => 'Account settings';

  @override
  String accountMenuTooltip(String name) {
    return 'Account: $name';
  }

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
  String get twoStepScanBody =>
      'Scan the QR code with an authenticator app, such as Google Authenticator, Microsoft Authenticator or 1Password.';

  @override
  String get twoStepManualHint =>
      'Can\'t scan? In your authenticator app choose “Enter a setup key” and type this key.';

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
  String get myDevicesTab => 'My devices';

  @override
  String get addressBookTab => 'Address books';

  @override
  String get myDevicesSignedOutLead => 'You can connect by ID without signing in.';

  @override
  String get myDevicesSignedOutNote =>
      'Accounts are created by the server administrator. Sign in to sync your device list.';

  @override
  String get myDevicesRefreshing => 'Refreshing…';

  @override
  String get myDevicesLoading => 'Loading your devices…';

  @override
  String get myDevicesErrorTitle => 'Couldn\'t load your devices';

  @override
  String get myDevicesErrorBody => 'Check the connection to the server, then try again.';

  @override
  String get myDevicesEmptyTitle => 'No devices yet';

  @override
  String get myDevicesEmptyBody => 'Devices linked to this account appear here.';

  @override
  String get myDevicesThisComputer => 'This device';

  @override
  String get myDevicesThisComputerTip => 'This is the computer you are using.';

  @override
  String get myDevicesOnline => 'Online';

  @override
  String get myDevicesOffline => 'Offline';

  @override
  String get myDevicesOfflineTip => 'Device is offline';

  @override
  String myDevicesLastSeen(String time) {
    return 'Last seen $time';
  }

  @override
  String get myDevicesConnect => 'Connect';

  @override
  String myDevicesShowAll(int count) {
    return 'Show all $count';
  }

  @override
  String get myDevicesShowLess => 'Show less';

  @override
  String get addressBookSelect => 'Choose address book';

  @override
  String get addressBookNew => 'New address book';

  @override
  String get addressBookNameLabel => 'Name';

  @override
  String get addressBookNameHint => 'For example, Office';

  @override
  String get addressBookNameRequired => 'Enter a name.';

  @override
  String get addressBookCreate => 'Create';

  @override
  String get addressBookDelete => 'Delete this address book';

  @override
  String addressBookDeleteTitle(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get addressBookDeleteBody =>
      'The address book and its entries are removed from your account. The devices themselves are not affected.';

  @override
  String get addressBookNoBooksTitle => 'No address books yet';

  @override
  String get addressBookNoBooksBody =>
      'Group the devices you use often, then connect with one click.';

  @override
  String get addressBookCreateFirst => 'Create address book';

  @override
  String get addressBookEmptyTitle => 'This address book has no devices yet';

  @override
  String get addressBookEmptyBody => 'Add a device ID to keep it at hand.';

  @override
  String get addressBookLoadErrorTitle => 'Couldn\'t load the address books';

  @override
  String get addressBookAddDevice => 'Add device';

  @override
  String get addressBookAddAction => 'Add';

  @override
  String get addressBookEditTitle => 'Edit device';

  @override
  String get addressBookEdit => 'Edit';

  @override
  String get addressBookRemove => 'Remove';

  @override
  String addressBookRemoveTitle(String name) {
    return 'Remove “$name”?';
  }

  @override
  String get addressBookRemoveBody =>
      'It is removed from this address book only. The device itself is not affected.';

  @override
  String get addressBookMore => 'More actions';

  @override
  String get addressBookConnect => 'Connect';

  @override
  String get addressBookDeviceIdLabel => 'Device ID';

  @override
  String get addressBookDeviceIdRequired => 'Enter the device ID.';

  @override
  String get addressBookAliasLabel => 'Alias (optional)';

  @override
  String get addressBookTagsLabel => 'Tags (optional)';

  @override
  String get addressBookTagsHint => 'Separate with commas, e.g. work, windows';

  @override
  String get addressBookNoteLabel => 'Note (optional)';

  @override
  String get addressBookNoPasswords => 'Passwords are never saved in address books.';

  @override
  String get addressBookExists => 'This device is already in the address book.';

  @override
  String get addressBookInvalid => 'Check the details and try again.';

  @override
  String get addressBookFailed => 'Couldn\'t update the address book. Try again.';

  @override
  String get annotateEntry => 'Annotate';

  @override
  String get annotateEntryHint => 'Draw on the other screen to show what you mean';

  @override
  String get annotateExit => 'Close annotation';

  @override
  String get annotateExitHint =>
      'Your marks go away and the mouse controls the other computer again';

  @override
  String get annotateUnavailable =>
      'The other side cannot take annotations right now. Try again in a moment.';

  @override
  String get annotateBarLabel => 'Annotation tools';

  @override
  String get annotateToolPen => 'Pen';

  @override
  String get annotateToolHighlighter => 'Highlighter';

  @override
  String get annotateToolArrow => 'Arrow';

  @override
  String get annotateToolRectangle => 'Rectangle';

  @override
  String get annotateToolEraser => 'Eraser';

  @override
  String get annotateToolEraserHint => 'Removes the whole stroke it touches';

  @override
  String get annotateClear => 'Clear whiteboard';

  @override
  String get annotateClearHint =>
      'Removes every mark on the other screen, including other people\'s';

  @override
  String get annotateClearMenu => 'Clear ink';

  @override
  String get annotateClearMenuHint => 'Clear your own ink or everyone\'s';

  @override
  String get annotateClearMine => 'Clear my ink';

  @override
  String get annotateClearMineHint => 'Removes only what you drew';

  @override
  String get annotateClearAll => 'Clear all ink';

  @override
  String get annotateClearAllHint => 'Removes everyone\'s ink, including other people\'s';

  @override
  String annotateClearAllOther(String name) {
    return 'Only $name, who is operating, and this computer can clear all ink';
  }

  @override
  String get annotateClearAllLocal => 'This computer is in use. Only it can clear all ink';

  @override
  String get annotateClearAllIdle => 'Nobody is operating. Take control to clear all ink';

  @override
  String get annotateColorMine => 'My color';

  @override
  String get annotateColorRed => 'Red';

  @override
  String get annotateColorYellow => 'Yellow';

  @override
  String get annotateColorGreen => 'Green';

  @override
  String get annotateColorBlue => 'Blue';

  @override
  String get annotateColorWhite => 'White';

  @override
  String get annotateWidthThin => 'Thin';

  @override
  String get annotateWidthMedium => 'Medium';

  @override
  String get annotateWidthThick => 'Thick';

  @override
  String annotateFade(int seconds) {
    return 'Fade after $seconds s';
  }

  @override
  String annotateFadeHint(int seconds) {
    return 'A mark disappears by itself $seconds seconds after you finish it';
  }

  @override
  String get annotateCloseLabel => 'Close';

  @override
  String get annotateCloseTip => 'Close annotation and remove your marks (Esc)';

  @override
  String get annotateNoticeCleared =>
      'The other side cleared the whiteboard. Annotation is closed.';

  @override
  String get annotateNoticeClosed => 'The other side closed annotation, so it is closed here too.';

  @override
  String get annotateNoticeRevoked =>
      'You are no longer allowed to annotate. Annotation is closed.';

  @override
  String get annotateNoticeFailed =>
      'Your marks could not be sent, so the other side may not see them.';

  @override
  String get annotateNoticeClearDenied =>
      'Only whoever is operating, and this computer, can clear all ink.';

  @override
  String get annotateNoticeDismiss => 'Dismiss';

  @override
  String inkClearedAll(String name) {
    return '$name cleared all ink';
  }

  @override
  String hostAnnotationTitle(String name) {
    return '$name is annotating';
  }

  @override
  String hostAnnotationTitleMany(String name, int others) {
    return '$name and $others more are annotating';
  }

  @override
  String get hostAnnotationHint => 'Their marks show on this screen. Clicks go through them.';

  @override
  String get hostAnnotationClear => 'Clear everyone\'s ink';

  @override
  String get hostAnnotationClearHint =>
      'Removes everyone\'s ink from this screen. They can keep drawing.';

  @override
  String get hostAnnotationClearShort => 'Clear all';

  @override
  String get hostAnnotationClose => 'Close annotation';

  @override
  String get hostAnnotationCloseShort => 'Close';

  @override
  String get hostAnnotationCloseHint =>
      'Removes everyone\'s ink and stops annotation in the connections running now. A new connection asks again.';

  @override
  String get hostAnnotationFailed => 'That did not work. Try again.';

  @override
  String appFilesDropCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Drop $count items',
      one: 'Drop 1 item',
    );
    return '$_temp0';
  }

  @override
  String get appFilesDropDenied => 'File drop needs remote input, file and clipboard access.';

  @override
  String appFilesDropMissing(String missing) {
    return 'The other computer has not allowed $missing, so files cannot be dropped here.';
  }

  @override
  String get appFilesDropJoin => ', ';

  @override
  String get appFilesUploading => 'Sending files…';

  @override
  String get appFilesPasted => 'Files pasted into the remote app.';

  @override
  String get appFilesDropFailed => 'Could not paste the dropped files.';

  @override
  String get appWindowFrontmost => 'In front';

  @override
  String get appWindowUntitled => 'Untitled window';

  @override
  String get windowPickerTitle => 'Choose windows to open';

  @override
  String windowPickerIntro(String app) {
    return 'Choose which $app windows to open here. The ones you leave out stay where they are on the other computer.';
  }

  @override
  String get windowPickerNewWindow => 'Open a new window';

  @override
  String get windowPickerNewWindowHint =>
      'Created on the other computer. The windows it already has stay where they are.';

  @override
  String get windowPickerExisting => 'Windows on the other computer (any number)';

  @override
  String get windowPickerRemember => 'Remember my choice';

  @override
  String get windowPickerOpen => 'Open';

  @override
  String get windowPickerEmptyTitle => 'No windows to open';

  @override
  String get windowPickerEmptyBody => 'The app has no window open on the other computer.';

  @override
  String appWindowOpeningLabel(String app) {
    return 'Opening a window of $app';
  }

  @override
  String get appWindowOpeningSlow =>
      'The other computer is slow to respond. Waiting for the picture…';

  @override
  String get appWindowOpeningFailed => 'This window could not be opened';

  @override
  String get appIslandNewWindow => 'Open a new window';

  @override
  String get appIslandNewWindowHint =>
      'Creates a window on the other computer and brings it here. The windows it already has stay where they are.';

  @override
  String appIslandOtherWindows(int count) {
    return 'Other windows ($count)';
  }

  @override
  String appWindowOpenFailed(String reason) {
    return 'Could not open the window: $reason';
  }

  @override
  String get appWindowOpeningMore => 'Opening the window…';

  @override
  String get appWindowFailNotFound => 'This window could not be found';

  @override
  String get appWindowFailCapture => 'The other computer cannot capture this window';

  @override
  String get appWindowFailEncode => 'The other computer cannot encode this window';

  @override
  String get appWindowFailDecode => 'The picture of this window cannot be decoded here';

  @override
  String get appWindowFailTexture => 'The picture of this window cannot be shown';

  @override
  String get appWindowFailUnavailable => 'The picture of this window is not available right now';

  @override
  String get appIslandLabel => 'Window controls';

  @override
  String appIslandStatusSharp(int fps) {
    return '$fps fps · Sharp';
  }

  @override
  String appIslandStatusBackground(int fps) {
    return '$fps fps · Background';
  }

  @override
  String appIslandStatusHidden(int fps) {
    return '$fps fps · Hidden';
  }

  @override
  String get appIslandStatusWaiting => 'Waiting for picture';

  @override
  String get appIslandStatusNoPicture => 'No picture';

  @override
  String get appIslandStatusPoor => 'Poor connection';

  @override
  String get appIslandStatusReconnecting => 'Reconnecting…';

  @override
  String get appIslandStatusLost => 'Disconnected';

  @override
  String get appIslandHintMove => 'Hold to move the window, click to expand';

  @override
  String get appIslandHintClick => 'Click to expand';

  @override
  String get appIslandHintMaximize => 'Hold to move the window, double-click to maximize';

  @override
  String get appIslandHintRestore => 'Hold to move the window, double-click to restore';

  @override
  String get appIslandMore => 'More';

  @override
  String get appIslandMoreHint => 'Press Ctrl+Alt+Shift+T to open this menu from the keyboard.';

  @override
  String get appIslandCloseHint =>
      'Only closes this window. The app keeps running on the other computer.';

  @override
  String get appIslandRefresh => 'Refresh picture';

  @override
  String get appIslandRefreshHint => 'Ask the other computer to send the whole picture again.';

  @override
  String get appIslandStyle => 'Island style';

  @override
  String get appIslandStyleCapsule => 'Capsule';

  @override
  String get appIslandStyleBar => 'Thin bar';

  @override
  String get appIslandPosition => 'Island position';

  @override
  String get appIslandDockLeft => 'Left';

  @override
  String get appIslandDockCenter => 'Center';

  @override
  String get appIslandDockRight => 'Right';

  @override
  String appIslandCloseAll(String app) {
    return 'Close all $app windows';
  }

  @override
  String get appIslandCloseAllHint =>
      'Closes every window of this app here. The app keeps running on the other computer, and its windows go back to its screen.';

  @override
  String appIslandQuit(String app) {
    return 'Quit $app';
  }

  @override
  String get appIslandQuitHint =>
      'Quits the app on the other computer, as Cmd+Q does there. If there is unsaved work, the app asks about it itself.';

  @override
  String appIslandMeasuredFps(int fps) {
    return 'Actual $fps fps';
  }

  @override
  String get sessionPermView => 'View screen';

  @override
  String get sessionPermInput => 'Keyboard and mouse';

  @override
  String get sessionPermClipboardRead => 'Read clipboard';

  @override
  String get sessionPermClipboardWrite => 'Write clipboard';

  @override
  String get sessionPermFileRead => 'Read files';

  @override
  String get sessionPermFileWrite => 'Write files';

  @override
  String get sessionPermAnnotation => 'Annotations';

  @override
  String get sessionPermAudio => 'Audio';

  @override
  String get sessionPermRestart => 'Lock, sign out, restart';

  @override
  String get sessionPermPrivacy => 'Privacy mode';

  @override
  String get sessionPermChat => 'Chat';

  @override
  String get sessionPermTerminal => 'Terminal';

  @override
  String get sessionPermTunnel => 'Port forwarding';

  @override
  String get cameraMenuEntry => 'View camera';

  @override
  String get cameraMenuEntryHint => 'Look at a camera of the other computer in a tab of its own.';

  @override
  String get cameraMenuEntryOpen => 'The camera is open in its own tab. Press to go there.';

  @override
  String cameraTabTitle(String name) {
    return 'Camera · $name';
  }

  @override
  String cameraDeviceFallback(int number) {
    return 'Camera $number';
  }

  @override
  String cameraPickerTitle(String name) {
    return 'Camera of $name';
  }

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
  String get cameraPageEndedTitle => 'The connection ended';

  @override
  String get cameraPageEndedBody => 'The camera cannot be seen any more. You can close this tab.';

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
  String get chatEmptyTitle => 'No messages yet';

  @override
  String get chatEmptyBody => 'Messages sent here are only seen by the other side of this session.';

  @override
  String get chatComposerHint => 'Write a message…';

  @override
  String get chatComposerShortcut => 'Enter to send, Shift+Enter for a new line';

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
  String chatIncomingPreview(String name, String text) {
    return '$name: $text';
  }

  @override
  String get chatIncomingOpen => 'Open chat';

  @override
  String get chatGroupTitle => 'Group chat';

  @override
  String chatGroupLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return 'Group chat, $_temp0';
  }

  @override
  String get chatGroupEmptyBody => 'Messages here go to everyone connected to this computer.';

  @override
  String get chatBeforeJoin => 'Messages from before you joined are not shown';

  @override
  String get chatRateLimited => 'Sending too fast. Try again in a moment.';

  @override
  String get collabButtonLabel => 'Participants';

  @override
  String collabButtonTip(int count) {
    return 'Participants: $count\nYou are the first avatar';
  }

  @override
  String collabPanelTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return 'Collaboration · $_temp0';
  }

  @override
  String get collabYouTag => 'You';

  @override
  String get collabRoleOperating => 'Operating';

  @override
  String get collabRoleLocked => 'Locked control';

  @override
  String get collabRoleViewing => 'Viewing';

  @override
  String get collabRoleLocal => 'This computer';

  @override
  String get collabRoleLocalOperating => 'This computer · operating';

  @override
  String get collabRoleAgent => 'Agent';

  @override
  String get collabRoleAgentOperating => 'Agent · operating';

  @override
  String get collabRoleRequesting => 'Asking for control';

  @override
  String collabAvatarLabel(String name, String role) {
    return '$name, $role';
  }

  @override
  String collabStackLabel(String names) {
    return 'Participants: $names';
  }

  @override
  String collabStackMore(int count) {
    return 'and $count more';
  }

  @override
  String collabStatusOperating(String name) {
    return '$name is operating';
  }

  @override
  String collabStatusLocked(String name) {
    return '$name locked control';
  }

  @override
  String get collabStatusLocal => 'This computer is in use';

  @override
  String get collabMineLocked => 'You locked your control';

  @override
  String get collabLockMine => 'Lock my control';

  @override
  String get collabUnlockMine => 'Unlock';

  @override
  String get collabGiveBack => 'Give control back';

  @override
  String get collabRequest => 'Request control';

  @override
  String get collabTakeControl => 'Take control';

  @override
  String get collabCancelRequest => 'Cancel';

  @override
  String collabWaiting(String name) {
    return 'Waiting for $name to agree…';
  }

  @override
  String get collabHintMineAuto => 'You are operating. Others can take over once you pause.';

  @override
  String get collabHintMineLocked => 'Your control is locked. Others can only ask you for it.';

  @override
  String get collabHintOperatorAuto => 'Once they pause, click the picture to take over.';

  @override
  String collabHintLocked(String name) {
    return '$name locked control. They have to agree before you can operate.';
  }

  @override
  String get collabHintLocal =>
      'The person at this computer is using it. Remote control is paused and resumes once they stop.';

  @override
  String get collabHintIdle => 'Nobody is operating right now.';

  @override
  String get collabHintNoInput => 'You can watch and point, but not operate.';

  @override
  String get collabActionFailed => 'That did not work. Try again.';

  @override
  String collabRequestCard(String name) {
    return '$name requests control';
  }

  @override
  String get collabRequestCardHint => 'If you allow it, you stop operating.';

  @override
  String get collabAllow => 'Allow';

  @override
  String get collabDecline => 'Decline';

  @override
  String collabRequestRejected(String name) {
    return '$name declined your request';
  }

  @override
  String get collabYouAreOperating => 'You are operating now';

  @override
  String collabJoinedOne(String name) {
    return '$name joined';
  }

  @override
  String collabJoinedTwo(String first, String second) {
    return '$first and $second joined';
  }

  @override
  String collabJoinedMany(String first, String second, int rest) {
    String _temp0 = intl.Intl.pluralLogic(
      rest,
      locale: localeName,
      other: '$rest others',
      one: '1 other',
    );
    return '$first, $second and $_temp0 joined';
  }

  @override
  String collabLeftOne(String name) {
    return '$name left';
  }

  @override
  String collabLeftTwo(String first, String second) {
    return '$first and $second left';
  }

  @override
  String collabLeftMany(String first, String second, int rest) {
    String _temp0 = intl.Intl.pluralLogic(
      rest,
      locale: localeName,
      other: '$rest others',
      one: '1 other',
    );
    return '$first, $second and $_temp0 left';
  }

  @override
  String collabBlockedOperating(String name) {
    return '$name is operating · click after they pause to take over';
  }

  @override
  String get collabBlockedLocal => 'This computer is in use · click after they pause to take over';

  @override
  String collabBlockedLocked(String name) {
    return '$name locked control';
  }

  @override
  String get collabBlockedWaiting => 'Request sent';

  @override
  String collabPointerOnDisplay(String name, int number) {
    return '$name on display $number';
  }

  @override
  String get collabCursorOwnerLocal => 'This computer';

  @override
  String get collabRestrictedWhy =>
      'While several people are connected, whoever is operating uses this.';

  @override
  String collabPowerOthers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count other people',
      one: '1 other person',
    );
    return 'This disconnects $_temp0.';
  }

  @override
  String collabActionMatchWindow(String name) {
    return '$name changed window matching';
  }

  @override
  String collabActionVirtualDisplay(String name) {
    return '$name changed the virtual displays';
  }

  @override
  String collabActionSwitchDirection(String name) {
    return '$name swapped the control direction';
  }

  @override
  String collabActionLockScreen(String name) {
    return '$name locked the screen';
  }

  @override
  String collabActionLogout(String name) {
    return '$name signed the computer out';
  }

  @override
  String collabActionRestart(String name) {
    return '$name restarted the computer';
  }

  @override
  String get hostCollabReclaim => 'Take back';

  @override
  String get hostCollabReclaimTip => 'Take control back to this computer';

  @override
  String get hostCollabUnlock => 'Unlock';

  @override
  String get hostCollabUnlockTip => 'Let others take over once they pause';

  @override
  String get hostCollabTransfer => 'Hand over';

  @override
  String hostCollabTransferTip(String name) {
    return 'Hand control to $name';
  }

  @override
  String get hostCollabTransferNoInput => 'This person is not allowed to operate';

  @override
  String get hostCollabActionFailed => 'That did not work. Try again.';

  @override
  String hostCollabOnlineOne(String name) {
    return '$name is already controlling this computer';
  }

  @override
  String hostCollabOnlineTwo(String first, String second) {
    return '$first and $second are already controlling this computer';
  }

  @override
  String hostCollabOnlineMany(String first, String second, int rest) {
    String _temp0 = intl.Intl.pluralLogic(
      rest,
      locale: localeName,
      other: '$rest others',
      one: '1 other',
    );
    return '$first, $second and $_temp0 are already controlling this computer';
  }

  @override
  String get hostCollabOnlineHint =>
      'The new person starts by watching, and can take over once whoever is operating pauses. You can take control back in the control window at any time.';

  @override
  String get collabPlatformCli => 'Command line';

  @override
  String get collabYouFirst => 'You are the first avatar';

  @override
  String get collabPanelTitleName => 'Collaboration';

  @override
  String collabPanelCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return '$_temp0';
  }

  @override
  String hostCollabStatusOperating(String name) {
    return '$name is operating';
  }

  @override
  String hostCollabStatusLocked(String name) {
    return '$name locked control';
  }

  @override
  String get hostCollabStatusLocal => 'This computer is in use';

  @override
  String get hostCollabStatusIdle => 'Nobody is operating';

  @override
  String hostCollabCount(int count) {
    return '$count connected';
  }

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
      'The app didn\'t finish starting. Try again; if it keeps failing, quit and reopen the app.';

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
  String get connectStageWaitingHint => 'Ask the person at that computer to click Allow.';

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
  String connectTabPasswordWhy(String peer) {
    return '$peer uses a password to check that you are allowed in. It is only used for that check and is never sent as plain text.';
  }

  @override
  String get connectTabPasswordRetry =>
      'Check for typos and try again. One-time passwords can change, so ask for the current one if you are unsure.';

  @override
  String connectTabKeyWhat(String product, String peer) {
    return '$product keeps the security key of every device you connect to, much like an ID card. This time $peer showed a different one.';
  }

  @override
  String get connectTabKeyReasonsTitle => 'Possible reasons';

  @override
  String connectTabKeyReasonCommon(String product) {
    return 'Most often: the device was reinstalled, or $product was reset on it.';
  }

  @override
  String get connectTabKeyReasonDanger =>
      'Rarely, but serious: someone is posing as the device to watch what you do.';

  @override
  String get connectTabKeyHowTitle => 'How to tell';

  @override
  String get connectTabKeyHow =>
      'Reach the owner by phone or in person, not through this connection, and ask whether the device was reinstalled or reset. If they cannot say for sure, do not connect.';

  @override
  String get connectTabCloseTab => 'Close tab';

  @override
  String get connectTabDetails => 'Technical details';

  @override
  String get connectTabDetailsHint => 'Useful if you ask for help.';

  @override
  String get connectTabDetailCode => 'Error code';

  @override
  String get connectTabDetailReason => 'Reason';

  @override
  String get connectTabDetailMessage => 'Message';

  @override
  String get connectTabDetailCopy => 'Copy details';

  @override
  String get connectTabSasTitle => 'Check the security code';

  @override
  String connectTabSasHint(String peer) {
    return '$peer shows a security code in its approval window too. The two codes must match exactly. If they do not, someone may be listening in: cancel the connection.';
  }

  @override
  String get connectBoxListLabel => 'Matching devices';

  @override
  String get connectBoxSourceId => 'ID';

  @override
  String get connectBoxSourceAlias => 'Alias';

  @override
  String get connectBoxSourceBook => 'Address book';

  @override
  String get connectBoxSourceMine => 'My device';

  @override
  String get connectBoxSourceRecent => 'Recent';

  @override
  String connectBoxCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count matching devices',
      one: '1 matching device',
    );
    return '$_temp0';
  }

  @override
  String get connectBoxKeys => '↑↓ choose · ↵ connect';

  @override
  String get connectBoxChooseOne => 'Several devices match. Choose one.';

  @override
  String get connectBoxPickOne => 'Not an exact match. Pick the device you mean.';

  @override
  String get connectBoxNoMatchId => 'No matching device. Enter connects with the ID you typed.';

  @override
  String get connectBoxNoMatchName => 'No matching device.';

  @override
  String connectBoxNotFound(String name) {
    return 'No device named “$name”. Check the name, or type the device ID.';
  }

  @override
  String get recentSetAlias => 'Set alias…';

  @override
  String get recentEditAlias => 'Edit alias…';

  @override
  String get recentAliasTitle => 'Alias';

  @override
  String get recentAliasLabel => 'Alias';

  @override
  String recentAliasHelper(String name, String id) {
    return 'Only kept on this computer. Leave empty to remove. Device: $name · $id';
  }

  @override
  String get recentAliasSaved => 'Alias saved';

  @override
  String get recentAliasCleared => 'Alias removed';

  @override
  String get recentAliasFailed => 'Couldn\'t save the alias. Try again.';

  @override
  String get recentAliasInvalid => 'This alias can\'t be used.';

  @override
  String get recentPinAction => 'Pin to top';

  @override
  String get recentUnpinAction => 'Unpin';

  @override
  String get recentPinned => 'Pinned';

  @override
  String get recentPinFailed => 'Couldn\'t change the pin. Try again.';

  @override
  String get recentGone => 'This entry is no longer in the list.';

  @override
  String get recentAddToBook => 'Add to address book…';

  @override
  String get addToBookTitle => 'Add to address book';

  @override
  String get addToBookChoose => 'Which address book?';

  @override
  String get addToBookNew => 'New address book';

  @override
  String get addToBookNewName => 'Name of the new address book';

  @override
  String get addToBookAlready => 'Already in this book';

  @override
  String get addToBookCreateAndAdd => 'Create and add';

  @override
  String addToBookDone(String book) {
    return 'Added to “$book”. Find it under Address books on the home page.';
  }

  @override
  String get addToBookLoadFailed => 'Couldn\'t load your address books.';

  @override
  String get addToBookSignInTitle => 'Sign in to use address books';

  @override
  String get addToBookSignInBody =>
      'Address books are kept in your account, so they follow you to every device.';

  @override
  String get addToBookSignIn => 'Sign in…';

  @override
  String get addToBookSignedOut => 'You were signed out. Sign in again to use address books.';

  @override
  String get bookFromRecent => 'Add from recent connections…';

  @override
  String get bookPickerTitle => 'Add from recent connections';

  @override
  String bookPickerSubtitle(String book) {
    return 'Adding to “$book”';
  }

  @override
  String get bookPickerEmptyTitle => 'Nothing to add';

  @override
  String get bookPickerEmptyBody =>
      'Every device you connected to recently is already in this address book.';

  @override
  String get bookPickerNoRecentBody => 'Devices you connect to show up here, ready to add.';

  @override
  String get bookPickerSelectAll => 'Select all';

  @override
  String bookPickerSelected(int count) {
    return '$count selected';
  }

  @override
  String bookPickerAdd(int count) {
    return 'Add $count';
  }

  @override
  String get bookPickerAlready => 'Already in the book';

  @override
  String get bookPickerAdded => 'Added';

  @override
  String get bookPickerFailed => 'Failed';

  @override
  String bookPickerDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Added $count devices',
      one: 'Added 1 device',
    );
    return '$_temp0';
  }

  @override
  String bookPickerPartial(int added, int failed) {
    return 'Added $added, $failed failed. Select the failed ones to try again.';
  }

  @override
  String get controlSwitchEntry => 'Swap control direction';

  @override
  String get controlSwitchEntryHint => 'Let the other side control this computer instead.';

  @override
  String get controlSwitchChecking => 'Checking…';

  @override
  String get controlSwitchWhyPeerUnsupported => 'The other side does not support swapping.';

  @override
  String get controlSwitchWhyHostUnavailable =>
      'Hosting is not running on this computer, so the other side cannot control it. Turn it on first.';

  @override
  String get controlSwitchWhyUnsupportedPlatform =>
      'Swapping works only in the desktop app on macOS and Windows.';

  @override
  String get controlSwitchWhyBusy => 'A swap request is already in progress.';

  @override
  String get controlSwitchWhyUnavailable => 'Swapping is not available right now.';

  @override
  String controlSwitchWaiting(String name) {
    return 'Waiting for $name to agree to swap. You can keep working meanwhile.';
  }

  @override
  String controlSwitchConnecting(String name) {
    return '$name agreed. Setting up the new connection…';
  }

  @override
  String controlSwitchDeclined(String name) {
    return '$name declined. This connection is unchanged.';
  }

  @override
  String controlSwitchTimedOut(String name) {
    return '$name did not answer in time. This connection is unchanged.';
  }

  @override
  String get controlSwitchFailed =>
      'The new connection could not be set up. This connection is unchanged. Try again later.';

  @override
  String get controlSwitchRequestFailed =>
      'The request could not be sent. This connection is unchanged.';

  @override
  String controlSwitchDone(String name) {
    return 'Swapped: $name now controls this computer. This window closes by itself.';
  }

  @override
  String controlSwitchNowController(String name) {
    return 'You are now controlling $name\'s computer.';
  }

  @override
  String get controlSwitchWindowTitle => 'Swap control direction';

  @override
  String get controlSwitchHeadline => 'The other side wants you to control their computer';

  @override
  String get controlSwitchFieldName => 'Name';

  @override
  String get controlSwitchIntro =>
      'They are asking to swap: now they control this computer, after agreeing you control theirs.';

  @override
  String get controlSwitchStepSee =>
      'You will see and operate their computer: screen, keyboard, mouse and clipboard.';

  @override
  String get controlSwitchStepEnd =>
      'Their control of this computer ends. The current connection closes once the new one is up.';

  @override
  String get controlSwitchStepMore =>
      'Files, audio and other permissions can be asked for in the new session as usual.';

  @override
  String get controlSwitchAgree => 'Agree and take control';

  @override
  String controlSwitchConnectingTitle(String name) {
    return 'Connecting to $name…';
  }

  @override
  String get controlSwitchConnectingBody =>
      'The new session opens by itself. Until then this computer stays as it is.';

  @override
  String get controlSwitchFailedTitle => 'Could not take control';

  @override
  String get controlSwitchFailedBody => 'This computer is still connected as before.';

  @override
  String get controlSwitchFailedReasonTimeout => 'The request ran out of time.';

  @override
  String get controlSwitchFailedReasonCredential =>
      'The one-time pass for the new connection expired or was refused.';

  @override
  String get controlSwitchFailedReasonConnection =>
      'The connection to their computer could not be set up.';

  @override
  String get controlSwitchFailedReasonOther => 'Swapping is not available right now.';

  @override
  String get deviceClaimAction => 'Add this computer to My devices';

  @override
  String get deviceClaimAdded => 'This computer is now in My devices.';

  @override
  String get deviceClaimOwnedByAnother =>
      'This computer belongs to another account. Ask an administrator.';

  @override
  String get deviceClaimPending =>
      'Can\'t reach the server. It will be added when the connection is back.';

  @override
  String get deviceClaimServiceUnavailable =>
      'This computer is hosted by the background service. Sign in at the computer to add it.';

  @override
  String get deviceClaimUnsupported =>
      'The background service on this computer is too old to add it. Update it, then retry.';

  @override
  String get deviceClaimDifferentServer =>
      'The background service is set up for a different server than this account.';

  @override
  String get deviceClaimFailed => 'Couldn\'t add this computer to My devices.';

  @override
  String get myDevicesRemove => 'Remove from My devices';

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
  String get filesPaneLocal => 'This computer';

  @override
  String filesPaneRemote(String name) {
    return 'Remote · $name';
  }

  @override
  String get filesPaneLocalShort => 'Local';

  @override
  String get filesPaneRemoteShort => 'Remote';

  @override
  String get filesColName => 'Name';

  @override
  String get filesColSize => 'Size';

  @override
  String get filesColModified => 'Modified';

  @override
  String get filesUp => 'Up one level';

  @override
  String get filesRefresh => 'Refresh';

  @override
  String get filesNewFolder => 'New folder';

  @override
  String get filesRename => 'Rename';

  @override
  String get filesDelete => 'Delete';

  @override
  String get filesOpen => 'Open';

  @override
  String get filesEditPath => 'Edit path';

  @override
  String get filesPathField => 'Folder path';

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
  String get filesUpload => 'Upload';

  @override
  String get filesUploadTooltip => 'Upload the selected items to the remote folder';

  @override
  String get filesDownload => 'Download';

  @override
  String get filesDownloadTooltip => 'Download the selected items to the local folder';

  @override
  String get filesDropToUpload => 'Drop to upload to this folder';

  @override
  String get filesDropToDownload => 'Drop to download to this folder';

  @override
  String filesDragItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
    );
    return '$_temp0';
  }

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
  String get filesOpDismiss => 'Dismiss';

  @override
  String get filesTransfers => 'Transfers';

  @override
  String get filesTransfersEmpty => 'No transfers yet';

  @override
  String get filesTransfersEmptyHint =>
      'Select items and press Upload or Download, or drag them to the other pane.';

  @override
  String get filesClearFinished => 'Clear finished';

  @override
  String get filesExpandTransfers => 'Show transfers';

  @override
  String get filesCollapseTransfers => 'Hide transfers';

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
  String followStatusFollowing(String name) {
    return 'Following $name';
  }

  @override
  String get followStatusLocal => 'Following this computer';

  @override
  String get followStatusIdle => 'The view stays put while no one is operating';

  @override
  String get followStatusMine => 'You are operating, so you are not following anyone';

  @override
  String get followStatusPaused => 'Paused because you moved the view yourself';

  @override
  String get followStatusOff => 'With this off, the view never switches by itself';

  @override
  String get followResumeShort => 'Resume';

  @override
  String followSwitched(String name, int number) {
    return 'Following $name to display $number';
  }

  @override
  String followPausedPill(String name) {
    return 'Paused following $name';
  }

  @override
  String get followResume => 'Resume following';

  @override
  String get homeThisDevice => 'This device';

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
  String get homeIdMissingHint => 'Connect to a server to get an ID for this device.';

  @override
  String get homeIdRegistering => 'Registering…';

  @override
  String get homeOtpLabel => 'One-time password';

  @override
  String get homeOtpHelp =>
      'Give it to the person who connects to this device. Refresh it to invalidate the old one.';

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
  String get homeFixedPassword => 'Fixed password';

  @override
  String get homeFixedPasswordSet => 'Set';

  @override
  String get homeFixedPasswordNotSet => 'Not set';

  @override
  String get homeFixedPasswordSetUp => 'Set up';

  @override
  String get homeFixedPasswordChange => 'Change';

  @override
  String get homeFingerprint => 'Device fingerprint';

  @override
  String get homeFingerprintCopy => 'Copy fingerprint';

  @override
  String get homePermissionTitle => 'Permissions needed';

  @override
  String get homePermissionBody =>
      'Allow screen recording and accessibility access so this computer can be viewed and controlled.';

  @override
  String get homePermissionAction => 'Grant permissions';

  @override
  String get homeConnectTitle => 'Connect to a remote device';

  @override
  String get homeConnectSubtitle =>
      'Enter the ID shown on the other computer, or a name you saved it under.';

  @override
  String get homeConnectHint => 'Remote ID or device name';

  @override
  String get homeConnectButton => 'Connect';

  @override
  String get homeConnectClear => 'Clear';

  @override
  String get homeOptionsTitle => 'Connection options';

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
  String get homeEnterHint => 'Press Enter to connect';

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
  String get privacyNoticeTitle => 'Default server and privacy';

  @override
  String get privacyNoticeBody =>
      'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. In Settings you can switch to your own server and turn off automatic update checks.';

  @override
  String get privacyNoticeDismiss => 'Got it';

  @override
  String get homeLanTitle => 'Devices on this network';

  @override
  String get homeLanScan => 'Scan';

  @override
  String get homeLanScanAgain => 'Scan again';

  @override
  String get homeLanScanning => 'Scanning…';

  @override
  String get homeLanScanningHint => 'Looking for computers on this network…';

  @override
  String get homeLanIdleHint => 'Scan to find computers on this network that you can connect to.';

  @override
  String get homeLanEmptyTitle => 'No devices found';

  @override
  String get homeLanEmptyBody =>
      'Other computers need “Visible on the local network” switched on in Settings.';

  @override
  String get homeLanErrorTitle => 'Couldn\'t scan the network';

  @override
  String get homeLanErrorBody =>
      'Check that this computer is connected to a local network, then try again.';

  @override
  String get homeLanUnsupportedBody =>
      'This computer cannot scan for devices on the local network.';

  @override
  String get homeLanConnect => 'Connect';

  @override
  String homeLanMoreAddresses(int count) {
    return '+$count more';
  }

  @override
  String get homeLanFingerprintTip => 'Fingerprint hint. It is verified when you connect.';

  @override
  String get homeWakeAction => 'Wake up (Wake-on-LAN)';

  @override
  String get homeWakeSending => 'Sending wake-up signal…';

  @override
  String homeWakeSent(String name) {
    return 'Wake-up signal sent to $name. It may take a minute to come online.';
  }

  @override
  String homeWakeNotFoundTitle(String name) {
    return 'Can\'t wake $name';
  }

  @override
  String get homeWakeNotFoundBody =>
      'Its network address isn\'t known yet. Connect to it successfully once, then wake-up will work.';

  @override
  String homeWakeFailed(String name) {
    return 'Couldn\'t send the wake-up signal to $name. Check the network and try again.';
  }

  @override
  String get homeGuestLinkHint =>
      'Guest link: you join as a guest and the other side still has to confirm.';

  @override
  String get homeGuestOptionsIgnored => 'Connection options do not apply to guest links.';

  @override
  String get connectGuestRejectedExtra => 'The link may have expired or was already used.';

  @override
  String get connectGuestFallbackLabel => 'guest link';

  @override
  String get hostWindowTitle => 'Incoming connection';

  @override
  String hostRequestHeadline(String name) {
    return '$name wants to control this computer';
  }

  @override
  String get hostFieldName => 'Name';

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
  String get hostPermissionsTitle => 'Allow';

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
      'This device has never connected to your computer before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Reject.';

  @override
  String hostBannerOne(String name) {
    return '$name is controlling this computer';
  }

  @override
  String hostBannerMany(String name, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count others',
      one: '1 other',
    );
    return '$name and $_temp0 are controlling this computer';
  }

  @override
  String get hostPillLabel => 'Being controlled';

  @override
  String hostPillLabelMany(int count) {
    return 'Being controlled · $count';
  }

  @override
  String hostConnectedFor(String duration) {
    return 'Connected for $duration';
  }

  @override
  String hostBannerDisconnectName(String name) {
    return 'Disconnect $name';
  }

  @override
  String get hostBannerSessions => 'Show sessions';

  @override
  String hostAgentCountdown(int seconds) {
    return 'Refused automatically in $seconds s';
  }

  @override
  String get hostAgentCountdownExpired => 'Time is up. The request was refused.';

  @override
  String get hostSessionsTitle => 'Controlling this computer';

  @override
  String hostSessionsSince(String time, String elapsed) {
    return 'Since $time · $elapsed';
  }

  @override
  String hostSessionsSummary(int allowed, int total) {
    return '$allowed of $total permissions on';
  }

  @override
  String get hostSessionsShowPermissions => 'Show permissions';

  @override
  String get hostSessionsHidePermissions => 'Hide permissions';

  @override
  String get hostSessionsPermissionsHint =>
      'Switch an item off to narrow access right away. You can switch back on only what you approved at the start.';

  @override
  String get hostSessionsOutsideApproved => 'Not part of what you approved';

  @override
  String get hostSessionsChangeFailed => 'Could not change this permission. Try again.';

  @override
  String get settingsAssistSection => 'Discovery and agents';

  @override
  String get settingsAssistLan => 'Visible on the local network';

  @override
  String get settingsAssistLanHint =>
      'Other KubeDesk devices on this network can find this computer. Connecting still needs your password or approval.';

  @override
  String get settingsAssistLanFailed => 'Could not change visibility on the local network.';

  @override
  String get settingsAssistAgent => 'Allow AI agents to use this computer';

  @override
  String get settingsAssistAgentHint =>
      'Off by default. Agents connect through a verified session, and you confirm sensitive actions one by one.';

  @override
  String get settingsAssistAgentOff => 'Agent access is off; agent sessions were disconnected.';

  @override
  String get settingsAssistAgentFailed => 'Could not change agent access. Try again.';

  @override
  String get settingsAssistActivityTitle => 'Recent agent activity';

  @override
  String get settingsAssistActivityEmpty => 'No agent activity yet';

  @override
  String get settingsAssistActivityAllowed => 'Allowed';

  @override
  String get settingsAssistActivityDenied => 'Denied';

  @override
  String get hostAgentPaused =>
      'Someone is using this computer. The agent\'s mouse and keyboard are paused.';

  @override
  String get hostAgentRiskTitle => 'Allow AI agents to use this computer?';

  @override
  String get hostAgentRiskIntro =>
      'An agent is a program, often driven by an AI model, that works on this computer on someone else\'s behalf. Before you allow it, know that:';

  @override
  String get hostAgentRiskSee => 'It can see your screen and everything on it.';

  @override
  String get hostAgentRiskAct =>
      'It can move the mouse, type, run commands and move files, within what you allow.';

  @override
  String get hostAgentRiskConfirm =>
      'Every sensitive action asks for your confirmation, one by one.';

  @override
  String get hostAgentRiskPause =>
      'When you use the computer yourself, the agent\'s mouse and keyboard pause automatically.';

  @override
  String get hostAgentRiskOff =>
      'You can switch this off at any time. All agent sessions then disconnect.';

  @override
  String get hostAgentRiskAllow => 'Allow agent access';

  @override
  String get hostAgentWindowTitle => 'Agent confirmation';

  @override
  String hostAgentHeadline(String agent) {
    return '$agent asks for your confirmation';
  }

  @override
  String get hostAgentFieldAction => 'Action';

  @override
  String get hostAgentFieldDetails => 'Details';

  @override
  String get hostAgentFieldRequested => 'Requested';

  @override
  String get hostAgentNoDetails => 'No details were given.';

  @override
  String get hostAgentWarning =>
      'Only allow what you recognise. The agent waits for your answer; if time runs out, the request is refused.';

  @override
  String get hostAgentDeny => 'Deny';

  @override
  String get hostAgentAllow => 'Allow';

  @override
  String get hostShareRowTitle => 'Invite a guest';

  @override
  String get hostShareRowHint => 'Create a one-time link with limited access';

  @override
  String get hostShareRowButton => 'Create link';

  @override
  String get hostShareTitle => 'Invite a guest';

  @override
  String get hostShareIntro =>
      'The guest opens the link in KubeDesk. You still approve the connection on this computer.';

  @override
  String get hostShareAccess => 'What the guest can do';

  @override
  String get hostShareValidity => 'Link valid for';

  @override
  String get hostShareFiveMinutes => '5 min';

  @override
  String get hostShareFifteenMinutes => '15 min';

  @override
  String get hostShareOneHour => '1 hour';

  @override
  String get hostShareCreate => 'Create link';

  @override
  String get hostShareCreating => 'Creating…';

  @override
  String get hostShareLink => 'Guest link';

  @override
  String get hostShareCopyLink => 'Copy link';

  @override
  String get hostShareQrLabel => 'QR code of the guest link';

  @override
  String hostShareExpiresAt(String time) {
    return 'Expires at $time';
  }

  @override
  String hostShareRemaining(String remaining) {
    return '$remaining left';
  }

  @override
  String get hostShareExpired => 'This link has expired';

  @override
  String get hostShareOnce => 'The link works once and you still have to confirm the connection.';

  @override
  String get hostShareAnother => 'Create another';

  @override
  String get hostShareGrants => 'Access given';

  @override
  String get hostShareSignInTitle => 'Sign-in required';

  @override
  String get hostShareSignInBody =>
      'Creating guest links needs a signed-in account on your server.';

  @override
  String get hostShareSignInAction => 'Sign in';

  @override
  String get hostShareFailedTitle => 'Could not create the link';

  @override
  String get hostShareFailedBody => 'Check the connection to your server, then try again.';

  @override
  String hostAppViewTitle(String app) {
    return 'Remote app in use: $app';
  }

  @override
  String hostAppViewBody(String name, int width, int height) {
    return '$name is using this app in a window of their own ($width×$height). Its windows were moved to a virtual screen and are put back when it ends.';
  }

  @override
  String hostAppViewSlim(String app, int width, int height, String name) {
    return 'Remote app in use: $app ($width×$height) · $name';
  }

  @override
  String get hostAppViewEnd => 'End';

  @override
  String get hostAppViewEndFailed => 'The remote app could not be ended. Try again.';

  @override
  String get hostCameraWindowTitle => 'Camera request';

  @override
  String get hostCameraHeadline => 'The other side will see your camera';

  @override
  String get hostCameraFieldName => 'Asked by';

  @override
  String get hostCameraFieldCamera => 'Camera';

  @override
  String get hostCameraIntro =>
      'If you allow it, they see what this camera sees until you or they close it.';

  @override
  String get hostCameraStepPicture =>
      'They get the picture only, no sound. Talking takes a separate voice call.';

  @override
  String get hostCameraStepVisible =>
      'While it is on, the control window shows a notice that you can close with one press, and the camera light turns on.';

  @override
  String get hostCameraStepAsk =>
      'They have to ask every time. Allowing now does not allow the next time.';

  @override
  String get hostCameraAllow => 'Allow viewing';

  @override
  String get hostCameraStartingTitle => 'Opening the camera…';

  @override
  String get hostCameraStartingBody =>
      'If the system asks whether KubeDesk may use the camera, choose Allow.';

  @override
  String get hostCameraFailedTitle => 'The camera could not be opened';

  @override
  String get hostCameraFailedPermission =>
      'The system has not allowed KubeDesk to use the camera. Allow it in the system settings first.';

  @override
  String get hostCameraFailedBusy =>
      'Another program is using the camera. Close it, then ask them to try again.';

  @override
  String get hostCameraFailedNotFound => 'This camera is not there any more.';

  @override
  String get hostCameraFailedOther => 'Something went wrong while opening the camera.';

  @override
  String get hostCameraFailedNote => 'They have seen nothing.';

  @override
  String get hostCameraOpenSettings => 'Open camera settings';

  @override
  String get hostCameraNoteTitle => 'Your camera is on';

  @override
  String hostCameraNoteViewedBy(String name) {
    return '$name can see what it sees right now.';
  }

  @override
  String hostCameraNoteStarting(String name) {
    return 'Opening your camera for $name…';
  }

  @override
  String hostCameraNoteSlim(String name) {
    return '$name sees your camera';
  }

  @override
  String hostCameraNoteWhich(String camera) {
    return 'Camera: $camera';
  }

  @override
  String get hostCameraClose => 'Turn off camera';

  @override
  String get hostCameraCloseFailed =>
      'The camera could not be turned off. Disconnect the session to stop it.';

  @override
  String get settingsHostSecCameraTitle => 'Allow viewing the camera when nobody is here';

  @override
  String get settingsHostSecCameraHint =>
      'On: someone who connects without anybody here to approve (a saved password, a trusted device) can turn on this computer\'s camera and see the room, with no question asked. Off (the default): every camera request needs somebody here to agree. Either way the control window shows while the camera is on and turns it off with one press.';

  @override
  String get hostElevateWindowTitle => 'Administrator access request';

  @override
  String hostElevateHeadline(String name) {
    return '$name is asking for administrator access';
  }

  @override
  String get hostElevateIntro => 'They want to use this computer with administrator rights.';

  @override
  String get hostElevateStepUac =>
      'If you allow it, Windows asks you to confirm (UAC). A standard account also needs an administrator\'s password, which only you can enter.';

  @override
  String get hostElevateStepScope =>
      'They will be able to operate administrator windows, UAC prompts and the lock screen.';

  @override
  String get hostElevateStepRestore =>
      'When you press End administrator mode or quit the app, this computer goes back to normal automatically.';

  @override
  String get hostAdminModeTitle => 'Administrator mode';

  @override
  String get hostAdminModeHint =>
      'They can operate administrator windows, UAC prompts and the lock screen.';

  @override
  String get hostAdminModeEnd => 'End administrator mode';

  @override
  String get hostAdminModeEndFailed => 'Could not end administrator mode. Try again.';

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
    return '$name was disconnected because KubeDesk quit.';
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
  String get hostPanelWindowTitle => 'Remote control active';

  @override
  String get hostPanelExpand => 'Show what they can do';

  @override
  String get hostPanelCollapse => 'Collapse';

  @override
  String get hostPanelAllowedTitle => 'They can currently';

  @override
  String get hostPanelShow => 'Show control window';

  @override
  String get hostPanelPermissionShort => 'System permission missing. Open for details.';

  @override
  String get hostPanelNeedsScreenRecording =>
      'Screen recording is not allowed on this computer, so they cannot see anything.';

  @override
  String get hostPanelNeedsAccessibility =>
      'Accessibility is not allowed on this computer, so they can watch but cannot use the keyboard or mouse.';

  @override
  String get hostPanelOpenSettings => 'Open settings';

  @override
  String get hostPanelSourceUser => 'You allowed it';

  @override
  String get hostPanelSourceAuto => 'Auto-allowed: unattended access';

  @override
  String get hostPanelSourceAutoTip =>
      'Nobody here approved this connection. It used the unattended-access password, or an administrator policy let it in.';

  @override
  String get hostPathDirect => 'Direct';

  @override
  String get hostPathRelay => 'Via relay';

  @override
  String hostTrafficLine(String sent, String received) {
    return 'Traffic (approx.): ↑ $sent  ↓ $received';
  }

  @override
  String get hostTrafficHint =>
      'Data this computer sent (↑) and received (↓) in this session. Counted after encryption, without the overhead of the connection itself, so the figure is approximate.';

  @override
  String get hostActivityInput => 'Using keyboard and mouse';

  @override
  String get hostActivityClipboard => 'Using the clipboard';

  @override
  String get hostActivityFile => 'Transferring files';

  @override
  String get hostActivityTerminal => 'Using a terminal';

  @override
  String get hostPanelTabPermissions => 'Permissions';

  @override
  String get hostPanelTabChat => 'Chat';

  @override
  String hostWorkspaceAdjusted(String title) {
    return '“$title” was resized to a phone layout. It will be restored when the controller disconnects.';
  }

  @override
  String hostWorkspaceAdjustedShort(String title) {
    return '“$title” resized for a phone. Restored on disconnect.';
  }

  @override
  String hostWorkspaceVirtual(String title) {
    return 'Using a virtual display for the phone workspace. “$title” will be restored when the controller disconnects.';
  }

  @override
  String get hostWorkspaceVirtualShort => 'Virtual display for the phone. Restored on disconnect.';

  @override
  String get hostWorkspaceAnyWindow => 'A window';

  @override
  String get hostPanelOutsideNote =>
      'Greyed-out items are outside what you approved. They need to reconnect and ask again.';

  @override
  String hostSessionsSummaryMax(int allowed, int max) {
    return '$allowed on · up to $max approved';
  }

  @override
  String hostSessionsSummaryPlain(int allowed) {
    return '$allowed on';
  }

  @override
  String hostChatOpen(String name) {
    return 'Chat with $name';
  }

  @override
  String get hostChatClose => 'Close chat';

  @override
  String hostChatUnread(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count new messages',
      one: '1 new message',
    );
    return '$_temp0';
  }

  @override
  String get hostChatEmpty => 'No messages yet. Say hello to the person controlling this computer.';

  @override
  String get hostBackendService =>
      'Hosted by the background service (sign-in screen, administrator windows and unattended access all work)';

  @override
  String get deviceUnnamed => 'Unnamed device';

  @override
  String deviceUnnamedPlatform(String platform) {
    return '$platform device';
  }

  @override
  String get hostChatGroupEmpty =>
      'No messages yet. Say hello to everyone controlling this computer.';

  @override
  String get hostChatGroupHint => 'Chat with everyone controlling this computer';

  @override
  String get hostChatGroupOpen => 'Open the group chat';

  @override
  String get hostServiceReadOnlyDifferentUser =>
      'Passwords are only shown to the account signed in at this computer';

  @override
  String get hostServiceReadOnlyVacantConsole =>
      'While nobody is signed in at the computer, only a local administrator can see the password';

  @override
  String get hostServiceReadOnlyUnavailable => 'The control panel isn\'t available right now';

  @override
  String get hostServiceSessionSelectable =>
      'When someone connects, they can choose to enter your Remote Desktop session';

  @override
  String get hostServiceInfoTitle => 'Background service and Remote Desktop';

  @override
  String get hostServiceInfoServiceHeading => 'The background service';

  @override
  String get hostServiceInfoService =>
      'This computer is hosted by the background service. Its ID and name are the same in every sign-in, and they aren\'t secret.';

  @override
  String get hostServiceInfoPasswordHeading => 'Who can see the passwords';

  @override
  String get hostServiceInfoPassword =>
      'The one-time and fixed passwords are shown only to the account signed in at the computer itself (the console). While nobody is signed in there, only a local administrator can see them.';

  @override
  String get hostServiceInfoSessionHeading => 'How others choose a session';

  @override
  String get hostServiceInfoSession =>
      'After someone connects and is verified, they can choose which signed-in session to enter: the one at the computer, or a Remote Desktop session.';

  @override
  String get hostSupportExperimentalTag => 'Experimental';

  @override
  String get hostSupportExperimentalBody =>
      'Others can connect only while this app is open. Unattended access, the lock screen and the login screen are not supported.';

  @override
  String get hostSupportServiceBody =>
      'The background service starts with this computer, so others can connect even when this app is closed. Turn on unattended access in Settings.';

  @override
  String get hostSupportServiceStoppedBody =>
      'The background service is installed but not running. For now, others can connect only while this app is open.';

  @override
  String get hostSupportConsentOnce =>
      'The first time someone connects, the system asks you to choose the screen to share and to allow control. It won’t ask again.';

  @override
  String get hostSupportConsentEachTime =>
      'Every new connection makes the system ask you to confirm sharing, so someone has to be at this computer to allow it.';

  @override
  String get hostSupportViewOnly =>
      'This computer’s desktop portal can only share the screen. Others can see it but can’t control it.';

  @override
  String get hostSupportUnavailableTitle => 'This computer can’t be controlled for now';

  @override
  String get hostSupportWaylandBody =>
      'This is a Wayland session. Sharing its screen needs the desktop portal, which isn’t supported yet. You can still control other devices.';

  @override
  String get hostSupportWaylandHow =>
      'To be controlled: sign out, then choose the X11 (Xorg) session on the login screen.';

  @override
  String get hostSupportNoDisplayBody =>
      'No display was found. You can still control other devices.';

  @override
  String get hostSupportPortalBody =>
      'This is a Wayland session, and the desktop portal that shares the screen is missing. You can still control other devices.';

  @override
  String get hostSupportPortalInstall =>
      'To be controlled: install xdg-desktop-portal-gnome (GNOME) or xdg-desktop-portal-kde (KDE), then restart this app.';

  @override
  String get hostSupportPortalOrX11 =>
      'Or sign out and choose the X11 (Xorg) session on the login screen.';

  @override
  String get hostSupportSettingsNote =>
      'Settings for being controlled, such as passwords and approval, appear here once this computer can be controlled.';

  @override
  String get settingsHostSecRemoteVirtualTitle =>
      'Allow controllers and second screens to use virtual displays (experimental)';

  @override
  String get settingsHostSecRemoteVirtualTitleWindows =>
      'Allow controllers and second screens to use virtual displays';

  @override
  String get settingsHostSecRemoteVirtualHintWindows =>
      'When on, a controller you let control this computer can add virtual displays and have the screen match its window, and another device can be a second screen of this computer. Needs the virtual display driver; it is installed in the row below. Off by default.';

  @override
  String get settingsHostSecRemoteVirtualHint =>
      'When on, a desktop controller you let control this computer can use virtual displays here. It can add a virtual display and work on it, or have the screen match its window: this computer then gets a virtual main screen as large as the controller\'s window, the windows on this computer\'s screen are moved onto it, and they are put back when it ends.\nIt can also pick one app of this computer and use it in a window of its own, as a remote app: that app\'s windows are moved to a virtual screen of their own, the menu bar and the Dock stay on this computer\'s screen, and the windows are put back when it ends.\nWhat happens on a virtual screen cannot be seen on this computer\'s screens. While one is in use, the control window says so and lets you end it at any time.\nMatching the window also needs the Accessibility permission, to move the windows. A remote app needs it as well, and Screen Recording too.\nThe same switch lets another device be a second screen of this computer: a virtual screen is added next to the main one and shown on that device.\nIt depends on a private macOS interface that Apple may change, so it can stop working after an update. Off by default.';

  @override
  String get settingsHostSecMatchRestoreTitle => 'Quick restore during window matching';

  @override
  String settingsHostSecMatchRestoreHint(String shortcut) {
    return 'While a controller has the screen match its window, press $shortcut, or click “Restore Now” on this computer\'s real screen, to end it and put the screens and windows back at once.';
  }

  @override
  String hostVirtualDisplayTitle(int width, int height) {
    return 'Virtual display in use $width×$height';
  }

  @override
  String hostVirtualDisplayBody(String name) {
    return '$name added it. What happens on it cannot be seen on this computer\'s screens.';
  }

  @override
  String hostVirtualDisplaySlim(int width, int height, String name) {
    return 'Virtual display in use $width×$height · $name';
  }

  @override
  String get hostVirtualDisplayRemove => 'Remove';

  @override
  String get hostVirtualDisplayRemoveFailed =>
      'The virtual display could not be removed. Try again.';

  @override
  String hostMatchWindowTitle(int width, int height) {
    return 'Window matching in use $width×$height';
  }

  @override
  String hostMatchWindowBody(String name) {
    return '$name has this screen match their window. Your windows were moved to the virtual screen and are put back when it ends.';
  }

  @override
  String hostMatchWindowSlim(int width, int height, String name) {
    return 'Window matching in use $width×$height · $name';
  }

  @override
  String get hostMatchWindowEnd => 'End';

  @override
  String get hostMatchWindowEndFailed => 'Window matching could not be ended. Try again.';

  @override
  String get hostVoiceGroupTitle => 'Voice';

  @override
  String hostVoiceGroupCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return '$_temp0';
  }

  @override
  String hostVoiceGroupLabel(String count) {
    return 'Voice, $count';
  }

  @override
  String hostVoiceGroupRowLabel(String name, String status) {
    return '$name, $status';
  }

  @override
  String get hostVoiceGroupTalking => 'Talking';

  @override
  String get hostVoiceGroupInCall => 'In the call';

  @override
  String get hostVoiceGroupMuted => 'Muted';

  @override
  String get hostVoiceGroupLocalIn => 'This computer is in the call';

  @override
  String get hostVoiceGroupLocalOut =>
      'Remote participants are on a call. This computer has not joined';

  @override
  String get hostVoiceGroupJoin => 'Join';

  @override
  String get hostVoiceGroupJoinLabel => 'Join voice';

  @override
  String get hostVoiceGroupLeave => 'Leave voice';

  @override
  String hostVoiceGroupMuteSomeone(String name) {
    return 'Mute $name';
  }

  @override
  String hostVoiceGroupAlreadyMuted(String name) {
    return '$name is muted and can unmute themselves';
  }

  @override
  String get hostVoiceGroupJoinEnded => 'This call has already ended';

  @override
  String get hostVoiceGroupJoinUnavailable =>
      'The audio devices of this computer are not available right now';

  @override
  String hostVoiceGroupMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count more people',
      one: '1 more person',
    );
    return '$_temp0';
  }

  @override
  String get installPortableNote =>
      'Running without installing: it can’t be reached after you sign out or restart, and it can’t operate UAC prompts or the sign-in screen.';

  @override
  String get installAction => 'Install on this computer';

  @override
  String get installActionShort => 'Install…';

  @override
  String get installReinstall => 'Reinstall…';

  @override
  String get installedNoServiceHint =>
      'Installed without the unattended service. Install again with the service option on to turn it on.';

  @override
  String get installDialogTitle => 'Install KubeDesk';

  @override
  String get installIntro => 'Once installed on this computer:';

  @override
  String get installBenefitStartup => 'KubeDesk runs automatically at startup';

  @override
  String get installBenefitLock => 'The lock screen and sign-in screen can be controlled';

  @override
  String get installBenefitUac => 'UAC administrator prompts can be operated';

  @override
  String get installBenefitShortcut => 'A Start menu shortcut';

  @override
  String get installBenefitNeedsService => 'needs the service';

  @override
  String get installOptionsTitle => 'Options';

  @override
  String get installOptionShortcut => 'Desktop shortcut';

  @override
  String get installOptionShortcutHint => 'Put a KubeDesk icon on the desktop.';

  @override
  String get installOptionService => 'Unattended service';

  @override
  String get installOptionServiceHint =>
      'Runs at startup so this computer can be reached any time, even at the lock screen.';

  @override
  String get installNoteUac => 'Windows will ask for administrator confirmation once.';

  @override
  String get installNoteId =>
      'The device ID stays the same. If this computer had the service installed before, that ID is kept.';

  @override
  String get installNoteFirewall =>
      'Installing adds the firewall rule, so Windows stops asking about the firewall.';

  @override
  String get installNotePrivacy =>
      'After installing, the app keeps using the server you chose now. Automatic update checks can be turned off in Settings.';

  @override
  String get installButton => 'Install';

  @override
  String get installStepElevating => 'Waiting for administrator approval';

  @override
  String get installStepElevatingHint =>
      'The Windows prompt can sit behind other windows. Look for it on the taskbar.';

  @override
  String get installStepCopying => 'Copying files';

  @override
  String get installStepService => 'Installing the service';

  @override
  String get installStepDone => 'Finished';

  @override
  String installStepState(String step, String state) {
    String _temp0 = intl.Intl.selectLogic(
      state,
      {
        'done': 'done',
        'active': 'in progress',
        'other': 'waiting',
      },
    );
    return '$step, $_temp0';
  }

  @override
  String get installKeepOpen => 'Keep KubeDesk open until this finishes.';

  @override
  String get installDoneTitle => 'Installed';

  @override
  String get installDoneBody =>
      'Reopen KubeDesk from where it was installed. This window closes and the installed copy opens.';

  @override
  String get installRelaunch => 'Reopen installed app';

  @override
  String get installRelaunching => 'Reopening…';

  @override
  String get installLater => 'Later';

  @override
  String get installFailedTitle => 'The installation didn’t finish';

  @override
  String get installRelaunchFailedTitle => 'Couldn’t reopen KubeDesk';

  @override
  String get installBusyTitle => 'A remote session is still running';

  @override
  String get installBusyBody => 'End the active sessions first, then try again.';

  @override
  String get installLauncherMissingTitle => 'Can’t install from here';

  @override
  String get installLauncherMissingBody =>
      'This copy wasn’t started from the single-file launcher (a development build, for example), so it can’t be installed from inside the app.';

  @override
  String get uninstallTileTitle => 'Uninstall KubeDesk';

  @override
  String get uninstallTileHint =>
      'Removes the program and its background service from this computer. Your device identity and settings are kept.';

  @override
  String get uninstallTileButton => 'Uninstall…';

  @override
  String get uninstallDialogTitle => 'Uninstall KubeDesk?';

  @override
  String get uninstallBodyRemoves =>
      'The program, its Start menu and desktop shortcuts and the background service will be removed from this computer.';

  @override
  String get uninstallBodyKeeps =>
      'Your device identity and settings are kept. If you install again later, this computer keeps the same ID.';

  @override
  String get uninstallBodyExit =>
      'KubeDesk quits while it uninstalls, and Windows asks for administrator confirmation once.';

  @override
  String get uninstallButton => 'Uninstall';

  @override
  String get uninstallWorking => 'Uninstalling…';

  @override
  String get uninstallDoneTitle => 'Uninstalled';

  @override
  String get uninstallDoneBody =>
      'KubeDesk was removed. Your device identity and settings were kept.';

  @override
  String get uninstallFailedTitle => 'The uninstall didn’t finish';

  @override
  String get installCancel => 'Cancel install';

  @override
  String get installCancelling => 'Cancelling…';

  @override
  String get installCancelTooLate => 'Setup has already started, so it can no longer be cancelled.';

  @override
  String get installTimeoutElevatingTitle => 'The approval prompt timed out';

  @override
  String get installTimeoutElevatingBody =>
      'The Windows administrator prompt wasn’t answered in time, so nothing was changed. Try again and look for the prompt on the taskbar.';

  @override
  String get installTimeoutSetupTitle => 'This is taking longer than expected';

  @override
  String get installTimeoutSetupBody =>
      'The setup program didn’t report back in time. It may still be working in the background, and this window follows what it does.';

  @override
  String get installStalledWait =>
      'You can close this window. Trying again is possible once setup has stopped.';

  @override
  String get installDetails => 'Details';

  @override
  String get installDetailsHide => 'Hide details';

  @override
  String get installDetailsNote => 'As reported by the installer, in English:';

  @override
  String get installReasonUnsupportedWindows => 'This version of Windows isn’t supported.';

  @override
  String get installReasonInvalidDirectory =>
      'The folder to install into can’t be used. Check that it exists and that you may write to it.';

  @override
  String get installReasonRuntimeMissing =>
      'A runtime component this app needs is missing from this computer.';

  @override
  String get installReasonRegistry => 'Windows didn’t accept the registration of the app.';

  @override
  String get installReasonFilesInUse =>
      'Some files couldn’t be written or removed because they are in use. Close other programs that use KubeDesk and try again.';

  @override
  String get installReasonServiceStop => 'The background service couldn’t be stopped.';

  @override
  String get installReasonServiceInstall => 'The background service couldn’t be installed.';

  @override
  String get installReasonServiceStart => 'The background service was installed but didn’t start.';

  @override
  String get installReasonServiceRemove => 'The background service couldn’t be removed.';

  @override
  String get installReasonFirewall => 'The firewall rule couldn’t be set up.';

  @override
  String get installReasonShortcuts => 'The shortcuts couldn’t be set up.';

  @override
  String get installReasonBusy => 'Another setup step is still running. Try again in a moment.';

  @override
  String get installReasonAppExit =>
      'The installed KubeDesk didn’t close in time. Close it yourself and try again.';

  @override
  String get installReasonUnknown => 'The setup program stopped for a reason it didn’t name.';

  @override
  String installerOfferNewerTitle(String product, String version) {
    return 'Install $product $version?';
  }

  @override
  String get installerOfferInstalledLabel => 'Installed';

  @override
  String get installerOfferNewLabel => 'New version';

  @override
  String get installerOfferThisInstallerLabel => 'This installer';

  @override
  String installerOfferVersionsNewer(String installed, String version) {
    return 'Installed $installed, new version $version';
  }

  @override
  String installerOfferVersionsOlder(String installed, String version) {
    return 'Installed $installed, this installer $version';
  }

  @override
  String get installerOfferStepAdmin =>
      'Needs administrator approval. Windows will ask you to confirm.';

  @override
  String installerOfferStepClose(String product) {
    return 'Closes $product for everyone using this computer, and restarts the background service briefly.';
  }

  @override
  String get installerOfferStepReopen => 'Opens again by itself when it’s done.';

  @override
  String installerOfferFile(String name) {
    return 'Installer file: $name';
  }

  @override
  String get installerOfferLater => 'Later';

  @override
  String get installerOfferInstall => 'Install';

  @override
  String get installerOfferRetry => 'Try again';

  @override
  String get installerOfferPreparing => 'Getting ready to install…';

  @override
  String get installerOfferBusyTitle => 'End your remote sessions first';

  @override
  String installerOfferBusyBody(String product) {
    return 'Installing closes $product and cuts any session that’s running. End them, then choose Install.';
  }

  @override
  String get installerOfferFailedTitle => 'Couldn’t start the install';

  @override
  String get installerOfferFailedBody =>
      'Try again. If it keeps failing, open the installer again later.';

  @override
  String installerOfferFailedWith(String error) {
    return 'Couldn’t start the install: $error';
  }

  @override
  String get installerOfferOlderTitle => 'Go back to an older version?';

  @override
  String installerOfferOlderLead(String version, String installed) {
    return 'This installer ($version) is older than the installed version ($installed).';
  }

  @override
  String get installerOfferOlderNote =>
      'An older version may not be able to read settings saved by a newer one. Automatic updates will also offer the newer version again.';

  @override
  String get installerOfferKeep => 'Keep current version';

  @override
  String get installerOfferInstallOlder => 'Install older version';

  @override
  String installerOfferSame(String version) {
    return 'This version ($version) is already installed';
  }

  @override
  String get installerOfferReinstall => 'Reinstall';

  @override
  String get installerOfferReinstallBusy => 'End your remote sessions first, then reinstall.';

  @override
  String get installerOfferUnrecognized => 'Couldn’t recognize this installer';

  @override
  String installerOutcomeSucceeded(String product, String version) {
    return 'Updated to $product $version';
  }

  @override
  String installerOutcomeCancelled(String version) {
    return '$version wasn’t installed: administrator approval was cancelled. Open the installer again whenever you want to install it.';
  }

  @override
  String installerOutcomeFailed(String version) {
    return '$version wasn’t installed';
  }

  @override
  String installerOutcomeFailedWith(String version, String error) {
    return '$version wasn’t installed: $error';
  }

  @override
  String get kvmSwitchTitle => 'Share keyboard and mouse';

  @override
  String get kvmSwitchBody =>
      'When on, several computers share one keyboard and mouse: move the pointer over the edge of the screen and it carries on at the computer next to it.';

  @override
  String get kvmOffNote =>
      'While it is off, this computer does not capture its keyboard and mouse and does not receive anybody\'s input.';

  @override
  String get kvmStatusIdle => 'Idle';

  @override
  String kvmStatusSending(String name) {
    return 'Input handed to $name';
  }

  @override
  String kvmStatusReceiving(String name) {
    return 'Receiving input from $name';
  }

  @override
  String get kvmPeerUnknown => 'another device';

  @override
  String get kvmCaptureOnlyTitle => 'This system can only receive';

  @override
  String get kvmCaptureOnlyBody =>
      'This computer can receive the keyboard and mouse of other computers, but it can\'t hand its own keyboard and mouse to them yet.';

  @override
  String get kvmMembersTitle => 'Devices in the group';

  @override
  String get kvmMemberThis => 'This computer';

  @override
  String get kvmMemberOffline => 'Offline';

  @override
  String get kvmMemberDirect => 'Direct';

  @override
  String get kvmMemberRelay => 'Relay only';

  @override
  String get kvmMemberRelayTip => 'Only a relayed route exists. Sharing needs a direct connection.';

  @override
  String get kvmHandTo => 'Hand over';

  @override
  String kvmHandToTip(String name) {
    return 'Hand the keyboard and mouse to $name';
  }

  @override
  String get kvmTakeBack => 'Take back';

  @override
  String kvmRemove(String name) {
    return 'Remove $name';
  }

  @override
  String get kvmMembersEmptyTitle => 'No other device has joined';

  @override
  String get kvmMembersEmptyBody =>
      'Invite a device below. It shows up here once the other side accepts. Turn on keyboard and mouse sharing on that computer too.';

  @override
  String get kvmCandidatesTitle => 'Devices you can invite';

  @override
  String get kvmCandidatesNone =>
      'No computer to invite right now. Turn on keyboard and mouse sharing on the other computer, and check that both are on the same network.';

  @override
  String get kvmInvite => 'Invite';

  @override
  String get kvmInvited => 'Waiting for them to accept…';

  @override
  String get kvmInviteAgain => 'Invite again';

  @override
  String get kvmSameAccount => 'Same account';

  @override
  String get kvmGroupFullNote =>
      'A group has at most 4 devices. Remove one before inviting another.';

  @override
  String get kvmLayoutTitle => 'Arrangement';

  @override
  String get kvmLayoutBody =>
      'Drag the screens to where they really stand, like the display arrangement of the system. A screen snaps to the edge of another when you let go. Move the pointer over a shared edge to carry on at that device.';

  @override
  String get kvmLayoutKeyboard =>
      'With the keyboard: select a screen, press Space to pick it up, move it with the arrow keys and press Space again to put it down. Esc cancels.';

  @override
  String get kvmLayoutThis => 'This computer';

  @override
  String kvmLayoutScreen(int n) {
    return 'Screen $n';
  }

  @override
  String kvmLayoutScreenLabel(String name, String screen, int width, int height) {
    return '$name, $screen, $width × $height';
  }

  @override
  String get kvmLayoutAuto => 'Line them up';

  @override
  String get kvmLayoutFloating =>
      'A screen can\'t stand on its own. It has to touch another screen.';

  @override
  String get kvmLayoutDisconnected =>
      'That would cut some screens off from the others. Every screen has to be connected to the rest.';

  @override
  String get kvmLayoutNoRoom => 'There is no room for it there. It went back.';

  @override
  String get kvmLayoutSplit =>
      'Some screens are not connected to the others yet. Drag them next to the rest.';

  @override
  String get kvmLayoutPickedUp => 'Picked up. Move it with the arrow keys, Space puts it down.';

  @override
  String get kvmSettingsTitle => 'Settings';

  @override
  String get kvmHotkeyTitle => 'Emergency release shortcut';

  @override
  String get kvmHotkeyBody =>
      'While the keyboard and mouse are on another device, this brings them back at once.';

  @override
  String get kvmHotkeyRecord => 'Record new';

  @override
  String get kvmHotkeyRecording => 'Press the new keys…';

  @override
  String get kvmHotkeyNeedsModifier =>
      'Include at least one of Ctrl, Alt, Shift or Cmd, plus one other key.';

  @override
  String get kvmHotkeyKeyUnsupported => 'That key can\'t be used. Try another one.';

  @override
  String get kvmHotkeyRejected => 'That shortcut can\'t be used. Try another one.';

  @override
  String get kvmModifierTitle => 'Hold Shift to switch';

  @override
  String get kvmModifierBody =>
      'The pointer only carries on at the next device when Shift is held as it reaches the edge. Keeps you from slipping off by accident.';

  @override
  String get kvmTranslateTitle => 'Match typed characters';

  @override
  String get kvmTranslateBody =>
      'Off: keys are matched by their position (best for shortcuts and games). On: printable keys type the same character the keyboard shows, which helps when the layouts differ. Dead keys and input methods work better with it off.';

  @override
  String kvmSwapTitle(String name) {
    return 'Swap Ctrl and Command with $name';
  }

  @override
  String get kvmSwapBody =>
      'The Ctrl key of Windows works as Command on the Mac, so copy and paste feel the same on both.';

  @override
  String get kvmLeave => 'Leave group';

  @override
  String get kvmLeaveBody => 'This computer stops sharing its keyboard and mouse with the group.';

  @override
  String get kvmLeaveConfirmTitle => 'Leave the group?';

  @override
  String get kvmLeaveConfirmBody => 'You will have to be invited again to join.';

  @override
  String kvmRemoveConfirmTitle(String name) {
    return 'Remove $name?';
  }

  @override
  String kvmRemoveConfirmBody(String name) {
    return '$name stops sharing the keyboard and mouse with this computer. Invite it again to bring it back.';
  }

  @override
  String get kvmRemoveConfirm => 'Remove';

  @override
  String get kvmPermAccessTitle => 'Accessibility permission needed';

  @override
  String get kvmPermAccessBody =>
      'Sharing has to control the keyboard and mouse. In System Settings > Privacy & Security > Accessibility, switch KubeDesk on.';

  @override
  String get kvmPermInputTitle => 'Input Monitoring permission needed';

  @override
  String get kvmPermInputBody =>
      'This Mac can receive keyboard and mouse input from other computers. To switch from this Mac to another computer, turn on KubeDesk in System Settings > Privacy & Security > Input Monitoring.';

  @override
  String get kvmPermBothTitle => 'Two system permissions needed';

  @override
  String get kvmPermBothBody =>
      'In System Settings > Privacy & Security, switch KubeDesk on under both Accessibility and Input Monitoring.';

  @override
  String get kvmPermOpenAccess => 'Open Accessibility settings';

  @override
  String get kvmPermOpenInput => 'Open Input Monitoring settings';

  @override
  String get kvmPermRestartHint =>
      'If nothing changes here after you allow it, quit KubeDesk and open it again.';

  @override
  String get kvmPermOpenFailed => 'Couldn\'t open System Settings. Open it by hand.';

  @override
  String get kvmSecureTitle => 'An app is taking a password';

  @override
  String get kvmSecureBody =>
      'The keyboard can\'t be handed to other devices for now. It works again once the password field is closed.';

  @override
  String get kvmElevatedTitle => 'An app running as administrator is in front';

  @override
  String get kvmElevatedBody =>
      'The keyboard and mouse can\'t move to other devices while it\'s in front. Switch to another window and it works again.';

  @override
  String get kvmErrorNeedsDirectTitle => 'A direct connection is needed';

  @override
  String get kvmErrorNeedsDirectBody =>
      'Sharing only works over a direct connection on the local network or in your private network. A relay or a proxy adds too much delay, so it is not used. Put both computers on the same network, turn off the proxy, or wait until the private network has a direct route, then try again.';

  @override
  String get kvmErrorPermissionTitle => 'A system permission is missing';

  @override
  String get kvmErrorPermissionBody =>
      'Allow Accessibility and Input Monitoring for KubeDesk in System Settings first, as described above.';

  @override
  String get kvmErrorAccessibilityTitle => 'Accessibility permission needed to join';

  @override
  String get kvmErrorAccessibilityBody =>
      'On the Mac joining the group, turn on KubeDesk in System Settings > Privacy & Security > Accessibility, then try again.';

  @override
  String get kvmErrorDesktopUnavailableTitle => 'The desktop is unavailable';

  @override
  String get kvmErrorDesktopUnavailableBody =>
      'Unlock the computer and return to its desktop, then try again.';

  @override
  String get kvmErrorAlreadyGroupedTitle => 'Already in another group';

  @override
  String get kvmErrorAlreadyGroupedBody =>
      'Leave the current group on the invited computer before trying again.';

  @override
  String get kvmErrorJoinUnavailableTitle => 'The computer couldn\'t join';

  @override
  String get kvmErrorJoinUnavailableBody =>
      'Check that keyboard and mouse sharing is on and the desktop is available on the invited computer, then try again.';

  @override
  String get kvmErrorInviteDeclinedTitle => 'Invitation declined or expired';

  @override
  String get kvmErrorInviteDeclinedBody =>
      'The other computer declined the invitation or did not respond in time. You can invite it again.';

  @override
  String get kvmErrorRejectedTitle => 'It did not work out';

  @override
  String get kvmErrorRejectedBody =>
      'The other side did not agree, or it is not a good moment to hand over the keyboard (for example a password is being typed). Try again in a moment.';

  @override
  String get kvmErrorUnsupportedTitle => 'Sharing is not available here';

  @override
  String get kvmErrorUnsupportedBody =>
      'This system or version does not support it yet, or keyboard and mouse sharing is switched off.';

  @override
  String get kvmErrorPolicyTitle => 'Turned off by policy';

  @override
  String get kvmErrorPolicyBody =>
      'An administrator has turned off keyboard and mouse sharing. Contact your administrator.';

  @override
  String get kvmErrorGroupFullTitle => 'The group is full';

  @override
  String get kvmErrorGroupFullBody =>
      'A group has at most 4 devices. Remove one, then invite the new one.';

  @override
  String get kvmErrorUnknownTitle => 'That did not work';

  @override
  String get kvmErrorUnknownBody => 'Something went wrong. Try again.';

  @override
  String get kvmErrorDismiss => 'Dismiss';

  @override
  String get kvmInviteWindowTitle => 'Sharing invitation';

  @override
  String kvmInviteHeadline(String name) {
    return '$name invites you to share keyboard and mouse';
  }

  @override
  String get kvmInviteExplain =>
      'If you agree, the other computer can take over your keyboard and mouse when its pointer reaches the edge of its screen, and your keyboard and mouse can control it the same way.';

  @override
  String get kvmInviteClipboard =>
      'Each time the keyboard and mouse change hands, the clipboard is copied across once.';

  @override
  String get kvmInviteSystem => 'System';

  @override
  String get kvmInviteCareful => 'Agree only if you know this device.';

  @override
  String get kvmInviteAllow => 'Agree';

  @override
  String get kvmIndicatorWindowTitle => 'Keyboard and mouse sharing';

  @override
  String kvmHandoverTitle(String name) {
    return 'The keyboard and mouse are on $name';
  }

  @override
  String get kvmHandoverBack => 'Move the pointer back over the edge, or press';

  @override
  String kvmReceivingTitle(String name) {
    return '$name is using this computer\'s keyboard and mouse';
  }

  @override
  String get kvmReceivingBody => 'This is the keyboard and mouse sharing you agreed to.';

  @override
  String get kvmReceivingOff => 'Turn off sharing';

  @override
  String kvmBarReceiving(String name) {
    return '$name is controlling this computer with its keyboard and mouse (sharing)';
  }

  @override
  String get hostServiceTitle => 'Background running: status and permissions';

  @override
  String get hostServiceBody =>
      'The background process needs its own Screen Recording and Accessibility permissions. Turn it on or off with “Run in the background” above.';

  @override
  String get hostServiceRunning => 'Running in the background';

  @override
  String get hostServiceStopped => 'Not running in the background';

  @override
  String get hostServiceNeedsApproval =>
      'Allow the login item in System Settings to start it automatically.';

  @override
  String get hostServiceLoginSettings => 'Login item settings';

  @override
  String get hostServiceUninstall => 'Turn off and remove the background process';

  @override
  String get updateTitle => 'Software updates';

  @override
  String get updateDisabled => 'No signed update channel is configured for this build.';

  @override
  String get updateCurrent => 'You’re up to date';

  @override
  String updateVersionLabel(String version) {
    return 'Version $version';
  }

  @override
  String updateCheckedToday(String time) {
    return 'Last checked today at $time';
  }

  @override
  String updateCheckedYesterday(String time) {
    return 'Last checked yesterday at $time';
  }

  @override
  String updateCheckedOn(String date, String time) {
    return 'Last checked $date at $time';
  }

  @override
  String get updateChecking => 'Checking for updates…';

  @override
  String updateAvailable(String version) {
    return 'Version $version found. Getting ready to download…';
  }

  @override
  String updateManualAvailable(String version) {
    return 'Version $version is available. The Linux app needs the new package downloaded and installed by hand.';
  }

  @override
  String updateDownloading(String version) {
    return 'Downloading version $version';
  }

  @override
  String get updateDownloadingHint =>
      'It downloads in the background and is verified when it finishes. Nothing to do.';

  @override
  String updateReady(String version) {
    return 'Version $version is ready';
  }

  @override
  String get updateReadyHint => 'Restart to start using it.';

  @override
  String updateReadySessions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count sessions are in progress. Restarting waits for them to end, then updates automatically.',
      one: '1 session is in progress. Restarting waits for it to end, then updates automatically.',
    );
    return '$_temp0';
  }

  @override
  String updateWaitForSessions(int count) {
    return 'Updates when sessions end ($count in progress)';
  }

  @override
  String get updateWaitConfirming => 'Sessions have ended. Updating in a moment…';

  @override
  String get updateWaitHint => 'It restarts and reopens on its own once they are all done.';

  @override
  String get updateCancelPending => 'Cancel update';

  @override
  String get updateRestartNow => 'Restart now';

  @override
  String get updateForceTitle => 'Restart and update now?';

  @override
  String updateForceConfirmation(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'This will disconnect $count active sessions.',
      one: 'This will disconnect 1 active session.',
    );
    return '$_temp0 The app restarts to update and reopens afterwards. Disconnected sessions are not restored.';
  }

  @override
  String get updateInstalling => 'Installing the update…';

  @override
  String get updateInstallingHint => 'The app reopens by itself when it is done.';

  @override
  String get updateCheck => 'Check for updates';

  @override
  String get updateRetry => 'Try again';

  @override
  String get updateFailNetwork => 'Couldn’t reach the update server';

  @override
  String get updateFailNetworkAdvice =>
      'Check that this computer is online. If you use a proxy, make sure its settings are right.';

  @override
  String get updateFailProxy => 'Proxy settings';

  @override
  String get updateFailVerify =>
      'The downloaded update didn’t pass verification, so it wasn’t installed';

  @override
  String get updateFailVerifyAdvice =>
      'The file may be incomplete or was changed on the way. Trying again downloads it afresh. If it keeps happening, try another network.';

  @override
  String get updateFailDisk => 'Couldn’t save the update to disk';

  @override
  String get updateFailDiskAdvice =>
      'Make sure the disk has free space and isn’t read-only, then try again.';

  @override
  String get updateFailDenied => 'The installation was cancelled or isn’t allowed';

  @override
  String get updateFailDeniedAdvice =>
      'If the system asked for permission, choose Allow, then try again.';

  @override
  String get updateFailService => 'The background update service isn’t responding';

  @override
  String get updateFailServiceAdvice =>
      'Try again in a moment. If it keeps happening, restart the app and try again.';

  @override
  String get updateFailGeneric => 'Something went wrong while updating';

  @override
  String get updateFailGenericAdvice =>
      'Try again in a moment. If it keeps happening, please send us the technical details.';

  @override
  String get updateFailDetails => 'Technical details';

  @override
  String get updateNotesAction => 'What’s new';

  @override
  String updateNotesTitle(String version) {
    return 'What’s new in $version';
  }

  @override
  String get updateNotesAll => 'View all';

  @override
  String get updateNotesPreviewLabel => 'In this update';

  @override
  String releaseNotesLinkFailed(String url) {
    return 'Couldn’t open the browser. The link is $url';
  }

  @override
  String whatsNewTitle(String version) {
    return 'Updated to $version';
  }

  @override
  String get whatsNewSubtitle => 'Here’s what’s new in this version.';

  @override
  String get whatsNewDismiss => 'Got it';

  @override
  String get updateInstall => 'Restart to update';

  @override
  String get updateAutoCheckTitle => 'Check for updates automatically';

  @override
  String get updateAutoCheckHint =>
      'At startup and every 6 hours, downloads a small signed update manifest from the project website. A new version is then downloaded in the background. You can still check manually when it’s off.';

  @override
  String get updateAutoCheckSaveFailed =>
      'Could not save this setting. It may revert the next time the app starts.';

  @override
  String get updateAutoInstallTitle => 'Update when idle';

  @override
  String get updateAutoInstallHint =>
      'With no sessions and no open windows (only in the tray or menu bar), after 10 idle minutes the update installs and the app reopens by itself.';

  @override
  String get updateDownloadNew => 'Download new version';

  @override
  String updateDownloadOpenFailed(String url) {
    return 'Couldn’t open the browser. Download it from $url';
  }

  @override
  String permissionGuideDesktopHint(String product) {
    return 'Turn on both for $product so others can see and control this Mac. The background agent is authorised separately.';
  }

  @override
  String get nearbyEntryTooltip => 'Nearby devices';

  @override
  String get nearbyTitle => 'Nearby devices';

  @override
  String get nearbySubtitle =>
      'Cast, extend your screen and share a keyboard and mouse between devices close to you.';

  @override
  String get nearbyBack => 'Back';

  @override
  String get nearbySecondScreenTitle => 'Second screen';

  @override
  String get nearbySecondScreenBody =>
      'Use a tablet, a phone or another computer as an extra display for this one.';

  @override
  String get nearbyKeyboardTitle => 'Keyboard and mouse across screens';

  @override
  String get nearbyKeyboardBody =>
      'Move one keyboard and mouse between several computers as if they were one.';

  @override
  String get nearbyLanHint => 'Want to show this screen on a device nearby? Open Nearby devices.';

  @override
  String get nearbyLanAction => 'Nearby devices';

  @override
  String get castTitle => 'Cast';

  @override
  String get castBody =>
      'Show a screen or a window of this device on another one nearby, or receive what others cast to this one.';

  @override
  String get castSendTitle => 'Cast to other devices';

  @override
  String get castReceiveHeading => 'Receive from other devices';

  @override
  String get castSearching => 'Looking for devices…';

  @override
  String get castGroupLan => 'On this network';

  @override
  String get castGroupBook => 'Your devices';

  @override
  String get castReachServer => 'Via the server';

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
  String castTargetActionTo(String name) {
    return 'Cast to $name';
  }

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
  String get castPhaseBroadcast => 'Waiting for the broadcast to start…';

  @override
  String get castPhaseBroadcastBody =>
      'Tap Start Broadcast to begin. You can stop it any time from Control Center.';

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
  String get castEndedOther => 'The connection to the other device ended.';

  @override
  String get nearRemoteSessionBody => 'Sign in at this computer to use this feature.';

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
  String get castSendingTitle => 'Casting now';

  @override
  String castSendingScreen(int width, int height, int rate) {
    return 'Their screen: $width × $height, $rate Hz';
  }

  @override
  String get castStop => 'Stop casting';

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
  String get castReceivingControl => 'You can operate it';

  @override
  String get castReceivingShow => 'Show';

  @override
  String get castStopReceiving => 'Stop receiving';

  @override
  String get castOfferWindowTitle => 'Incoming cast';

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
  String castViewerTitle(String name, String source) {
    return '$name · $source';
  }

  @override
  String get castViewerCanControl => 'You can operate this screen';

  @override
  String get castViewerViewOnly => 'View only';

  @override
  String get castViewerControlHint => 'The sender lets you operate this screen.';

  @override
  String get castViewerExitFullscreen => 'Exit full screen';

  @override
  String get castViewerEnterFullscreen => 'Full screen';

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
  String castBarSource(String source) {
    return 'Showing $source';
  }

  @override
  String get castBarOpen => 'Open';

  @override
  String get castWindowTitle => 'Casting';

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
  String get onboardingStepPermissions => 'Permissions';

  @override
  String onboardingStepSemantics(int current, int total, String name) {
    return 'Step $current of $total: $name';
  }

  @override
  String get onboardingLater => 'Set up later';

  @override
  String get onboardingPermissionsTitle => 'Allow remote control of this computer';

  @override
  String get onboardingPermissionsBody =>
      'To let others see and control this computer, the system asks for two permissions. You can also grant them later from the home page.';

  @override
  String get onboardingFinish => 'Finish';

  @override
  String get onboardingSkipForNow => 'Skip for now';

  @override
  String get permissionGuideScreenTitle => 'Screen recording';

  @override
  String get permissionGuideScreenBody => 'Lets the other person see your screen.';

  @override
  String get permissionGuideScreenOff =>
      'Without it, they only see a black screen or your wallpaper.';

  @override
  String get permissionGuideAccessibilityTitle => 'Accessibility';

  @override
  String get permissionGuideAccessibilityBody =>
      'Lets the other person use your mouse and keyboard to help you. Clicking and typing in a remote app depend on it too.';

  @override
  String get permissionGuideAccessibilityOff => 'Without it, they can only watch, not control.';

  @override
  String get permissionGuideAgentWhyTitle => 'Why ask for permissions again?';

  @override
  String permissionGuideAgentWhyBody(String product) {
    return 'The background agent is a separate small program, so the system treats it as another app and asks again. It keeps this Mac reachable when the screen is locked or the $product window is closed. Without it, nobody can connect then.';
  }

  @override
  String permissionGuideAgentName(String name) {
    return 'In the System Settings list it is called “$name”.';
  }

  @override
  String get permissionGuideReassure =>
      'Nobody can connect without your password or your approval.';

  @override
  String get permissionGuideGranted => 'Granted';

  @override
  String get permissionGuideMissing => 'Not granted';

  @override
  String get permissionGuideOpenSettings => 'Open System Settings';

  @override
  String permissionGuideRestartHint(String product) {
    return 'Screen Recording takes effect after $product restarts. The background agent restarts automatically.';
  }

  @override
  String get permissionGuideRecheck => 'Check again';

  @override
  String get permissionGuideAllGranted => 'All permissions are granted';

  @override
  String get permissionGuideNotNeededTitle => 'No extra permissions are needed';

  @override
  String get permissionGuideNotNeededBody =>
      'This system does not require any manual permission setup.';

  @override
  String get permissionGuideDialogTitle => 'System permissions';

  @override
  String get permissionGuideAgentDialogTitle => 'Background agent permissions';

  @override
  String get permissionGuideHowItWorks =>
      'Choose Open System Settings and a small guide appears beside the window.';

  @override
  String get permissionGuideReopen => 'Reopen app';

  @override
  String get permissionGuideNeedsRestart => 'Reopen to apply';

  @override
  String get permissionGuideReopenHint => 'Reopen the app to apply this permission.';

  @override
  String get permissionGuideInProgress => 'Waiting to turn on';

  @override
  String get permissionGuideInProgressHint => 'Follow the guide beside System Settings.';

  @override
  String get permissionGuideOpenAgain => 'Open again';

  @override
  String get permissionGuideSettingsClosedHint =>
      'System Settings was closed. Open it again when you are ready.';

  @override
  String permissionGuideInstallTitle(String product) {
    return 'Move $product to Applications first';
  }

  @override
  String get permissionGuideInstallBody =>
      'Permissions follow the app\'s location. We will copy it to Applications and reopen it from there.';

  @override
  String permissionGuideInstallFinderBody(String product) {
    return 'In Finder, drag $product from the disk image into Applications, then open it from there.';
  }

  @override
  String permissionGuideInstallTranslocatedBody(String product) {
    return 'Quit $product. In Finder, drag the original app into Applications, then open it from there.';
  }

  @override
  String permissionGuideInstallAgentNote(String product) {
    return 'The background agent lives inside $product, so it moves with it.';
  }

  @override
  String get permissionGuideInstallAction => 'Copy to Applications & Open';

  @override
  String get permissionGuideBusySessions => 'End the active sessions and try again.';

  @override
  String get permissionGuideErrorBusy => 'System Settings is still opening. Try again in a moment.';

  @override
  String get permissionGuideErrorFailed => 'Could not open System Settings. Try again.';

  @override
  String get permissionGuideErrorNoRestart => 'Nothing needs a reopen right now.';

  @override
  String get permissionGuidePanelWhy => 'What’s this for?';

  @override
  String get permissionGuidePanelWhyClose => 'Hide';

  @override
  String get permissionGuidePanelAgentWhy =>
      'The background agent is a separate small program, so the system asks again. It keeps this Mac reachable when the screen is locked or the window is closed.';

  @override
  String permissionGuidePanelDragLabel(String product) {
    return 'Drag $product into the list in System Settings';
  }

  @override
  String get permissionGuidePanelDragHelp =>
      'Drag this icon into the list of apps in System Settings.';

  @override
  String get permissionGuidePanelWaiting => 'Opening System Settings…';

  @override
  String permissionGuidePanelDragTitle(String product) {
    return 'Drag $product into the list';
  }

  @override
  String get permissionGuidePanelDragHint => 'Already listed? Just turn it on.';

  @override
  String permissionGuidePanelToggleTitle(String product) {
    return 'Turn on $product';
  }

  @override
  String get permissionGuidePanelToggleHint => 'Not in the list? Drag this icon in.';

  @override
  String permissionGuidePanelGrantedTitle(String permission) {
    return '$permission is on';
  }

  @override
  String permissionGuidePanelGrantedRestart(String product) {
    return 'Reopen $product to apply it.';
  }

  @override
  String get permissionGuidePanelRestartTitle => 'Reopen to finish';

  @override
  String permissionGuidePanelRestartBody(String product) {
    return 'Switch back to $product and choose Reopen app.';
  }

  @override
  String get permissionGuidePanelInstallTitle => 'Move to Applications first';

  @override
  String permissionGuidePanelInstallBody(String product) {
    return 'Copy $product to Applications and open it from there.';
  }

  @override
  String get permissionGuidePanelInstallFinderBody =>
      'In Finder, drag the original app into Applications.';

  @override
  String get serverSetupPrivacy =>
      'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. You can enter your own server instead. Automatic update checks can be turned off in Settings.';

  @override
  String get privacyLinkLabel => 'Privacy notice';

  @override
  String get privacyPageUrl => 'https://desk.usekube.com/en/privacy/';

  @override
  String privacyLinkFailed(String url) {
    return 'Could not open the browser. The privacy notice is at $url';
  }

  @override
  String get powerCountChanged => 'The number of people connected changed. Please confirm again';

  @override
  String get rdpOpen => 'Open with Remote Desktop';

  @override
  String get rdpOpening => 'Opening Remote Desktop…';

  @override
  String get rdpIntroBody =>
      'After you sign in, the other computer\'s screen locks. Sign in with the Windows account and password of that computer, not the KubeDesk password.';

  @override
  String get rdpIntroAddress =>
      'Remote Desktop shows the address 127.0.0.1 and may say that it cannot verify the computer. Both are expected: the connection runs through KubeDesk, which has already verified and encrypted it.';

  @override
  String get rdpNoAppTitle => 'Windows App is not installed';

  @override
  String get rdpNoAppBody =>
      'On a Mac, Remote Desktop opens in Windows App, a free app from Microsoft. Install it from the App Store, then try again.';

  @override
  String get rdpNoAppGet => 'Open the App Store';

  @override
  String get rdpOffTitle => 'Remote Desktop is off on the other computer';

  @override
  String get rdpOffBody =>
      'On that computer, open Settings › System › Remote Desktop and turn it on, then try again. Windows Home does not have this feature.';

  @override
  String get rdpDeniedTitle => 'Port forwarding is not allowed';

  @override
  String get rdpDeniedBody =>
      'Remote Desktop connects through port forwarding, which that computer does not allow.';

  @override
  String get rdpDeniedHint =>
      'An administrator can turn it on in the admin console: Policies › Permissions › Port forwarding. If that computer runs the portable edition of KubeDesk, also select Port forwarding there: Settings › Security of this device › Default permissions.';

  @override
  String get rdpOldPeerTitle => 'Update KubeDesk on the other computer';

  @override
  String get rdpOldPeerBody =>
      'The KubeDesk version on that computer would end the connection as soon as you sign in with Remote Desktop. Update it, then try again.';

  @override
  String get rdpClientFailedTitle => 'Remote Desktop did not open';

  @override
  String get rdpClientFailedBody =>
      'The Remote Desktop app on this computer could not be started. The connection has been closed.';

  @override
  String rdpTunnelTitle(String name) {
    return 'Remote Desktop · $name';
  }

  @override
  String get rdpTunnelWaiting => 'Waiting for you to sign in';

  @override
  String get rdpTunnelConnected => 'Connected';

  @override
  String get rdpTunnelReconnecting => 'Connection interrupted, reconnecting';

  @override
  String get rdpTunnelLost => 'Disconnected';

  @override
  String get rdpTunnelReopen => 'Open again';

  @override
  String get appShortcutTooltip => 'Shortcut';

  @override
  String get appShortcutTooltipAdded => 'Shortcut added. Click to manage it.';

  @override
  String get appShortcutHint =>
      'Open this app straight from the Start menu, the desktop or the taskbar, without opening KubeDesk first.';

  @override
  String get appShortcutHintMac =>
      'Open this app straight from Launchpad or the Dock, without opening KubeDesk first.';

  @override
  String get appShortcutAddMenu => 'Add to Start menu';

  @override
  String get appShortcutAddDesktop => 'Add to desktop';

  @override
  String get appShortcutAddApplications => 'Add to Applications';

  @override
  String get appShortcutInMenu => 'In the Start menu';

  @override
  String get appShortcutOnDesktop => 'On the desktop';

  @override
  String get appShortcutInApplications => 'In Applications';

  @override
  String get appShortcutRemove => 'Remove shortcut';

  @override
  String appShortcutName(String app, String device) {
    return '$app ($device)';
  }

  @override
  String get appShortcutDone => 'Shortcut added';

  @override
  String get appShortcutRemoved => 'Shortcut removed';

  @override
  String get appShortcutFailed => 'The shortcut could not be added';

  @override
  String get appShortcutRemoveFailed => 'The shortcut could not be removed';

  @override
  String appNotificationSource(String app, String device) {
    return 'From $app on $device';
  }

  @override
  String trayOpenApp(String product) {
    return 'Open $product';
  }

  @override
  String get trayRemoteApps => 'Remote apps in use';

  @override
  String trayAppUnread(String label, String badge) {
    return '$label · $badge unread';
  }

  @override
  String get trayQuit => 'Quit';

  @override
  String appLinkOpening(String app, String device) {
    return 'Opening $app ($device)…';
  }

  @override
  String appLinkStepStarting(String app) {
    return 'Starting $app on the other computer…';
  }

  @override
  String get appLinkStepWindows => 'Waiting for its window…';

  @override
  String get appLinkHint => 'Only the app\'s window will stay open.';

  @override
  String appLinkFailedMessage(String reason) {
    return 'Why: $reason';
  }

  @override
  String get settingsSectionRemoteApps => 'Remote apps';

  @override
  String get settingsIslandStyleHint =>
      'How the control at the top of a remote app window looks until you open it.';

  @override
  String get settingsIslandCapsuleHint => 'Shows the status in words';

  @override
  String get settingsIslandBarHint => 'Shows the status by color and shape';

  @override
  String get settingsIslandHover => 'Expand on hover';

  @override
  String get settingsIslandHoverHint => 'When this is off, click the island to expand it.';

  @override
  String get settingsKeepInTray => 'Keep in the tray when the main window is closed';

  @override
  String get settingsKeepInTrayHint =>
      'While a remote app is open, closing the main window only hides it and the app windows keep working. Quit from the tray menu.';

  @override
  String get settingsKeepInMenuBar => 'Keep in the menu bar when the main window is closed';

  @override
  String get settingsKeepInMenuBarHint =>
      'While a remote app is open, closing the main window only hides it and the app windows keep working. Quit from the menu bar item.';

  @override
  String get settingsAppNotifications => 'Notifications from remote apps';

  @override
  String get settingsAppNotificationsHint =>
      'Show what a remote app notifies on the other computer here too. Turn it off for each app and computer below. KubeDesk can only read what the other computer\'s system lets it read, so a notification can be missed.';

  @override
  String get settingsAppNotificationsEmpty => 'The remote apps you use will be listed here.';

  @override
  String settingsAppNotificationsFor(String app, String device) {
    return 'Notifications from $app on $device';
  }

  @override
  String get settingsAppHasShortcut => 'Shortcut';

  @override
  String get secondUseTitle => 'Use another device as a second screen';

  @override
  String get secondUseBody =>
      'Pick a device. It shows an extra screen of this computer, and you can work on it with that device\'s touch, mouse and keyboard.';

  @override
  String get secondUseAction => 'Use as screen';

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
  String get secondUseEmptyTitle => 'No devices to use as a screen yet';

  @override
  String get secondUseEmptyBody =>
      'On the other device, turn on “Receive casts” and it will show up here.';

  @override
  String get secondSessionsTitle => 'Second screens now';

  @override
  String secondSessionHost(String name) {
    return '$name is a second screen of this computer';
  }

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
  String get secondChangeSide => 'Move it';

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
  String get secondSideHostPrompt => 'Choose a direction in this computer’s display layout';

  @override
  String get secondSideDisplayPrompt => 'Choose a direction in the other computer’s display layout';

  @override
  String get secondSideHint =>
      'Other displays in that direction may sit between the main screen and the second screen.';

  @override
  String get secondSupportNoDriverTitle => 'The virtual display driver is not installed';

  @override
  String get secondSupportNoDriverBody =>
      'To use another device as a second screen, this computer needs the virtual display driver. It isn’t installed with KubeDesk by default; choose Install driver to add it.';

  @override
  String get secondSupportRemoteSessionTitle => 'This is a Remote Desktop session';

  @override
  String get secondSupportRemoteSessionBody =>
      'Windows provides virtual displays only in the session signed in at this computer. Sign in at the computer, or disconnect Remote Desktop, and try again.';

  @override
  String get secondSupportOsTooOldTitle => 'This system is too old';

  @override
  String get secondSupportOsTooOldBody =>
      'This version of the system can\'t add a virtual display. Update the system, then come back.';

  @override
  String get secondSupportDisabledTitle => 'Virtual displays are turned off in Settings';

  @override
  String get secondSupportDisabledBody =>
      'Turn on “Allow controllers and second screens to use virtual displays” in Settings. The same switch covers matching the screen to a window.';

  @override
  String get secondSupportPlatformTitle => 'This system can\'t host second screens yet';

  @override
  String get secondSupportPlatformBody =>
      'Only Windows and Mac computers can use another device as a second screen. This device can still be the second screen of one of them.';

  @override
  String get secondSupportPolicyTitle => 'Second screens are turned off by policy';

  @override
  String get secondSupportPolicyBody =>
      'An administrator has turned off second screens. Contact your administrator.';

  @override
  String get secondSupportOpenSettings => 'Open Settings';

  @override
  String secondUseDialogTitle(String name) {
    return 'Use $name as a second screen';
  }

  @override
  String get secondUseCodeHint =>
      'Find the 6 digits on the other device, under “Receive casts”. Leave it empty and the other side has to tap Allow.';

  @override
  String get secondUseStart => 'Use as second screen';

  @override
  String secondUseConnecting(String name) {
    return 'Connecting to $name…';
  }

  @override
  String secondUseWaiting(String name) {
    return 'Waiting for $name to accept…';
  }

  @override
  String secondUseLive(String name) {
    return '$name is now a second screen';
  }

  @override
  String get secondUseLiveBody => 'Drag a window across the edge to move it there.';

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
      'The computer that would host the screen has no virtual display driver yet. On that computer, open Nearby devices › Second screen and install it.';

  @override
  String get secondErrorDisabledTitle => 'Virtual displays are turned off';

  @override
  String get secondErrorDisabledBody =>
      'Turn on “Allow controllers and second screens to use virtual displays” in Settings on the computer that hosts the screen.';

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
  String secondSessionToggleTitle(String name) {
    return 'Also use $name as a second screen';
  }

  @override
  String secondSessionToggleBody(String name) {
    return 'The screen of $name shows an extra screen of this computer.';
  }

  @override
  String get secondSessionSideMenu => 'Where it sits';

  @override
  String get secondSessionToggleFailed => 'Couldn\'t change the second screen. Try again.';

  @override
  String get secondViewerExit => 'Leave second screen';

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
  String get hostServiceOtherSessionTitle => 'Hosted by the background service';

  @override
  String get hostServiceOtherSessionBody =>
      'You\'re signed in through Remote Desktop, so this computer\'s ID and password aren\'t shown here.';

  @override
  String get hostServiceOtherSessionWhyHeading => 'Why there\'s no ID here';

  @override
  String get hostServiceOtherSessionWhy =>
      'This computer is hosted by the background service, which serves whoever is signed in at the computer. You\'re signed in through Remote Desktop, so its ID and password aren\'t shown here.';

  @override
  String get hostServiceOtherSessionMoreHeading => 'What still works';

  @override
  String get hostServiceOtherSessionMore =>
      'Connecting to other devices works as usual. Once you sign in at the computer itself, this card switches to the ID and password automatically.';

  @override
  String get hostServiceLearnMore => 'Learn more';

  @override
  String get hostServiceStarting => 'Connecting to the background service…';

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
  String get serverErrorShow => 'Show details';

  @override
  String get serverErrorHide => 'Hide details';

  @override
  String get sessionToolbarDisplays => 'Switch display';

  @override
  String sessionDisplayItem(String name, int width, int height) {
    return '$name ($width×$height)';
  }

  @override
  String get sessionDisplayPrimary => 'Primary';

  @override
  String get sessionToolbarScaleMode => 'Display mode';

  @override
  String get sessionScaleFit => 'Fit to window';

  @override
  String get sessionScaleOriginal => 'Original size';

  @override
  String get sessionScaleStretch => 'Stretch to window';

  @override
  String get sessionToolbarQuality => 'Picture quality';

  @override
  String get sessionQualityAuto => 'Automatic';

  @override
  String get sessionQualitySpeed => 'Speed first';

  @override
  String get sessionQualityBalanced => 'Balanced';

  @override
  String get sessionQualityQuality => 'Quality first';

  @override
  String get sessionQualityCustom => 'Custom';

  @override
  String sessionQualityFps(int fps) {
    return 'Frame rate: $fps fps';
  }

  @override
  String sessionQualityBitrate(int kbps) {
    return 'Bitrate: $kbps kbps';
  }

  @override
  String get sessionToolbarViewOnly => 'View only';

  @override
  String get sessionViewOnlyOnHint => 'View only is on. Click to take control.';

  @override
  String get sessionViewOnlyOffHint => 'Click to switch to view only.';

  @override
  String get sessionViewOnlyBadge => 'View only';

  @override
  String get sessionToolbarKeyboard => 'Keyboard mode';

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
  String get sessionCtrlAltDel => 'Send Ctrl+Alt+Del';

  @override
  String get sessionCtrlAltDelSent => 'Ctrl+Alt+Del sent';

  @override
  String get sessionClipboardOn => 'Clipboard sync is on';

  @override
  String get sessionClipboardOff => 'Clipboard sync is off';

  @override
  String sessionClipboardSent(String summary) {
    return 'Last sent: $summary';
  }

  @override
  String sessionClipboardReceived(String summary) {
    return 'Last received: $summary';
  }

  @override
  String get sessionFiles => 'File transfer';

  @override
  String get sessionChat => 'Chat';

  @override
  String get sessionFullscreen => 'Full screen';

  @override
  String get sessionExitFullscreen => 'Exit full screen';

  @override
  String get sessionExitFullscreenHint => 'Or press Esc twice.';

  @override
  String get sessionInfo => 'Connection info';

  @override
  String get sessionDisconnect => 'Disconnect';

  @override
  String get sessionPinToolbar => 'Keep toolbar visible';

  @override
  String get sessionUnpinToolbar => 'Hide toolbar automatically';

  @override
  String get sessionToolbarLabel => 'Session toolbar';

  @override
  String get sessionHideToolbar => 'Hide toolbar';

  @override
  String get sessionHideToolbarHint =>
      'Hidden for this session only. Press Ctrl+Alt+Shift+T, or use the tab\'s right-click menu, to bring it back.';

  @override
  String get sessionToolbarHiddenNote => 'Toolbar hidden. Press Ctrl+Alt+Shift+T to bring it back.';

  @override
  String get sessionToolbarDrag => 'Drag to move the toolbar';

  @override
  String get sessionCollapseToolbar => 'Collapse toolbar';

  @override
  String get sessionCollapseToolbarHint =>
      'Click the bar at the top edge, or press Ctrl+Alt+Shift+T, to bring it back.';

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
  String get sessionPathLanShort => 'LAN';

  @override
  String get sessionPathInternetShort => 'Internet';

  @override
  String get sessionPathOverlayShort => 'Overlay';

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
  String get sessionInfoStatsOverlay => 'Show statistics on the picture';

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
  String sessionConnecting(String name) {
    return 'Connecting to $name…';
  }

  @override
  String get sessionAuthenticating => 'Verifying identity…';

  @override
  String sessionWaitingApproval(String name) {
    return 'Waiting for $name to accept…';
  }

  @override
  String get sessionWaitingApprovalHint => 'Someone at the other computer needs to click Allow.';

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
  String get sessionEndedUnknown => 'The session ended unexpectedly.';

  @override
  String get sessionCloseTab => 'Close tab';

  @override
  String get sessionDisconnectConfirmTitle => 'Disconnect now?';

  @override
  String sessionDisconnectConfirmBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count file transfers are still running. They will stop.',
      one: 'A file transfer is still running. It will stop.',
    );
    return '$_temp0';
  }

  @override
  String get sessionPanelFiles => 'Files';

  @override
  String get sessionPanelChat => 'Chat';

  @override
  String get sessionClosePanel => 'Close panel';

  @override
  String get sessionResizePanel => 'Resize panel';

  @override
  String get sessionAppViewTitle => 'Remote app…';

  @override
  String get sessionAppViewHint =>
      'Use one app of the other computer in a window of its own, like a local app';

  @override
  String get sessionAppViewLoading => 'Opening…';

  @override
  String sessionAppViewInUse(String app) {
    return '$app is open in its own window';
  }

  @override
  String get sessionAppViewGoToWindow => 'Go to its window';

  @override
  String get sessionAppViewEndEntry => 'End remote app';

  @override
  String sessionAppViewOccupiedBy(String name) {
    return '$name is using a remote app';
  }

  @override
  String get sessionAppViewOccupiedUnknown => 'Another connection is using a remote app';

  @override
  String get sessionAppViewTakeOver => 'Take over…';

  @override
  String sessionAppViewTakeOverHint(String name) {
    return 'Ends the remote app $name is using and opens yours';
  }

  @override
  String get sessionAppViewTakeOverHintUnknown =>
      'Ends the remote app of the other connection and opens yours';

  @override
  String get sessionAppViewNeedMulti =>
      'the other computer can only send one screen at a time, and a remote app needs its own';

  @override
  String get sessionAppWhyUnsupported =>
      'the other computer cannot do it yet (it needs macOS 14 or later and the latest KubeDesk)';

  @override
  String get sessionAppWhyDisabled =>
      'the other computer has not allowed virtual displays (turn on “Allow controllers to use virtual displays” in its Settings › Host security)';

  @override
  String get sessionAppWhyViewDenied => 'this connection may not view the other computer\'s screen';

  @override
  String get sessionAppWhyInputDenied => 'this connection may not control the other computer';

  @override
  String get sessionAppWhyScreenRecording =>
      'the other computer has not given KubeDesk the Screen Recording permission (System Settings › Privacy & Security)';

  @override
  String get sessionAppWhyAccessibility =>
      'the other computer has not given KubeDesk the Accessibility permission, so it cannot move the app\'s windows';

  @override
  String get sessionAppWhyOccupied => 'another connection is using a remote app';

  @override
  String get sessionAppWhyControl => 'you do not have control, take control first';

  @override
  String get sessionAppWhySize => 'the window size is out of range';

  @override
  String get sessionAppWhyAppNotFound => 'the app is no longer on the other computer\'s list';

  @override
  String get sessionAppWhyLaunch => 'the other computer could not open the app';

  @override
  String get sessionAppWhyNoWindow => 'the app did not open a window in time';

  @override
  String get sessionAppWhyBusy =>
      'the app\'s windows are in use by another feature of the other computer, or are still being put back; try again in a moment';

  @override
  String get sessionAppWhyCreation => 'the other computer could not create the screen';

  @override
  String get sessionAppWhyMove => 'the other computer could not move the app\'s windows';

  @override
  String get sessionAppWhyCapture => 'the other computer could not capture the app';

  @override
  String get sessionAppWhyNotActive => 'no remote app is open any more';

  @override
  String get appPickerTitle => 'Choose an app';

  @override
  String appPickerIntro(String device) {
    return 'The app opens in a window of its own, and you work in it like in a local app. The rest of $device\'s desktop stays out of sight.';
  }

  @override
  String get appPickerSearch => 'Search apps';

  @override
  String get appPickerRunning => 'Running';

  @override
  String get appPickerOthers => 'Other apps';

  @override
  String get appPickerEmptyTitle => 'No apps to open';

  @override
  String get appPickerEmptyBody => 'The other computer\'s list has no app yet.';

  @override
  String appPickerNoMatch(String query) {
    return 'No app is called “$query”';
  }

  @override
  String get appPickerLoading => 'Reading the app list…';

  @override
  String appPickerFailed(String reason) {
    return 'Could not read the app list: $reason';
  }

  @override
  String appPickerOpen(String app) {
    return 'Open $app';
  }

  @override
  String appPickerCannotOpen(String app) {
    return '$app is not running and cannot be started from here';
  }

  @override
  String appPickerTakeOverBanner(String name) {
    return '$name is using a remote app. Opening one here ends theirs.';
  }

  @override
  String get appPickerTakeOverBannerUnknown =>
      'Another connection is using a remote app. Opening one here ends theirs.';

  @override
  String get appPickerTakeOverNeedControl => 'Take control first to take the remote app over.';

  @override
  String appViewWindowTitle(String app) {
    return '$app · Remote';
  }

  @override
  String appViewOpening(String app, String device) {
    return 'Opening $app on $device…';
  }

  @override
  String appViewOpeningTakeOver(String app) {
    return 'Taking over and opening $app…';
  }

  @override
  String get appViewOpeningHint =>
      'The other computer is getting the app\'s windows ready. This can take a few seconds.';

  @override
  String get appViewOpeningToolbarHint =>
      'Once it is open, rest the pointer at the top middle of its window, or press Ctrl+Alt+Shift+T, for its controls.';

  @override
  String appViewStartFailed(String app) {
    return '$app could not be opened';
  }

  @override
  String appViewStartFailedReason(String reason) {
    return '$reason';
  }

  @override
  String get appViewRetry => 'Try again';

  @override
  String get appViewCloseWindow => 'Close window';

  @override
  String get appViewReopen => 'Open again';

  @override
  String get appViewResizing => 'Resizing…';

  @override
  String get appViewToolbarLabel => 'Remote app toolbar';

  @override
  String appViewChipTip(String app, String device) {
    return '$app, from $device';
  }

  @override
  String get appViewFullDesktop => 'Full desktop';

  @override
  String get appViewFullDesktopTip =>
      'Switch to the full desktop of the other computer, in the session window. This window stays open.';

  @override
  String appViewKeyMappingLabel(String cmd) {
    return 'Ctrl → $cmd';
  }

  @override
  String appViewKeyMappingOnTip(String cmd, String win) {
    return 'Key mapping is on: Ctrl is sent as $cmd, and the $win key as Ctrl. Click to send keys as they are.';
  }

  @override
  String appViewKeyMappingOffTip(String cmd, String win) {
    return 'Key mapping is off: keys are sent as they are. Click to send Ctrl as $cmd and the $win key as Ctrl.';
  }

  @override
  String appViewKeyMappingFailed(String reason) {
    return 'Could not change the key mapping: $reason';
  }

  @override
  String get appViewEnd => 'End remote app';

  @override
  String get appViewEndShort => 'End';

  @override
  String get appViewEndTip =>
      'End the remote app. The app keeps running on the other computer, and its windows go back to its screen.';

  @override
  String get appViewToolbarHowTo =>
      'Rest the pointer in the top middle of the window for a moment, or press Ctrl+Alt+Shift+T, to bring this toolbar out.';

  @override
  String get appViewToolbarEscHint => 'Esc puts it away.';

  @override
  String appViewEndFailed(String reason) {
    return 'Could not end the remote app: $reason';
  }

  @override
  String appViewResizeFailed(String reason) {
    return 'The remote app could not follow the window size: $reason';
  }

  @override
  String get appViewNoticeInputBlocked => 'That click was not on this app, so it was not sent';

  @override
  String appViewNoticeInputBlockedBy(String owner) {
    return 'That click landed on “$owner”, so it was not sent';
  }

  @override
  String appViewNoticeForeground(String name) {
    return '“$name” came to the front on the other computer, so keys cannot reach this app for now';
  }

  @override
  String get appViewNoticeForegroundUnknown =>
      'Another app came to the front on the other computer, so keys cannot reach this app for now';

  @override
  String appViewNoticeSystem(String name) {
    return 'The other computer showed a “$name” dialog that cannot be seen in the app\'s picture';
  }

  @override
  String get appViewNoticeSystemUnknown =>
      'The other computer showed a system dialog that cannot be seen in the app\'s picture';

  @override
  String appViewEndedAppExited(String app) {
    return '$app has quit on the other computer';
  }

  @override
  String appViewEndedTakenOver(String name) {
    return '$name took over the remote app';
  }

  @override
  String get appViewEndedTakenOverUnknown => 'Another connection took over the remote app';

  @override
  String get appViewEndedHost => 'The other computer ended the remote app';

  @override
  String get appViewEndedFailed => 'The remote app stopped because of an error';

  @override
  String appViewEndedBecause(String reason) {
    return 'The remote app ended: $reason';
  }

  @override
  String get appViewEndedBody =>
      'The windows that were brought over are back where they were on the other computer.';

  @override
  String get appViewEndedDisconnected => 'The connection ended, and so did the remote app';

  @override
  String get appPickerClearSearch => 'Clear';

  @override
  String get appViewFullDesktopAction => 'Switch to full desktop';

  @override
  String get appViewEndedBodyExited =>
      'It was closed over there, so there is nothing left to show here.';

  @override
  String get appWindowPaused => 'Paused';

  @override
  String get appWindowPausedHint => 'Click this window and it picks up again.';

  @override
  String get appWindowButtonClose => 'Close window';

  @override
  String get appWindowButtonMinimize => 'Minimize window';

  @override
  String get appWindowButtonMaximize => 'Maximize window';

  @override
  String get appWindowButtonRestore => 'Restore window size';

  @override
  String appViewStartFailedBecause(String app, String reason) {
    return '$app could not be opened: $reason';
  }

  @override
  String get sessionAssistNotAllowed => 'Not allowed by the other side';

  @override
  String get sessionAssistActionFailed => 'That did not work. Try again.';

  @override
  String get sessionAssistDenied => 'The other side did not allow this.';

  @override
  String get sessionAssistUnsupported => 'The other computer does not support this.';

  @override
  String get sessionAssistAudio => 'Remote audio';

  @override
  String get sessionAssistAudioSwitch => 'Remote audio';

  @override
  String get sessionAssistAudioHint =>
      'Play the sound of the other computer here. Voice calls are a separate switch.';

  @override
  String get sessionAssistVolume => 'Volume';

  @override
  String get sessionAssistPrivacy => 'Privacy mode';

  @override
  String get sessionAssistPrivacyHint =>
      'Blanks the other computer\'s screen while you work. You still see everything.';

  @override
  String get sessionAssistPrivacyBlockInput => 'Also lock the other computer\'s keyboard and mouse';

  @override
  String get sessionAssistPrivacyBlockInputHint =>
      'Whoever sits there cannot take over while it is on.';

  @override
  String get sessionAssistPrivacyBadge => 'Privacy mode on';

  @override
  String get sessionAssistPrivacyBadgeTip =>
      'The other computer\'s screen is black for people there.';

  @override
  String get sessionAssistPrivacyUnsupported => 'The other computer does not support privacy mode.';

  @override
  String get sessionAssistRecordTooltip => 'Record session';

  @override
  String get sessionAssistRecordingBadge => 'Recording';

  @override
  String get sessionAssistRecordTitle => 'Record this session';

  @override
  String get sessionAssistRecordBody =>
      'The picture is saved on this computer as it arrives. The file is not encrypted.';

  @override
  String get sessionAssistRecordFolder => 'Save to folder';

  @override
  String get sessionAssistRecordChoose => 'Choose…';

  @override
  String get sessionAssistRecordStart => 'Start recording';

  @override
  String get sessionAssistRecordStop => 'Stop recording';

  @override
  String get sessionAssistRecordingTo => 'Recording to';

  @override
  String get sessionAssistRecordCopyPath => 'Copy path';

  @override
  String get sessionAssistRecordReveal => 'Show in folder';

  @override
  String get sessionAssistRecordRevealFailed => 'Could not open the folder.';

  @override
  String get sessionAssistRecordRequired =>
      'The other computer\'s policy requires this session to be recorded, so it cannot be stopped.';

  @override
  String get sessionAssistFolderTitle => 'Choose a folder';

  @override
  String get sessionAssistFolderUp => 'Up one level';

  @override
  String get sessionAssistFolderSelect => 'Use this folder';

  @override
  String get sessionAssistFolderEmpty => 'No subfolders here';

  @override
  String get sessionAssistFolderError => 'This folder cannot be read.';

  @override
  String get sessionAssistPower => 'Remote power';

  @override
  String get sessionAssistPowerLock => 'Lock screen';

  @override
  String get sessionAssistPowerLogout => 'Sign out';

  @override
  String get sessionAssistPowerRestart => 'Restart';

  @override
  String get sessionAssistLockTitle => 'Lock the other computer?';

  @override
  String get sessionAssistLockBody =>
      'Its screen locks and whoever is there needs the password to continue. You stay connected and see the lock screen.';

  @override
  String get sessionAssistLockConfirm => 'Lock';

  @override
  String get sessionAssistLogoutTitle => 'Sign out of the other computer?';

  @override
  String get sessionAssistLogoutBody =>
      'The signed-in user is signed out. Unsaved work in their open apps may be lost, and this connection may end.';

  @override
  String get sessionAssistLogoutConfirm => 'Sign out';

  @override
  String get sessionAssistRestartTitle => 'Restart the other computer?';

  @override
  String get sessionAssistRestartBody =>
      'It restarts right away. Unsaved work in open apps may be lost.';

  @override
  String get sessionAssistRestartReconnect => 'Reconnect automatically after restart';

  @override
  String get sessionAssistRestartReconnectHint =>
      'KubeDesk waits up to 5 minutes for it to come back and resumes this session. The other computer must start KubeDesk by itself at boot.';

  @override
  String get sessionAssistRestartConfirm => 'Restart';

  @override
  String get sessionAssistRestartWaiting => 'Waiting for the other computer to restart…';

  @override
  String get sessionAssistRestartWaitingHint =>
      'The session resumes automatically once it is back. It gives up after 5 minutes.';

  @override
  String get sessionAssistRestartCancel => 'Cancel and disconnect';

  @override
  String get sessionAssistRestartTimedOut =>
      'The other computer did not come back after restarting.';

  @override
  String get sessionAssistHostViewOnlyBadge => 'The other side allows viewing only';

  @override
  String sessionAssistPermissionsOff(String list) {
    return 'The other side turned off: $list';
  }

  @override
  String sessionAssistPermissionsOn(String list) {
    return 'The other side turned on: $list';
  }

  @override
  String get sessionAssistListSeparator => ', ';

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
  String get sessionCodecNewSegment => 'Recording has started a new segment';

  @override
  String get sessionDisplayOpenWindow => 'Open in new window';

  @override
  String get sessionDisplayOpenTab => 'Open in tab';

  @override
  String get sessionDisplayMore => 'More for this display';

  @override
  String get sessionDisplayTiled => 'All displays (tiled)';

  @override
  String get sessionDisplayVirtualTag => 'Virtual';

  @override
  String get sessionDisplayMatchTag => 'Window match';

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
  String get sessionDisplayRemoveVirtual => 'Remove virtual display';

  @override
  String get sessionDisplayAddVirtual => 'Add virtual display';

  @override
  String get sessionDisplayAddingVirtual => 'Adding virtual display…';

  @override
  String sessionDisplayVirtualLocal(int width, int height) {
    return 'This screen\'s resolution, $width×$height (default)';
  }

  @override
  String sessionDisplayWindowTitle(String device, String display) {
    return '$device · $display';
  }

  @override
  String get sessionDisplayLimit =>
      'At most 4 displays can be shown at once. Close a display tab or window, or leave the tiled view first.';

  @override
  String get sessionDisplayActionFailed => 'The displays could not be changed. Try again.';

  @override
  String get sessionDisplayTiledScaleHint => 'The tiled view always fits the window';

  @override
  String get sessionDisplayGone => 'This display is no longer on the other computer.';

  @override
  String get sessionDisplayGoneClose => 'Close window';

  @override
  String get sessionDisplayFailNotFound => 'This display could not be found';

  @override
  String get sessionDisplayFailCapture => 'The other computer cannot capture this display';

  @override
  String get sessionDisplayFailEncode => 'The other computer cannot encode this display';

  @override
  String get sessionDisplayFailDecode => 'The picture of this display cannot be decoded here';

  @override
  String get sessionDisplayFailTexture => 'The picture of this display cannot be shown';

  @override
  String get sessionDisplayFailUnavailable => 'This display is not available right now';

  @override
  String get sessionVirtualErrDisabled =>
      'The other computer has not allowed virtual displays. On that computer, open Settings › Host security and turn on “Allow controllers to use virtual displays (experimental)”.';

  @override
  String get sessionVirtualErrUnsupported =>
      'The other computer cannot create virtual displays (it needs macOS 14 or later).';

  @override
  String get sessionVirtualErrPermission =>
      'This connection is not allowed to control the other computer, so it cannot add a virtual display. Ask the person there to allow it.';

  @override
  String get sessionVirtualErrSessionLimit =>
      'This connection already has a virtual display. Remove it before adding another.';

  @override
  String get sessionVirtualErrHostLimit =>
      'The other computer already has as many virtual displays as it allows (2). Remove one first.';

  @override
  String get sessionVirtualErrSize => 'That resolution is out of range. Pick a smaller one.';

  @override
  String get sessionVirtualErrCreation =>
      'The other computer could not create the virtual display. Try again in a moment.';

  @override
  String get sessionVirtualErrNotFound =>
      'That virtual display is gone, or it was not added by this connection.';

  @override
  String get sessionVirtualErrOther =>
      'The virtual display could not be added or removed. Try again.';

  @override
  String get sessionDisplayAddVirtualFailedTitle => 'Could not add a virtual display';

  @override
  String get sessionDisplayAddedVirtual =>
      'Virtual display added. Pick it in the display menu to see it.';

  @override
  String get sessionElevateEntry => 'Request administrator permission';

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
  String get sessionElevateBadgeTip =>
      'Administrator mode: you can operate administrator windows, UAC prompts and the lock screen.';

  @override
  String get sessionInputHintViewOnlyTitle => 'View-only mode is on';

  @override
  String get sessionInputHintViewOnlyBody => 'Clicks and keys are not sent to the other computer.';

  @override
  String get sessionInputHintTurnOff => 'Turn off';

  @override
  String get sessionInputHintDeniedTitle => 'The other side has not allowed control';

  @override
  String get sessionInputHintDeniedBody =>
      'You can only watch the screen. Ask them to switch on “Keyboard and mouse” in the control window on their computer.';

  @override
  String get sessionHostViewOnlyBadgeTip =>
      'You can watch but not control. Only the other side can change this.';

  @override
  String get sessionReconnect => 'Reconnect';

  @override
  String get sessionEndedPermissionDenied => 'The other side withdrew your access.';

  @override
  String get sessionEndedPermissionDeniedHint => 'Ask them to allow it again, then reconnect.';

  @override
  String get sessionEndedRemoteHint => 'They may have disconnected on purpose or closed the app.';

  @override
  String get sessionEndedOfflineHint =>
      'Check that the other computer is on and online, then reconnect.';

  @override
  String get sessionEndedTimeoutHint =>
      'Make sure someone is there to allow the connection, or that unattended access is set up.';

  @override
  String get sessionEndedNetworkHint => 'Check your network, then reconnect.';

  @override
  String get sessionEndedUnknownHint =>
      'Reconnect. If it keeps happening, check the network and the other computer.';

  @override
  String get sessionLinkStalled => 'Network unstable, waiting for the other side…';

  @override
  String get sessionLinkReconnecting => 'Network unstable, reconnecting…';

  @override
  String sessionLinkReconnectingAttempt(int attempt) {
    return 'Network unstable, reconnecting… (attempt $attempt)';
  }

  @override
  String sessionLinkSilentFor(int seconds) {
    return 'Nothing has arrived from the other side for $seconds s. The picture carries on by itself once it recovers.';
  }

  @override
  String get sessionLinkWillResume =>
      'The picture carries on by itself once the connection recovers.';

  @override
  String get sessionHostInputBadge => 'Your actions may not arrive';

  @override
  String get sessionHostInputSecureTitle =>
      'The other computer is showing a sign-in or administrator prompt';

  @override
  String get sessionHostInputSecureBody =>
      'Your actions are still sent, but they may not reach it: only a computer with the background service installed can be controlled there. Ask them to install the service, or to deal with that window themselves.';

  @override
  String get sessionHostInputAccessTitle => 'The other Mac has not allowed Accessibility yet';

  @override
  String get sessionHostInputAccessBody =>
      'Your actions are still sent, but they may not arrive. Ask them to allow the app under System Settings → Privacy & Security → Accessibility.';

  @override
  String get sessionHostInputElevatedTitle =>
      'The other computer is showing an administrator window';

  @override
  String get sessionHostInputElevatedBody =>
      'Your actions are still sent, but that window runs with more rights than this app, so the system may block them. Ask them to close it or to install the background service, or click another window to carry on.';

  @override
  String get sessionHostInputFailedTitle =>
      'The other computer may not be receiving your keyboard and mouse';

  @override
  String get sessionHostInputFailedBody =>
      'Your actions are still sent, but input keeps failing there. Ask them to check the system permissions and restart the app. If it persists, they should look into it on their side.';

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
  String get sessionEndedPeerSessionLost =>
      'The session was lost and could not be restored. Connect again to continue.';

  @override
  String get sessionEndedByPolicy => 'A server or administrator rule ended this session.';

  @override
  String get sessionEndedByPolicyHint =>
      'It is a rule, not a network fault. Ask your administrator if you need to continue.';

  @override
  String sessionDisplaySwitched(int number, int width, int height) {
    return 'Now showing: display $number ($width × $height)';
  }

  @override
  String sessionDisplaySwitchedPlain(int number) {
    return 'Now showing: display $number';
  }

  @override
  String get sessionToolbarMore => 'More';

  @override
  String get gameModeTitle => 'Game mode';

  @override
  String get gameModeHint => 'Higher frame rate and lower latency, for games.';

  @override
  String gameModeTarget(int fps, String mbps) {
    return 'Up to $fps fps · $mbps Mbps';
  }

  @override
  String get gameModeUnsupported =>
      'The other computer does not support game mode yet. It is usually an older version; update it to use game mode.';

  @override
  String get gameModeErrorUnsupported => 'The other computer does not support game mode.';

  @override
  String get gameModeEnableFailed => 'Could not turn on game mode. Try again in a moment.';

  @override
  String get gameModeDisableFailed => 'Could not turn off game mode. Try again in a moment.';

  @override
  String get gameModeQualityNote => 'Game mode is on. Picture quality is set by game mode.';

  @override
  String get gameModeHudTitle => 'Performance overlay';

  @override
  String get gameModeHudHint => 'Frame rate, latency and bitrate in the top left corner.';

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
    return 'Frame rate $fps, latency $rtt milliseconds, bitrate $mbps megabits per second';
  }

  @override
  String get gameModeSuggestBody =>
      'You are on a direct local connection. Turn on game mode for a higher frame rate and lower latency.';

  @override
  String get gameModeSuggestTurnOn => 'Turn on';

  @override
  String get gameModeSuggestDismiss => 'No thanks';

  @override
  String get gameModeLockMouse => 'Lock mouse';

  @override
  String gameModeLockMouseHint(String shortcut) {
    return 'Shortcut: $shortcut. Press it again to release.';
  }

  @override
  String get gameModeLockMouseViewOnly => 'Turn off view only to lock the mouse.';

  @override
  String get gameModeLockMouseFailed =>
      'Could not lock the mouse. Make sure the picture can be controlled and this window is in front.';

  @override
  String gameModeLockTip(String shortcut) {
    return 'Press $shortcut to lock the mouse (good for first-person games)';
  }

  @override
  String gameModeLocked(String shortcut) {
    return 'Mouse locked · press $shortcut to release';
  }

  @override
  String get gameModeLockedPlain => 'Mouse locked';

  @override
  String get gameModeUnlocked => 'Mouse released';

  @override
  String get sessionInputMethod => 'Input method';

  @override
  String get sessionInputMethodLocal => 'Use this computer\'s input method';

  @override
  String get sessionInputMethodLocalHint => 'Type here; the finished text is sent.';

  @override
  String get sessionInputMethodRemote => 'Use the other computer\'s input method';

  @override
  String get sessionInputMethodRemoteHint =>
      'Keys are sent as they are; the other computer composes the text.';

  @override
  String get sessionInputMethodFailed => 'Could not change the input method';

  @override
  String sessionInputSourceTip(String name) {
    return 'Input source of the other computer: $name';
  }

  @override
  String get sessionInputSourceSwitchHint => 'Click to switch to the next one';

  @override
  String get sessionInputSourceSwitchFailed =>
      'Could not switch the other computer\'s input source';

  @override
  String get sessionMacShortcuts => 'Mac-style shortcuts';

  @override
  String get sessionMacShortcutsHint => 'Ctrl acts as Command, Win as Control';

  @override
  String get sessionMacShortcutsFailed => 'Could not change the shortcut mapping';

  @override
  String get sessionClipboardCopiedHere => 'Copied to this computer';

  @override
  String get sessionClipboardKindText => 'Text';

  @override
  String get sessionClipboardKindImage => 'Image';

  @override
  String get sessionClipboardKindFiles => 'Files';

  @override
  String get sessionClipboardFailed => 'Could not change clipboard sync';

  @override
  String sessionLoadTitle(String peer) {
    return 'Connecting to $peer';
  }

  @override
  String sessionLoadTitleAgain(String peer) {
    return 'Reconnecting to $peer';
  }

  @override
  String get sessionLoadStepServer => 'Reach device';

  @override
  String get sessionLoadStepSecure => 'Secure link';

  @override
  String get sessionLoadStepApproval => 'Approval';

  @override
  String get sessionLoadStepPicture => 'Screen';

  @override
  String sessionLoadServer(String peer) {
    return 'Looking for $peer and opening a route to it…';
  }

  @override
  String sessionLoadSecure(String peer) {
    return 'Setting up an encrypted link. Only you and $peer can read what passes through.';
  }

  @override
  String sessionLoadApproval(String peer) {
    return 'Waiting for $peer to accept. Ask them to click Allow.';
  }

  @override
  String get sessionLoadPicture => 'Connected and encrypted. Bringing up the screen…';

  @override
  String sessionLoadServerAgain(String peer) {
    return 'The link was interrupted. Getting back to $peer…';
  }

  @override
  String sessionLoadSecureAgain(String peer) {
    return '$peer answered. Verifying identity again…';
  }

  @override
  String sessionLoadApprovalAgain(String peer) {
    return 'Waiting for $peer to accept the reconnection…';
  }

  @override
  String get sessionLoadPictureAgain => 'Reconnected. Waiting for the picture to resume…';

  @override
  String sessionLoadSlowServer(String peer) {
    return 'This is taking longer than usual. The network may be slow, or the connection may be moving to a relay route. A few more seconds is normal. If it drags on, check that $peer is switched on and online.';
  }

  @override
  String get sessionLoadSlowSecure =>
      'The identity check is slow, which usually means a weak network. It carries on by itself.';

  @override
  String sessionLoadSlowApproval(String peer) {
    return 'No answer yet. $peer may be away from the computer, or the Allow prompt may be hidden behind other windows. You could get in touch and ask them to take a look.';
  }

  @override
  String get sessionLoadSlowPicture =>
      'The picture is slow to start. The other computer may be locked, asleep or busy preparing its screen, or the network is slow. It shows up as soon as it arrives.';

  @override
  String sessionLoadSlowAgain(String peer) {
    return 'Still trying to reach $peer. It may have lost its network or gone to sleep. You can keep waiting, or cancel.';
  }

  @override
  String sessionLoadElapsed(int seconds) {
    return '$seconds s so far';
  }

  @override
  String get sessionLoadCancel => 'Cancel connection';

  @override
  String get sessionMatchTitle => 'Match window size';

  @override
  String get sessionMatchHint =>
      'The other screen follows this window\'s size, so there are no black bars';

  @override
  String get sessionMatchStartingCancel => 'Turning on… (click again to cancel)';

  @override
  String get sessionMatchTakingOverCancel => 'Taking over… (click again to cancel)';

  @override
  String sessionMatchOpeningTo(int width, int height) {
    return 'Matching the window $width×$height…';
  }

  @override
  String get sessionMatchOpeningDetail =>
      'The other computer is preparing a screen the size of this window. Clicks and keys are not sent meanwhile.';

  @override
  String sessionMatchAdjustingTo(int width, int height) {
    return 'Adjusting to $width×$height…';
  }

  @override
  String get sessionMatchAdjustingDetail =>
      'The other computer is changing the size of its screen. Clicks and keys are not sent meanwhile.';

  @override
  String get sessionMatchCanceling => 'Canceling…';

  @override
  String get sessionMatchCancelingDetail =>
      'The other computer is stopping and putting back what it has already moved.';

  @override
  String get sessionMatchClosing => 'Restoring…';

  @override
  String get sessionMatchClosingDetail =>
      'The other computer is putting its windows and screen back the way they were.';

  @override
  String get sessionMatchSlowWait =>
      'This is taking longer than usual. The connection may be slow; still waiting for the other computer…';

  @override
  String get sessionMatchStuckWait =>
      'Still nothing? You can disconnect with the button at the right end of the toolbar. The other computer restores itself.';

  @override
  String get sessionMatchBusyWhy => 'Window matching is switching. Try again once it is done.';

  @override
  String get sessionMatchHiDpiLater => 'Applied once the picture of the new size has arrived';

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
    return 'Following paused while tiled ($width×$height)';
  }

  @override
  String sessionMatchPausedOther(int width, int height) {
    return 'Following paused while another display is shown ($width×$height)';
  }

  @override
  String sessionMatchUnavailable(String reason) {
    return 'Unavailable: $reason';
  }

  @override
  String sessionMatchHiDpiMenu(String value) {
    return 'HiDPI: $value';
  }

  @override
  String get sessionMatchHiDpiAuto => 'Auto (on from 175% scaling)';

  @override
  String get sessionMatchHiDpiAutoShort => 'Auto';

  @override
  String get sessionMatchHiDpiOn => 'On';

  @override
  String get sessionMatchHiDpiOff => 'Off';

  @override
  String get sessionMatchOldHost =>
      'The other computer\'s app is out of date: to show another display, turn off “Match window size” first';

  @override
  String get sessionMatchScaleHint =>
      'While the window is matched, the picture always fits the window';

  @override
  String sessionMatchFailedStart(String reason) {
    return 'Window matching did not start: $reason. Showing the normal picture.';
  }

  @override
  String sessionMatchFailedResize(String reason) {
    return 'Window matching could not follow the window size: $reason. The picture keeps its last size and tries again when the window changes.';
  }

  @override
  String get sessionMatchEndedByHost =>
      'The other computer ended window matching. Showing the normal picture; you can turn it on again from the display menu.';

  @override
  String get sessionMatchRestoredByHost =>
      'The other computer ended window matching with its local controls and put the desktop back. Showing the normal picture; you can turn it on again from the display menu.';

  @override
  String sessionMatchEndedBecause(String reason) {
    return 'Window matching ended: $reason. Showing the normal picture.';
  }

  @override
  String sessionMatchOccupiedBy(String name) {
    return '$name is using it';
  }

  @override
  String get sessionMatchTakeOver => 'Take over';

  @override
  String sessionMatchTakeOverHint(String name) {
    return '$name returns to the normal picture and this window\'s size is used';
  }

  @override
  String get sessionMatchTakeOverHintUnknown =>
      'The other connection returns to the normal picture and this window\'s size is used';

  @override
  String get sessionMatchTakeOverNeedControl => 'Take control first, then take over';

  @override
  String get sessionMatchTakingOver => 'Taking over…';

  @override
  String get sessionMatchTakingOverHint =>
      'Restoring the old match and opening yours. This can take a few seconds.';

  @override
  String get sessionMatchTakingOverDetail =>
      'The other computer puts the old match back first, then opens one for this window. This takes a few seconds.';

  @override
  String sessionMatchFailedStartNeedControl(String reason) {
    return 'Window matching did not start: $reason. Showing the normal picture. Take control first to take over.';
  }

  @override
  String sessionMatchTakenOver(String name) {
    return 'Window matching was taken over by $name. Showing the normal picture; to get it back, take it over from the display menu.';
  }

  @override
  String get sessionMatchTakenOverUnknown =>
      'Window matching was taken over by another connection. Showing the normal picture; to get it back, take it over from the display menu.';

  @override
  String sessionMatchTakeOverFailed(String reason) {
    return 'Could not take over window matching: $reason';
  }

  @override
  String get sessionMatchTakeOverWhyControl => 'you do not have control, take control first';

  @override
  String get sessionMatchTakeOverWhyUnsupported =>
      'the other computer\'s version cannot do this, update it and try again';

  @override
  String get sessionMatchTakeOverWhyMove =>
      'the other connection did not let go in time, try again in a moment';

  @override
  String get sessionMatchWhyDisabled =>
      'the other computer has not allowed virtual displays (turn it on in its Settings › Host security)';

  @override
  String get sessionMatchWhyUnsupported =>
      'the other computer does not support it (it needs macOS 14 or later)';

  @override
  String get sessionMatchWhyPermission => 'this connection may not control the other computer';

  @override
  String get sessionMatchWhySessionLimit =>
      'this connection already has a virtual display or a workspace window, and it can only use one at a time; close that one first and try again';

  @override
  String get sessionMatchWhyHostLimit =>
      'the other computer has reached its limit of virtual displays; try again once another connection has let one go';

  @override
  String get sessionMatchWhySize =>
      'the window size is out of the range the other computer can make; resize the window and try again';

  @override
  String get sessionMatchWhyCreation =>
      'the other computer could not create the screen; try again in a moment';

  @override
  String get sessionMatchWhyNotFound => 'the matched display is gone';

  @override
  String get sessionMatchWhyOccupied => 'another connection is using it';

  @override
  String get sessionMatchWhyAccessibility =>
      'the other computer has not given the app Accessibility permission, so it cannot move windows; allow it in System Settings there';

  @override
  String get sessionMatchWhyMove => 'the other computer could not move its windows';

  @override
  String get sessionMatchWhyTimeout =>
      'the other computer did not answer in time, the connection may be slow';

  @override
  String get sessionMatchWhyRateLimited =>
      'too many requests in a short time, wait a moment and try again';

  @override
  String sessionMatchWhyUnknown(String code) {
    return 'the other computer reported an error that this version does not know ($code)';
  }

  @override
  String get sessionMatchWhyNone => 'no reason was given';

  @override
  String get sessionMatchWhyOther => 'something went wrong';

  @override
  String get sessionPrefShowCursor => 'Show remote cursor';

  @override
  String get sessionPrefSwapButtons => 'Swap mouse buttons';

  @override
  String get sessionPrefThisSessionOnly => 'This session only. The starting value is in Settings.';

  @override
  String get sessionVirtualGroupCommon => 'Common sizes';

  @override
  String get sessionVirtualGroupMore => 'More sizes';

  @override
  String get sessionVirtualGroupLaptop => 'Laptops';

  @override
  String get sessionVirtualGroupSmall => 'Smaller screens';

  @override
  String get sessionVirtualGroupPortrait => 'Portrait';

  @override
  String get sessionVirtualGroupTablet => 'Tablets';

  @override
  String get sessionVirtualTagFullHd => 'Full HD';

  @override
  String get sessionVirtualTagQhd => '2K';

  @override
  String get sessionVirtualTagUhd => '4K';

  @override
  String get sessionVirtualTagLaptopCompact => 'Compact laptop';

  @override
  String get sessionVirtualTagLaptop => 'Laptop';

  @override
  String get sessionVirtualTagLaptopSharp => 'Laptop, sharp';

  @override
  String get sessionVirtualTagLaptopLarge => 'Large laptop, sharp';

  @override
  String get sessionVirtualTagHd => 'HD';

  @override
  String get sessionVirtualTagHdPlus => 'HD+';

  @override
  String get sessionVirtualTagLaptopOld => 'Older laptop';

  @override
  String get sessionVirtualTagPortrait => 'Portrait';

  @override
  String get sessionVirtualTagPortraitQhd => 'Portrait 2K';

  @override
  String get sessionVirtualTagTablet => 'Tablet';

  @override
  String get sessionVirtualTagTabletLarge => 'Large tablet';

  @override
  String get sessionVirtualCustomEntry => 'Custom size…';

  @override
  String get sessionVirtualCustomTitle => 'Custom virtual display size';

  @override
  String get sessionVirtualCustomIntro => 'Pick the size of the new screen, in pixels.';

  @override
  String get sessionVirtualCustomWidth => 'Width';

  @override
  String get sessionVirtualCustomHeight => 'Height';

  @override
  String get sessionVirtualCustomSwap => 'Swap width and height';

  @override
  String sessionVirtualCustomHelp(int min, int max) {
    return 'Even numbers from $min to $max pixels on each side.';
  }

  @override
  String sessionVirtualCustomRatio(String ratio) {
    return 'Aspect ratio $ratio';
  }

  @override
  String sessionVirtualCustomErrMin(int min) {
    return 'At least $min';
  }

  @override
  String sessionVirtualCustomErrMax(int max) {
    return 'At most $max';
  }

  @override
  String get sessionVirtualCustomErrEven => 'Use an even number';

  @override
  String sessionVirtualCustomErrPixels(String limit) {
    return 'That is too many pixels in all. Keep width × height under $limit million.';
  }

  @override
  String get sessionVirtualCustomAdd => 'Add display';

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
  String get winSessionBadgeTip => 'The Windows session you are looking at.';

  @override
  String get winSessionBadgeTipSwitch =>
      'The Windows session you are looking at. Press to switch to another one.';

  @override
  String get winSessionDisconnectedShort => 'disconnected';

  @override
  String get winSessionPickerTitle => 'Choose a Windows session';

  @override
  String winSessionPickerIntro(String name) {
    return '$name has more than one Windows session. Choose the one you want to see and control.';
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
  String get winSessionSwitching => 'Switching…';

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
  String get winSessionSection => 'Windows session';

  @override
  String get sessionDisplaysSection => 'Displays';

  @override
  String get sessionToolbarDisplaysAndSessions => 'Switch display or Windows session';

  @override
  String get winSessionSwitchTip => 'Switch Windows session';

  @override
  String get winSessionMenuWhy => 'Disconnected. You can pick it again after they reconnect.';

  @override
  String get winSessionErrOther => 'Switching did not work.';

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
  String get winSessionWhySwap =>
      'Swapping who controls whom does not work in a Remote Desktop session. Switch to the console session first.';

  @override
  String get settingsOpenDisplayTabs => 'Open a tab for each display on connection';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsSectionServer => 'Server';

  @override
  String get settingsSectionAppearance => 'Appearance';

  @override
  String get settingsSectionConnection => 'Connection defaults';

  @override
  String get settingsSectionSecurity => 'Security of this device';

  @override
  String get settingsSectionSystem => 'System';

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
  String get settingsTabBar => 'Tab bar position';

  @override
  String get settingsTabBarHint => 'Where the tabs of a window are shown.';

  @override
  String get settingsTabBarTop => 'Top';

  @override
  String get settingsTabBarLeft => 'Left';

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
  String get settingsQualityHint => 'Used by new sessions; you can change it during a session.';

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
  String get settingsMacShortcuts => 'Mac-style shortcuts';

  @override
  String get settingsMacShortcutsHint =>
      'When a Windows or Linux computer controls a Mac, Ctrl acts as Command and Win as Control. A session can still turn it off.';

  @override
  String get settingsDefaultPermissions => 'Default permissions';

  @override
  String get settingsDefaultPermissionsHint =>
      'Pre-selected in the confirmation window. Viewing is always allowed.';

  @override
  String get settingsPermissionLocked => 'Always on';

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
  String get settingsFixedPasswordSetAction => 'Set password…';

  @override
  String get settingsFixedPasswordChangeAction => 'Change password…';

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
  String settingsFixedPasswordServiceLength(int min, int max) {
    return 'Use $min–$max UTF-8 bytes for background hosting';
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
  String get settingsDiagTitle => 'Diagnostics: this app’s own identity';

  @override
  String get settingsDiagHint =>
      'The background service hosts this computer, so the ID above is the one to give out. The app has an identity of its own that is shown here only for troubleshooting. Do not use it to connect.';

  @override
  String get settingsBackgroundLinuxHint =>
      'The background service runs under systemd and starts with the computer, so it can be reached with this window closed. To stop or remove it, use systemd or your package manager.';

  @override
  String get settingsBackgroundLinuxStoppedHint =>
      'The background service is installed but not running. Start it with systemd. To remove it, use your package manager.';

  @override
  String get settingsUnattendedBackgroundStoppedLinux =>
      'The service is installed but not running. Start it with systemd: sudo systemctl start kubedesk-agent.';

  @override
  String get settingsUnattendedSleepBodyLinux =>
      'While someone is connected, KubeDesk keeps this computer from going to sleep, and lets it sleep again once everyone has disconnected. With nobody connected, a sleeping computer can’t be reached, so in your system settings turn automatic sleep off or set it much longer.';

  @override
  String get settingsUnattendedFixedAdminOnly =>
      'Not set yet. Only an administrator of this computer can set it.';

  @override
  String get settingsUnattendedApprovalAdminOnly =>
      'It is set to “Always ask me to confirm”. Only an administrator of this computer can change that.';

  @override
  String get settingsServiceReadOnlyNote =>
      'You’re not an administrator of this computer, so you can only view these settings. A member of the sudo, admin or wheel group can change them.';

  @override
  String get settingsErrAdminOnly =>
      'This sign-in can’t change this. Ask an administrator of this computer.';

  @override
  String get homeAdminOnly => 'Only an administrator can change this.';

  @override
  String get settingsDrmTitle => 'Screen capture at sign-in and lock screens (DRM)';

  @override
  String get settingsDrmHint =>
      'When on, the service reads the screen straight from the graphics card on the Wayland sign-in screen, on the lock screen, and whenever the desktop portal has not given permission, and it types with a virtual keyboard and mouse. This lets you sign in and unlock this computer remotely.';

  @override
  String get settingsProxyTitle => 'Network proxy';

  @override
  String get settingsProxyHint => 'Reach the network through a SOCKS5 or HTTP proxy.';

  @override
  String get settingsProxyOnHint =>
      'On: connections only go through the server relay, never direct.';

  @override
  String get settingsProxyOff => 'Off';

  @override
  String get settingsProxyEdit => 'Set up…';

  @override
  String get settingsProxySaved => 'Proxy saved';

  @override
  String get settingsProxySavedOff => 'Proxy turned off';

  @override
  String get settingsProxyKindNone => 'None';

  @override
  String get settingsProxyRelayNote =>
      'When on, connections only go through the server relay, never direct. Speed depends on the server, and local-network and direct connections are not used.';

  @override
  String get settingsProxyHost => 'Host';

  @override
  String get settingsProxyPort => 'Port';

  @override
  String get settingsProxyUser => 'User name';

  @override
  String get settingsProxyPassword => 'Password';

  @override
  String get settingsProxyOptional => 'Optional';

  @override
  String get settingsProxyErrHost => 'Enter a valid proxy host, for example proxy.example.com';

  @override
  String get settingsProxyErrPort => 'The port must be between 1 and 65535';

  @override
  String get settingsProxySavedUnreachableTitle =>
      'Proxy saved, but the server can’t be reached yet';

  @override
  String get settingsProxySavedUnreachableBody =>
      'Check the proxy address, port and account. You can fix them and save again.';

  @override
  String get settingsDisplayScale => 'Default scaling';

  @override
  String get settingsDisplayScaleHint =>
      'New sessions start with this. You can still change it inside a session without touching this setting.';

  @override
  String get settingsDisplayScaleFit => 'Fit window';

  @override
  String get settingsDisplayScaleOriginal => 'Original size';

  @override
  String get settingsDisplayScaleStretch => 'Stretch to fill';

  @override
  String get settingsDisplayCursor => 'Show the remote cursor';

  @override
  String get settingsDisplayCursorHint =>
      'Turn off to see only your own pointer. Applies to sessions opened afterwards.';

  @override
  String get settingsDisplaySwapButtons => 'Swap left and right mouse buttons';

  @override
  String get settingsDisplaySwapButtonsHint =>
      'The left button acts as the right one and the other way round. Applies to sessions opened afterwards.';

  @override
  String get settingsDeviceNameTitle => 'Device name';

  @override
  String get settingsDeviceNameRowHint => 'This is the name other people see in their lists.';

  @override
  String get settingsDeviceNameEdit => 'Rename…';

  @override
  String get settingsDeviceNameHint =>
      'The name syncs to the server, so others see the new name too. Your device ID does not change.';

  @override
  String get settingsDeviceNameLabel => 'Device name';

  @override
  String get settingsDeviceNameInvalid =>
      'The name can’t be empty or longer than 128 bytes (a Chinese character takes about 3)';

  @override
  String get settingsDeviceNameSaved => 'Device name updated';

  @override
  String get settingsBackgroundTitle => 'Run in the background (unattended)';

  @override
  String get settingsBackgroundMacHint =>
      'Runs in the background after you log in, so this computer can still be reached when this window is closed. It keeps the same device ID.';

  @override
  String get settingsBackgroundWindowsHint =>
      'The installed edition runs as a system service, so the lock screen and sign-in screen can be controlled too.';

  @override
  String get settingsBackgroundAfterInstall => 'Available after installing';

  @override
  String get settingsBackgroundAfterInstallHint =>
      'The portable edition can only be controlled while the app is open and you are signed in. Installing enables background running.';

  @override
  String get settingsBackgroundRunning => 'Running';

  @override
  String get settingsBackgroundStopped => 'Not running';

  @override
  String get settingsDeviceNameEditTip => 'Rename this device';

  @override
  String get settingsProxyErrLogin =>
      'Login not accepted: a password needs a user name, an HTTP user name cannot contain a colon, and a SOCKS5 login needs both a user name and a password.';

  @override
  String get settingsErrLocked => 'Settings are locked. Enter your PIN first.';

  @override
  String get settingsErrWrongPin => 'That PIN is not correct';

  @override
  String get settingsErrRateLimited =>
      'Too many wrong attempts. Please wait about a minute and try again.';

  @override
  String get settingsErrManaged => 'This is set by your administrator and cannot be changed here.';

  @override
  String get settingsErrInvalid => 'That value is not valid. Please check it and try again.';

  @override
  String get settingsErrNetwork => 'Cannot reach the server. Check your connection and try again.';

  @override
  String get settingsErrGeneric => 'That didn’t work. Please try again.';

  @override
  String get settingsSavedUnreachable => 'Saved, but the server can’t be reached right now.';

  @override
  String get settingsAcceptTitle => 'How to accept connections';

  @override
  String get settingsAcceptHint =>
      'When someone connects to this computer: let them straight in, or wait for you to confirm here.';

  @override
  String get settingsAcceptRecommended => 'Recommended';

  @override
  String get settingsAcceptManaged => 'Required by your administrator';

  @override
  String get settingsAcceptFixedTitle =>
      'Fixed password connects directly; one-time passwords need confirmation';

  @override
  String get settingsAcceptFixedHint =>
      'People using the fixed password go straight in, which suits unattended access. Anyone using a one-time password, or no password, needs you to confirm on this computer.';

  @override
  String get settingsAcceptPasswordTitle => 'Connect directly when the password is correct';

  @override
  String get settingsAcceptPasswordHint =>
      'Neither the fixed nor the one-time password needs a confirmation: a correct password gets in. Choose this only if one-time passwords stay with the right people.';

  @override
  String get settingsAcceptAlwaysTitle => 'Always ask me to confirm';

  @override
  String get settingsAcceptAlwaysHint =>
      'Every connection waits for your click on this computer, even with the right password. Nobody can get in while you are away.';

  @override
  String get settingsUnlockTitle => 'Enter your PIN to unlock settings';

  @override
  String get settingsUnlockBody =>
      'This setting is protected by the settings lock. Once unlocked, you can make changes for 5 minutes.';

  @override
  String get settingsUnlockAction => 'Unlock';

  @override
  String get settingsLockPinLabel => 'PIN';

  @override
  String get settingsLockedBannerTitle => 'Settings are locked';

  @override
  String get settingsLockedBannerBody =>
      'Enter your PIN to change the server, proxy and security settings.';

  @override
  String get settingsLockedMarkTip => 'Locked: enter your PIN before changing this';

  @override
  String get settingsLockSection => 'Settings lock';

  @override
  String get settingsLockTitle => 'Protect settings with a PIN';

  @override
  String get settingsLockHint =>
      'With a PIN set, changing the server, proxy and security settings needs the PIN first. An unlock lasts 5 minutes and ends when the app quits. It stops casual changes; it is not strong isolation. For strict control, use administrator policy.';

  @override
  String get settingsLockStatusOff => 'No PIN set';

  @override
  String get settingsLockStatusLocked => 'Locked';

  @override
  String get settingsLockStatusUnlocked => 'Unlocked';

  @override
  String settingsLockStatusUnlockedLeft(String time) {
    return 'Unlocked · $time left';
  }

  @override
  String get settingsLockSetAction => 'Set PIN…';

  @override
  String get settingsLockChangeAction => 'Change PIN…';

  @override
  String get settingsLockNowAction => 'Lock now';

  @override
  String get settingsLockClearAction => 'Remove PIN';

  @override
  String get settingsLockedToast => 'Settings locked';

  @override
  String get settingsLockPinSaved => 'PIN saved. Settings are now locked.';

  @override
  String get settingsLockPinCleared => 'PIN removed';

  @override
  String get settingsLockClearTitle => 'Remove the PIN?';

  @override
  String get settingsLockClearBody =>
      'Without a PIN, anyone who can use this computer can change these settings.';

  @override
  String get settingsLockSetTitle => 'Set a PIN';

  @override
  String get settingsLockChangeTitle => 'Change the PIN';

  @override
  String get settingsLockPinRequirement => 'Use 4 to 12 digits.';

  @override
  String get settingsLockPinNew => 'New PIN';

  @override
  String get settingsLockPinConfirm => 'Enter it again';

  @override
  String get settingsLockPinInvalid => 'The PIN needs 4 to 12 digits';

  @override
  String get settingsLockPinMismatch => 'The PINs do not match';

  @override
  String get settingsHostSecTitle => 'Host security';

  @override
  String get settingsFraudTitle => 'Scam warnings';

  @override
  String get settingsFraudHint =>
      'When a device that has never connected to this computer asks to connect, you are shown a scam warning and Allow stays locked for 5 seconds. A fixed password set or changed in the last 24 hours also needs your confirmation when a new device uses it.';

  @override
  String get settingsFraudNoteTitle => 'Scam warning';

  @override
  String get settingsFraudNoteFixed =>
      'Never give your ID and this password to someone you don\'t know. People claiming to be support staff, police, a bank or a platform who ask you to set a password and read it out are almost certainly scammers.';

  @override
  String get settingsFraudNoteAccept =>
      'With this option, anyone who has the password gets in without your confirmation. Never read the password out to someone you don\'t know: people claiming to be support staff, police or a bank who ask for it are almost certainly scammers.';

  @override
  String get settingsHostSecManaged => 'Set by your administrator';

  @override
  String get settingsHostSecErrIdle => 'Enter a number of minutes from 0 to 1440.';

  @override
  String get settingsHostSecErrAllowlist => 'The list contains an address that is not valid.';

  @override
  String get settingsHostSecErrDirectory => 'That folder path is not valid.';

  @override
  String get settingsHostSecMinutes => 'min';

  @override
  String get settingsHostSecIdleTitle => 'Disconnect when idle';

  @override
  String get settingsHostSecIdleHint =>
      'End the session when the other side has done nothing for this long. 0 turns it off.';

  @override
  String get settingsHostSecIdleNone => 'Idle disconnect is off.';

  @override
  String settingsHostSecIdleLocalOnly(int minutes) {
    return 'In effect: $minutes min, set on this computer.';
  }

  @override
  String settingsHostSecIdleServerOnly(int minutes) {
    return 'In effect: $minutes min from the server policy (nothing set here).';
  }

  @override
  String settingsHostSecIdleBoth(int server, int local, int effective) {
    return 'Server policy $server min, this computer $local min. The shorter one, $effective min, applies.';
  }

  @override
  String get settingsHostSecAllowlistTitle => 'IP allowlist';

  @override
  String get settingsHostSecAllowlistHint =>
      'Only accept connections from these addresses. Use an IP address or a network range; leave it empty for no limit.';

  @override
  String get settingsHostSecAllowlistInvalid =>
      'Not a valid IP or network, for example 192.0.2.10 or 192.0.2.0/24';

  @override
  String get settingsHostSecAllowlistDuplicate => 'Already in the list';

  @override
  String settingsHostSecAllowlistFull(int max) {
    return 'At most $max entries';
  }

  @override
  String settingsHostSecAllowlistRemove(String entry) {
    return 'Remove $entry';
  }

  @override
  String get settingsHostSecAllowlistAdd => 'Add';

  @override
  String get settingsHostSecAllowlistProxyWarning =>
      'Servers behind a reverse proxy may not see the real source address; once the list is on, those connections are refused.';

  @override
  String get settingsHostSecAllowlistOnTitle => 'Allowlist is on: other addresses are refused';

  @override
  String get settingsHostSecLockTitle => 'Lock the screen after a session';

  @override
  String get settingsHostSecLockHint =>
      'When the last session that could control this computer ends, its screen is locked.';

  @override
  String get settingsHostSecAwakeTitle => 'Stay awake while being controlled';

  @override
  String get settingsHostSecAwakeHint =>
      'Keeps this computer and its display awake while someone controls it, and restores normal sleep afterwards. A computer that is already asleep still can’t be reached.';

  @override
  String get settingsHostSecRecordTitle => 'Record incoming sessions automatically';

  @override
  String get settingsHostSecRecordHint =>
      'While someone controls this computer, record what this computer shows, on this computer.';

  @override
  String get settingsHostSecDirTitle => 'Recording folder';

  @override
  String get settingsHostSecDirHint =>
      'Type a folder on this computer. Leave it empty to use the default (the recordings folder in the data directory).';

  @override
  String get settingsHostSecDirDefault => 'Default folder';

  @override
  String get settingsHostSecDirReset => 'Use default';

  @override
  String get settingsHostSecVirtualTitle =>
      'Experimental: host the phone workspace on a virtual display';

  @override
  String get settingsHostSecVirtualHint =>
      'When on, the windows a phone workspace uses are moved to a virtual display, and the window layout on your real screens stays as it is.\nThis relies on an undocumented system feature, which may stop working after a system update. If that happens, it switches back to resizing the windows directly, automatically. Applies to new connections.';

  @override
  String get settingsFraudManaged => 'Turned off by your administrator';

  @override
  String get settingsUnattendedTitle => 'Unattended access';

  @override
  String get settingsUnattendedIntro =>
      'Reach this computer even when nobody is sitting at it. All of these need to be in place.';

  @override
  String get settingsUnattendedReady =>
      'Ready: the fixed password connects directly, with nobody at the computer.';

  @override
  String settingsUnattendedMissing(int count, String names) {
    return '$count to go: $names';
  }

  @override
  String get settingsUnattendedSeparator => ', ';

  @override
  String get settingsUnattendedPillReady => 'Ready';

  @override
  String settingsUnattendedPillMissing(int count) {
    return '$count to go';
  }

  @override
  String get settingsUnattendedOpen => 'Setup guide…';

  @override
  String get settingsUnattendedCheck => 'Check';

  @override
  String get settingsUnattendedSetUp => 'Setup guide';

  @override
  String get settingsUnattendedKindFixed => 'fixed password';

  @override
  String get settingsUnattendedKindBackground => 'run in the background';

  @override
  String get settingsUnattendedKindPermissions => 'system permissions';

  @override
  String get settingsUnattendedKindApproval => 'accept mode';

  @override
  String get settingsUnattendedFixedTitle => 'Fixed password';

  @override
  String get settingsUnattendedFixedMet => 'Set.';

  @override
  String get settingsUnattendedFixedMissing =>
      'Not set yet. A fixed password lets you connect without anyone at the computer.';

  @override
  String get settingsUnattendedFixedAction => 'Set password…';

  @override
  String get settingsUnattendedBackgroundMet =>
      'Running in the background; the computer can be reached with this window closed.';

  @override
  String get settingsUnattendedBackgroundMissing =>
      'Not turned on. Once this window is closed, the computer can’t be reached.';

  @override
  String settingsUnattendedBackgroundNeedsApproval(String name) {
    return 'One more step: in System Settings › General › Login Items & Extensions, turn on “$name”, then come back and turn background running on again.';
  }

  @override
  String get settingsUnattendedBackgroundNeedsServer =>
      'Connect to a trusted server in Settings before turning on background running.';

  @override
  String settingsUnattendedBackgroundFailed(String detail) {
    return 'Couldn’t turn on background running: $detail';
  }

  @override
  String settingsUnattendedBackgroundMacMissing(String product) {
    return 'Keeps this Mac reachable when the screen is locked or the $product window is closed. Without it, nobody can connect then.';
  }

  @override
  String settingsUnattendedBackgroundMacMet(String product) {
    return 'On. This Mac stays reachable when the screen is locked or the $product window is closed.';
  }

  @override
  String get settingsUnattendedBackgroundWorking => 'Turning on background running…';

  @override
  String get settingsUnattendedBackgroundDoneTitle => 'Background running is on';

  @override
  String settingsUnattendedBackgroundDoneBody(String product) {
    return 'People can still connect after the screen is locked or the $product window is closed.';
  }

  @override
  String get settingsUnattendedBackgroundDoneNext =>
      'Next, turn on Screen Recording and Accessibility for the background agent.';

  @override
  String get settingsUnattendedBackgroundApprovalTitle =>
      'One more step: allow it in System Settings';

  @override
  String settingsUnattendedBackgroundApprovalLead(String product) {
    return 'macOS needs you to approve this yourself before $product can run in the background.';
  }

  @override
  String get settingsUnattendedBackgroundApprovalStep1 =>
      'Choose “Open Login Items settings” below.';

  @override
  String settingsUnattendedBackgroundApprovalStep2(String name) {
    return 'Under General › Login Items & Extensions, turn on “$name”.';
  }

  @override
  String get settingsUnattendedBackgroundApprovalStep3 =>
      'Come back here. It checks again by itself, or choose “I’ve allowed it, check again”.';

  @override
  String get settingsUnattendedBackgroundApprovalOpen => 'Open Login Items settings';

  @override
  String get settingsUnattendedBackgroundApprovalRecheck => 'I’ve allowed it, check again';

  @override
  String settingsUnattendedBackgroundApprovalStillWaiting(String name) {
    return 'Not allowed yet. Make sure the switch for “$name” is on, then check again.';
  }

  @override
  String get settingsUnattendedBackgroundServerTitle => 'Connect to a trusted server first';

  @override
  String get settingsUnattendedBackgroundServerBody =>
      'Background running needs the server you set up. In Settings, connect to the server and confirm you trust it, then come back and turn this on.';

  @override
  String get settingsUnattendedBackgroundFailedTitle => 'Couldn’t turn on background running';

  @override
  String get settingsUnattendedBackgroundFailedSystem =>
      'macOS didn’t accept the request, so background running is still off. Try again. If it keeps failing, open the technical details and send us a screenshot.';

  @override
  String get settingsUnattendedBackgroundFailedOther =>
      'The background agent didn’t start, so background running is still off. Try again. If it keeps failing, open the technical details and send us a screenshot.';

  @override
  String get settingsUnattendedDetails => 'Technical details';

  @override
  String get settingsUnattendedBackgroundStopped =>
      'The service is installed but not running. Start it in the system’s service manager.';

  @override
  String get settingsUnattendedBackgroundAction => 'Turn on';

  @override
  String get settingsUnattendedPermissionsTitle => 'System permissions';

  @override
  String get settingsUnattendedPermissionsMet =>
      'Screen Recording and Accessibility are both allowed.';

  @override
  String get settingsUnattendedPermissionsMissing =>
      'Screen Recording or Accessibility is missing. Without them the screen can’t be seen or controlled.';

  @override
  String get settingsUnattendedPermissionsAction => 'Allow…';

  @override
  String get settingsUnattendedApprovalTitle => 'How to accept connections';

  @override
  String get settingsUnattendedApprovalMet => 'Nobody has to be there to click Allow.';

  @override
  String get settingsUnattendedApprovalMissing =>
      'It is set to “Always ask me to confirm”, so nobody can get in while you are away.';

  @override
  String get settingsUnattendedApprovalManaged =>
      'Your administrator requires a confirmation every time. It can’t be changed here.';

  @override
  String get settingsUnattendedApprovalAction => 'Use recommended';

  @override
  String get settingsUnattendedSleepTitle => 'A sleeping computer can’t be reached';

  @override
  String get settingsUnattendedSleepBody =>
      'In your system settings, turn automatic sleep off or set it much longer. The switch below keeps the computer awake while someone is connected to it.';

  @override
  String get vddInstallTitle => 'Install the virtual display driver';

  @override
  String get vddInstallLead =>
      'This is KubeDesk’s virtual display driver. It lets this computer have extra screens, which second screens use.';

  @override
  String get vddInstallCertificate =>
      'To install it, this computer creates a certificate that is only for this driver, and signs the driver with it. The private key is deleted right after, so the certificate can’t sign anything else.';

  @override
  String get vddInstallTrust =>
      'The public part of the certificate goes into the list of certificates this computer trusts, so that Windows accepts the driver.';

  @override
  String get vddInstallRemoval =>
      'If you remove the driver in Settings, or uninstall KubeDesk, the driver and the certificate are deleted together.';

  @override
  String get vddAdminNext => 'Next, Windows asks for administrator permission.';

  @override
  String get vddInstallAction => 'Install';

  @override
  String get vddInstalling => 'Installing the virtual display driver…';

  @override
  String get vddInstalled => 'Virtual display driver installed';

  @override
  String get vddRemoveTitle => 'Remove the virtual display driver?';

  @override
  String get vddRemoveBody =>
      'The driver and the certificate made for it are deleted together. Until you install it again, second screens and virtual displays on this computer don’t work.';

  @override
  String get vddRemoveAction => 'Remove';

  @override
  String get vddRemoving => 'Removing the virtual display driver…';

  @override
  String get vddRemoved => 'Virtual display driver removed';

  @override
  String get vddCertificateDeniedTitle => 'Windows didn’t accept the certificate';

  @override
  String get vddCertificateDeniedBody =>
      'A policy of your company or organisation may not allow certificates to be added on this computer. Contact your administrator. The rest of KubeDesk is not affected.';

  @override
  String get vddInstallFailedTitle => 'The driver wasn’t installed';

  @override
  String get vddInstallFailedBody =>
      'Setup didn’t succeed. You can try again; if it keeps failing, the log file says what happened.';

  @override
  String get vddRemoveFailedTitle => 'The driver wasn’t removed';

  @override
  String get vddRemoveFailedBody =>
      'Removal didn’t succeed. You can try again; if it keeps failing, the log file says what happened.';

  @override
  String get vddBusyTitle => 'Another driver task is running';

  @override
  String get vddBusyBody => 'Wait for it to finish, then try again.';

  @override
  String get vddUnavailableTitle => 'This copy of KubeDesk can’t manage the driver';

  @override
  String get vddUnavailableBody =>
      'Install KubeDesk with its installer first. A portable copy doesn’t include the driver.';

  @override
  String get vddUnknownBody => 'Something went wrong. Try again.';

  @override
  String get vddLogFile => 'Log file';

  @override
  String get vddLogCopy => 'Copy path';

  @override
  String get vddLogCopied => 'Path copied';

  @override
  String get secondSupportInstallDriver => 'Install driver';

  @override
  String get secondSupportInstallingDriver => 'Installing…';

  @override
  String get secondSupportNoDriverUnavailableBody =>
      'This copy of KubeDesk has no driver to install. It may be a portable copy, or its installation is incomplete. Install KubeDesk with its installer first, then come back here.';

  @override
  String get secondSessionToggleNoDriver =>
      'This computer has no virtual display driver yet. Install it in Nearby devices › Second screen.';

  @override
  String get settingsVddTitle => 'Virtual display driver';

  @override
  String get settingsVddHint =>
      'Second screens, and controllers that add a virtual display on this computer, need it.';

  @override
  String get settingsVddHintUnavailable =>
      'This copy of KubeDesk has no driver to install. Install KubeDesk with its installer first.';

  @override
  String get settingsVddInstalled => 'Installed';

  @override
  String get settingsVddNotInstalled => 'Not installed';

  @override
  String get settingsVddUnavailable => 'Not available';

  @override
  String get settingsVddBusy => 'Working…';

  @override
  String get voiceTooltip => 'Voice call';

  @override
  String get voiceTooltipHint =>
      'Talk with the other side through your microphone. Separate from Remote audio.';

  @override
  String get voiceStart => 'Start a voice call';

  @override
  String voiceCalling(String name) {
    return 'Calling $name…';
  }

  @override
  String get voiceCallingHint => 'Waiting for them to answer. You can keep working meanwhile.';

  @override
  String get voiceConnecting => 'Connecting the call…';

  @override
  String get voiceInCall => 'In a call';

  @override
  String voiceInCallWith(String name) {
    return 'In a call with $name';
  }

  @override
  String voiceBadge(String time) {
    return 'In call $time';
  }

  @override
  String get voiceBadgeSeparator => ', ';

  @override
  String get voiceBadgeYouMuted => 'you are muted';

  @override
  String get voiceBadgePeerMuted => 'other side muted';

  @override
  String get voiceBadgeTip => 'A voice call is on. Remote audio is a separate switch.';

  @override
  String get voiceYouMuted => 'Your microphone is muted. The other side cannot hear you.';

  @override
  String get voicePeerMuted => 'The other side has muted their microphone.';

  @override
  String get voiceNoteYouMuted => 'You are muted';

  @override
  String get voiceNotePeerMuted => 'The other side is muted';

  @override
  String get voiceMute => 'Mute microphone';

  @override
  String get voiceUnmute => 'Unmute microphone';

  @override
  String get voiceHangUp => 'Hang up';

  @override
  String get voiceCancelCall => 'Cancel call';

  @override
  String get voiceAnswer => 'Answer';

  @override
  String get voiceDecline => 'Decline';

  @override
  String voiceIncoming(String name) {
    return '$name is calling you';
  }

  @override
  String get voiceIncomingWindowTitle => 'Incoming voice call';

  @override
  String get voiceIncomingHint =>
      'If you answer, your microphone is on for the call. It stays separate from Remote audio.';

  @override
  String voiceIncomingCountdown(int seconds) {
    return 'Stops ringing in $seconds s';
  }

  @override
  String get voiceEndPeerRejected => 'The other side declined the call.';

  @override
  String get voiceEndNoAnswer => 'The other side did not answer.';

  @override
  String get voiceEndMissed => 'Missed call.';

  @override
  String get voiceEndPeerHungUp => 'The other side hung up.';

  @override
  String get voiceEndBusy => 'The other side is busy with another call. Try again later.';

  @override
  String get voiceEndPeerMic =>
      'The other side has not allowed KubeDesk to use the microphone, so the call could not connect. Ask them to allow it in the system settings.';

  @override
  String get voiceEndRevoked => 'Voice calls were turned off, so the call ended.';

  @override
  String get voiceEndUnavailable => 'The other computer cannot take calls right now.';

  @override
  String get voiceEndMedia =>
      'The audio device failed and the call ended. Check the microphone and speakers, then try again.';

  @override
  String get voiceEndMicDenied =>
      'KubeDesk is not allowed to use the microphone, so the call could not start.';

  @override
  String get voiceErrPermission => 'Voice calls are not allowed in this session.';

  @override
  String get voiceErrBusy => 'A call is already in progress.';

  @override
  String get voiceErrUnavailable => 'The other computer cannot take calls right now.';

  @override
  String get voiceErrGeneric => 'The call did not work. Try again.';

  @override
  String get voiceMicExplainTitle => 'Use your microphone for calls?';

  @override
  String get voiceMicExplainBody =>
      'A call lets the other side hear you, so KubeDesk needs your microphone while the call is on. Next, the system asks you to confirm.';

  @override
  String get voiceMicContinue => 'Continue';

  @override
  String get voiceMicNotNow => 'Not now';

  @override
  String get voiceMicDeniedTitle => 'Microphone access is off';

  @override
  String get voiceMicDeniedBodyMac =>
      'KubeDesk is not allowed to use the microphone. Open System Settings > Privacy & Security > Microphone, turn KubeDesk on, then try again.';

  @override
  String get voiceMicDeniedBodyWindows =>
      'KubeDesk is not allowed to use the microphone. Open Settings > Privacy & security > Microphone, allow apps to use it, then try again.';

  @override
  String get voiceMicDeniedBodyOther =>
      'KubeDesk is not allowed to use the microphone. Allow it in the system settings, then try again.';

  @override
  String get voiceMicOpenSettings => 'Open settings';

  @override
  String get voiceMicSettingsFailed =>
      'Could not open the system settings. Open them yourself and allow the microphone for KubeDesk.';

  @override
  String get voiceGroupInProgress => 'Voice in progress';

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
  String voiceGroupJoinTip(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people are',
      one: '1 person is',
    );
    return '$_temp0 in the voice call. Click to join';
  }

  @override
  String get voiceGroupLeave => 'Leave voice';

  @override
  String get voiceGroupJoin => 'Join voice';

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
  String voiceGroupPanelJoined(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people',
      one: '1 person',
    );
    return 'You are in the voice call, $_temp0';
  }

  @override
  String get voiceGroupTalking => 'Talking';

  @override
  String get voiceGroupInCall => 'In the call';

  @override
  String get voiceGroupMuted => 'Muted';

  @override
  String voiceGroupRowLabel(String label, String state) {
    return '$label, $state';
  }

  @override
  String get voiceGroupMutedByLocal => 'This computer muted your microphone';

  @override
  String get voiceGroupUnmute => 'Unmute';

  @override
  String get voiceGroupLocalOut => 'This computer has not joined the voice call';

  @override
  String get tabHome => 'Home';

  @override
  String get tabCloseOthers => 'Close other tabs';

  @override
  String get tabMoveToNewWindow => 'Move to new window';

  @override
  String get tabCloseRight => 'Close tabs to the right';

  @override
  String get tabOpenAnother => 'Open another connection';

  @override
  String get tabOpenAllDisplays => 'Open all displays';

  @override
  String get tabCopyDeviceId => 'Copy device ID';

  @override
  String get tabPin => 'Pin tab';

  @override
  String get tabUnpin => 'Unpin tab';

  @override
  String get tabPinned => 'Pinned';

  @override
  String get tabWhyConnecting => 'Available once the connection is made.';

  @override
  String get tabWhyBusy => 'Another connection is being made. Try again when it is done.';

  @override
  String get tabWhyEnded => 'The connection has ended.';

  @override
  String get tabShowToolbar => 'Show toolbar';

  @override
  String get tabRenameHint => 'Tab name';

  @override
  String get tabStateConnecting => 'Connecting';

  @override
  String get tabStateConnected => 'Connected';

  @override
  String get tabStateClosed => 'Ended';

  @override
  String get dropMoveHere => 'Move to this window';

  @override
  String get dropNewWindow => 'Release to open in a new window';

  @override
  String get windowCloseTitle => 'Close this window?';

  @override
  String windowCloseBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sessions are still open in this window. Closing it ends them.',
      one: '1 session is still open in this window. Closing it ends that session.',
    );
    return '$_temp0';
  }

  @override
  String get windowCloseConfirm => 'End sessions and close';

  @override
  String quitTitle(String product) {
    return 'Quit $product?';
  }

  @override
  String quitBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sessions are still open. Quitting ends them.',
      one: '1 session is still open. Quitting ends it.',
    );
    return '$_temp0';
  }

  @override
  String get quitConfirm => 'End sessions and quit';

  @override
  String quitHostedBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count people are controlling this computer. Quitting disconnects them.',
      one: 'Someone is controlling this computer. Quitting disconnects them.',
    );
    return '$_temp0';
  }

  @override
  String get newWindowUnsupported => 'This system cannot open additional windows.';

  @override
  String get windowFullscreenHint => 'Press Esc twice to exit full screen';

  @override
  String get windowFullscreenHintToolbar =>
      'Press Esc twice, or use the toolbar button, to exit full screen';
}
