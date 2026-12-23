import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'gen/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale) : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en'), Locale('zh')];

  /// No description provided for @signInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signInTitle;

  /// No description provided for @signInAction.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signInAction;

  /// No description provided for @signInBusy.
  ///
  /// In en, this message translates to:
  /// **'Signing in…'**
  String get signInBusy;

  /// No description provided for @signInServerLabel.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get signInServerLabel;

  /// No description provided for @signInNoServerTitle.
  ///
  /// In en, this message translates to:
  /// **'No server set'**
  String get signInNoServerTitle;

  /// No description provided for @signInNoServerBody.
  ///
  /// In en, this message translates to:
  /// **'Set a server in Settings before you sign in.'**
  String get signInNoServerBody;

  /// No description provided for @signInHttpNotice.
  ///
  /// In en, this message translates to:
  /// **'This connection does not use https. Use it only on a local or private network.'**
  String get signInHttpNotice;

  /// No description provided for @signInUsername.
  ///
  /// In en, this message translates to:
  /// **'User name'**
  String get signInUsername;

  /// No description provided for @signInPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get signInPassword;

  /// No description provided for @signInCodeTitle.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get signInCodeTitle;

  /// No description provided for @signInCodeBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the 6-digit code from your authenticator app to finish signing in as {username}.'**
  String signInCodeBody(String username);

  /// No description provided for @signInCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Verification code'**
  String get signInCodeLabel;

  /// No description provided for @signInVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify'**
  String get signInVerify;

  /// No description provided for @signInVerifying.
  ///
  /// In en, this message translates to:
  /// **'Verifying…'**
  String get signInVerifying;

  /// No description provided for @signInErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign in'**
  String get signInErrorTitle;

  /// No description provided for @signInErrorCredentials.
  ///
  /// In en, this message translates to:
  /// **'The user name or password is wrong. Check them and try again.'**
  String get signInErrorCredentials;

  /// No description provided for @signInErrorCode.
  ///
  /// In en, this message translates to:
  /// **'That code is wrong or has expired. Enter the current code.'**
  String get signInErrorCode;

  /// No description provided for @signInErrorNetwork.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server. Check your network and try again.'**
  String get signInErrorNetwork;

  /// No description provided for @signInErrorInsecure.
  ///
  /// In en, this message translates to:
  /// **'This server uses http outside a local or private network, so signing in was refused. Use an https address in Settings.'**
  String get signInErrorInsecure;

  /// No description provided for @signInErrorForbidden.
  ///
  /// In en, this message translates to:
  /// **'This account isn\'t allowed to sign in on this server.'**
  String get signInErrorForbidden;

  /// No description provided for @signInErrorOther.
  ///
  /// In en, this message translates to:
  /// **'Sign-in failed ({code}). Try again.'**
  String signInErrorOther(String code);

  /// No description provided for @signInDone.
  ///
  /// In en, this message translates to:
  /// **'Signed in as {name}'**
  String signInDone(String name);

  /// No description provided for @accountSection.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get accountSection;

  /// No description provided for @accountRestoring.
  ///
  /// In en, this message translates to:
  /// **'Restoring your account…'**
  String get accountRestoring;

  /// No description provided for @accountNotSignedIn.
  ///
  /// In en, this message translates to:
  /// **'Not signed in'**
  String get accountNotSignedIn;

  /// No description provided for @accountNotSignedInHint.
  ///
  /// In en, this message translates to:
  /// **'Accounts are created by the server administrator. Sign in to see your devices and create guest links.'**
  String get accountNotSignedInHint;

  /// Note under the sign-in form: signing in is optional and there is no self-service sign-up.
  ///
  /// In en, this message translates to:
  /// **'Don\'t have an account? KubeDesk servers don\'t offer self-service sign-up. Accounts are created by the server administrator. You can still connect with an ID and password without signing in.'**
  String get signInNoAccountNote;

  /// No description provided for @accountUsername.
  ///
  /// In en, this message translates to:
  /// **'@{username}'**
  String accountUsername(String username);

  /// No description provided for @accountAdmin.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get accountAdmin;

  /// No description provided for @accountTwoStep.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get accountTwoStep;

  /// No description provided for @accountSignOut.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get accountSignOut;

  /// No description provided for @accountSignedOut.
  ///
  /// In en, this message translates to:
  /// **'Signed out'**
  String get accountSignedOut;

  /// No description provided for @accountSignOutFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign out. Check your network and try again.'**
  String get accountSignOutFailed;

  /// No description provided for @accountMenuSettings.
  ///
  /// In en, this message translates to:
  /// **'Account settings'**
  String get accountMenuSettings;

  /// No description provided for @accountHeaderTooltip.
  ///
  /// In en, this message translates to:
  /// **'Account: {name}'**
  String accountHeaderTooltip(String name);

  /// No description provided for @myDevicesTitle.
  ///
  /// In en, this message translates to:
  /// **'My devices'**
  String get myDevicesTitle;

  /// First line of the quiet note on the home page while signed out: signing in is optional.
  ///
  /// In en, this message translates to:
  /// **'You can connect by ID without signing in.'**
  String get myDevicesSignedOutLead;

  /// Second line of the quiet note on the home page while signed out, next to the Sign in text button.
  ///
  /// In en, this message translates to:
  /// **'Accounts are created by the server administrator. Sign in to sync your device list.'**
  String get myDevicesSignedOutNote;

  /// No description provided for @myDevicesLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading your devices…'**
  String get myDevicesLoading;

  /// No description provided for @myDevicesEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No devices yet'**
  String get myDevicesEmptyTitle;

  /// No description provided for @myDevicesEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Devices that use this account show up here.'**
  String get myDevicesEmptyBody;

  /// No description provided for @myDevicesErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your devices'**
  String get myDevicesErrorTitle;

  /// No description provided for @myDevicesErrorNetwork.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server.'**
  String get myDevicesErrorNetwork;

  /// No description provided for @myDevicesErrorExpired.
  ///
  /// In en, this message translates to:
  /// **'Your sign-in has expired. Sign in again.'**
  String get myDevicesErrorExpired;

  /// No description provided for @myDevicesErrorOther.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get myDevicesErrorOther;

  /// No description provided for @myDevicesOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get myDevicesOnline;

  /// No description provided for @myDevicesOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get myDevicesOffline;

  /// No description provided for @myDevicesLastSeen.
  ///
  /// In en, this message translates to:
  /// **'Last seen {time}'**
  String myDevicesLastSeen(String time);

  /// No description provided for @myDevicesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'{id} · {status}'**
  String myDevicesSubtitle(String id, String status);

  /// No description provided for @myDevicesThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get myDevicesThisDevice;

  /// No description provided for @myDevicesShowAll.
  ///
  /// In en, this message translates to:
  /// **'Show all {count} devices'**
  String myDevicesShowAll(int count);

  /// No description provided for @myDevicesShowFewer.
  ///
  /// In en, this message translates to:
  /// **'Show fewer'**
  String get myDevicesShowFewer;

  /// No description provided for @signInCaptchaLabel.
  ///
  /// In en, this message translates to:
  /// **'Verification image'**
  String get signInCaptchaLabel;

  /// No description provided for @signInCaptchaHint.
  ///
  /// In en, this message translates to:
  /// **'Not case sensitive.'**
  String get signInCaptchaHint;

  /// No description provided for @signInCaptchaRefresh.
  ///
  /// In en, this message translates to:
  /// **'Try another'**
  String get signInCaptchaRefresh;

  /// No description provided for @signInCaptchaImageLabel.
  ///
  /// In en, this message translates to:
  /// **'Verification image. Tap for a new one.'**
  String get signInCaptchaImageLabel;

  /// No description provided for @signInCaptchaLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the image'**
  String get signInCaptchaLoadFailed;

  /// No description provided for @signInCaptchaNeededTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the verification image'**
  String get signInCaptchaNeededTitle;

  /// No description provided for @signInCaptchaNeededBody.
  ///
  /// In en, this message translates to:
  /// **'Several attempts failed. Enter the characters in the image to continue.'**
  String get signInCaptchaNeededBody;

  /// No description provided for @signInCaptchaWrongTitle.
  ///
  /// In en, this message translates to:
  /// **'That wasn\'t right'**
  String get signInCaptchaWrongTitle;

  /// No description provided for @signInCaptchaWrongBody.
  ///
  /// In en, this message translates to:
  /// **'A new image is ready. Try again.'**
  String get signInCaptchaWrongBody;

  /// No description provided for @signInLockedTitle.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts'**
  String get signInLockedTitle;

  /// No description provided for @signInLockedBody.
  ///
  /// In en, this message translates to:
  /// **'Try again in {wait}.'**
  String signInLockedBody(String wait);

  /// No description provided for @signInLockedStatus.
  ///
  /// In en, this message translates to:
  /// **'Signing in is paused for a while because of too many attempts.'**
  String get signInLockedStatus;

  /// No description provided for @signInLockEnded.
  ///
  /// In en, this message translates to:
  /// **'The wait is over. You can try again.'**
  String get signInLockEnded;

  /// No description provided for @signInWaitSeconds.
  ///
  /// In en, this message translates to:
  /// **'{n, plural, =1{1 second} other{{n} seconds}}'**
  String signInWaitSeconds(int n);

  /// No description provided for @signInWaitMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min {seconds} s'**
  String signInWaitMinutes(int minutes, String seconds);

  /// No description provided for @recentLoginsTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent sign-ins'**
  String get recentLoginsTitle;

  /// No description provided for @recentLoginsHint.
  ///
  /// In en, this message translates to:
  /// **'The latest sign-ins to this account, newest first.'**
  String get recentLoginsHint;

  /// No description provided for @recentLoginsOpen.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get recentLoginsOpen;

  /// No description provided for @recentLoginsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No sign-ins recorded yet'**
  String get recentLoginsEmpty;

  /// No description provided for @recentLoginsFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the sign-in history'**
  String get recentLoginsFailed;

  /// No description provided for @recentLoginsUnknownDevice.
  ///
  /// In en, this message translates to:
  /// **'Unknown device'**
  String get recentLoginsUnknownDevice;

  /// No description provided for @recentLoginsIpUnknown.
  ///
  /// In en, this message translates to:
  /// **'IP unknown'**
  String get recentLoginsIpUnknown;

  /// No description provided for @loginResultSuccess.
  ///
  /// In en, this message translates to:
  /// **'Success'**
  String get loginResultSuccess;

  /// No description provided for @loginResultFailure.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get loginResultFailure;

  /// No description provided for @loginResultCaptchaRequired.
  ///
  /// In en, this message translates to:
  /// **'Image required'**
  String get loginResultCaptchaRequired;

  /// No description provided for @loginResultLocked.
  ///
  /// In en, this message translates to:
  /// **'Cooldown'**
  String get loginResultLocked;

  /// No description provided for @loginResultQrApproved.
  ///
  /// In en, this message translates to:
  /// **'Scan approved'**
  String get loginResultQrApproved;

  /// No description provided for @loginResultQrDenied.
  ///
  /// In en, this message translates to:
  /// **'Scan declined'**
  String get loginResultQrDenied;

  /// No description provided for @loginResultTotpFailed.
  ///
  /// In en, this message translates to:
  /// **'Two-step failed'**
  String get loginResultTotpFailed;

  /// No description provided for @loginMethodPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get loginMethodPassword;

  /// No description provided for @loginMethodTotp.
  ///
  /// In en, this message translates to:
  /// **'Two-step code'**
  String get loginMethodTotp;

  /// No description provided for @loginMethodQr.
  ///
  /// In en, this message translates to:
  /// **'Scan'**
  String get loginMethodQr;

  /// No description provided for @loginMethodRefresh.
  ///
  /// In en, this message translates to:
  /// **'Renewal'**
  String get loginMethodRefresh;

  /// No description provided for @loginMethodExternal.
  ///
  /// In en, this message translates to:
  /// **'Identity provider'**
  String get loginMethodExternal;

  /// No description provided for @twoStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get twoStepTitle;

  /// No description provided for @twoStepRowOff.
  ///
  /// In en, this message translates to:
  /// **'Add a code from an authenticator app to your password when you sign in.'**
  String get twoStepRowOff;

  /// No description provided for @twoStepRowOn.
  ///
  /// In en, this message translates to:
  /// **'On. Signing in needs your password and a code from your authenticator app.'**
  String get twoStepRowOn;

  /// No description provided for @twoStepEnableAction.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get twoStepEnableAction;

  /// No description provided for @twoStepDisableAction.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get twoStepDisableAction;

  /// No description provided for @twoStepOffTitle.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is off'**
  String get twoStepOffTitle;

  /// No description provided for @twoStepOffBody.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification must be on before your phone can approve admin sign-ins from outside your network.'**
  String get twoStepOffBody;

  /// No description provided for @twoStepOffAction.
  ///
  /// In en, this message translates to:
  /// **'Turn on now'**
  String get twoStepOffAction;

  /// No description provided for @twoStepAgainTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in again to finish'**
  String get twoStepAgainTitle;

  /// No description provided for @twoStepAgainBody.
  ///
  /// In en, this message translates to:
  /// **'Sign out, then sign in with your password and a verification code. After that your phone can approve admin sign-ins from outside your network.'**
  String get twoStepAgainBody;

  /// No description provided for @twoStepAgainAction.
  ///
  /// In en, this message translates to:
  /// **'Sign in again now'**
  String get twoStepAgainAction;

  /// No description provided for @twoStepSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'Turn on two-step verification'**
  String get twoStepSetupTitle;

  /// No description provided for @twoStepSetupPreparing.
  ///
  /// In en, this message translates to:
  /// **'Getting a key from the server…'**
  String get twoStepSetupPreparing;

  /// No description provided for @twoStepSetupFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t start setup'**
  String get twoStepSetupFailedTitle;

  /// No description provided for @twoStepStepAdd.
  ///
  /// In en, this message translates to:
  /// **'Add it to your authenticator app'**
  String get twoStepStepAdd;

  /// No description provided for @twoStepStepConfirm.
  ///
  /// In en, this message translates to:
  /// **'Enter the code to confirm'**
  String get twoStepStepConfirm;

  /// No description provided for @twoStepKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Setup key'**
  String get twoStepKeyLabel;

  /// No description provided for @twoStepKeyCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy key'**
  String get twoStepKeyCopy;

  /// No description provided for @twoStepKeyCopied.
  ///
  /// In en, this message translates to:
  /// **'Key copied'**
  String get twoStepKeyCopied;

  /// No description provided for @twoStepQrLabel.
  ///
  /// In en, this message translates to:
  /// **'QR code for your authenticator app'**
  String get twoStepQrLabel;

  /// No description provided for @twoStepCodeHint.
  ///
  /// In en, this message translates to:
  /// **'The 6-digit code your authenticator app shows right now.'**
  String get twoStepCodeHint;

  /// No description provided for @twoStepConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Confirm and turn on'**
  String get twoStepConfirmAction;

  /// No description provided for @twoStepConfirmBusy.
  ///
  /// In en, this message translates to:
  /// **'Turning on…'**
  String get twoStepConfirmBusy;

  /// No description provided for @twoStepNewKey.
  ///
  /// In en, this message translates to:
  /// **'Get a new key'**
  String get twoStepNewKey;

  /// No description provided for @twoStepDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Turned on'**
  String get twoStepDoneTitle;

  /// No description provided for @twoStepDoneAgainBody.
  ///
  /// In en, this message translates to:
  /// **'Sign out and sign in again with “password + verification code”. Only then can your phone approve admin sign-ins from outside your network.'**
  String get twoStepDoneAgainBody;

  /// No description provided for @twoStepDonePlainBody.
  ///
  /// In en, this message translates to:
  /// **'From now on, signing in needs your password and the 6-digit code from your authenticator app.'**
  String get twoStepDonePlainBody;

  /// No description provided for @twoStepDoneLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get twoStepDoneLater;

  /// No description provided for @twoStepDisableTitle.
  ///
  /// In en, this message translates to:
  /// **'Turn off two-step verification'**
  String get twoStepDisableTitle;

  /// No description provided for @twoStepDisableBody.
  ///
  /// In en, this message translates to:
  /// **'After this, signing in needs only your password, and your account is easier to break into.'**
  String get twoStepDisableBody;

  /// No description provided for @twoStepDisableAdminTitle.
  ///
  /// In en, this message translates to:
  /// **'Phone approval will stop'**
  String get twoStepDisableAdminTitle;

  /// No description provided for @twoStepDisableAdminBody.
  ///
  /// In en, this message translates to:
  /// **'As an administrator you will also no longer be able to approve admin sign-ins from outside your network with your phone.'**
  String get twoStepDisableAdminBody;

  /// No description provided for @twoStepDisableCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Enter the current code from your authenticator app to confirm.'**
  String get twoStepDisableCodeHint;

  /// No description provided for @twoStepDisableConfirm.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get twoStepDisableConfirm;

  /// No description provided for @twoStepDisableBusy.
  ///
  /// In en, this message translates to:
  /// **'Turning off…'**
  String get twoStepDisableBusy;

  /// No description provided for @twoStepDisabledToast.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is off'**
  String get twoStepDisabledToast;

  /// No description provided for @twoStepErrorCodeTitle.
  ///
  /// In en, this message translates to:
  /// **'That code didn\'t work'**
  String get twoStepErrorCodeTitle;

  /// No description provided for @twoStepErrorCodeBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the current 6-digit code from your authenticator app. If it was just used to sign in or to turn this on, wait for the next one.'**
  String get twoStepErrorCodeBody;

  /// No description provided for @twoStepErrorExpiredTitle.
  ///
  /// In en, this message translates to:
  /// **'The key has expired'**
  String get twoStepErrorExpiredTitle;

  /// No description provided for @twoStepErrorExpiredBody.
  ///
  /// In en, this message translates to:
  /// **'A key works for 10 minutes. Get a new one and add it to your authenticator app again.'**
  String get twoStepErrorExpiredBody;

  /// No description provided for @twoStepErrorRateTitle.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts'**
  String get twoStepErrorRateTitle;

  /// No description provided for @twoStepErrorRateBody.
  ///
  /// In en, this message translates to:
  /// **'Wait a few minutes, then try again.'**
  String get twoStepErrorRateBody;

  /// No description provided for @twoStepErrorAlreadyOnTitle.
  ///
  /// In en, this message translates to:
  /// **'Already turned on'**
  String get twoStepErrorAlreadyOnTitle;

  /// No description provided for @twoStepErrorAlreadyOnBody.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is already on for this account.'**
  String get twoStepErrorAlreadyOnBody;

  /// No description provided for @twoStepErrorNotOnTitle.
  ///
  /// In en, this message translates to:
  /// **'It isn\'t turned on'**
  String get twoStepErrorNotOnTitle;

  /// No description provided for @twoStepErrorNotOnBody.
  ///
  /// In en, this message translates to:
  /// **'There is nothing to turn off.'**
  String get twoStepErrorNotOnBody;

  /// No description provided for @twoStepErrorSignedOutTitle.
  ///
  /// In en, this message translates to:
  /// **'You\'ve been signed out'**
  String get twoStepErrorSignedOutTitle;

  /// No description provided for @twoStepErrorSignedOutBody.
  ///
  /// In en, this message translates to:
  /// **'Sign in again, then try once more.'**
  String get twoStepErrorSignedOutBody;

  /// No description provided for @twoStepErrorNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server'**
  String get twoStepErrorNetworkTitle;

  /// No description provided for @twoStepErrorNetworkBody.
  ///
  /// In en, this message translates to:
  /// **'Check your network connection and try again.'**
  String get twoStepErrorNetworkBody;

  /// No description provided for @twoStepErrorUntrustedTitle.
  ///
  /// In en, this message translates to:
  /// **'Not available from this network'**
  String get twoStepErrorUntrustedTitle;

  /// No description provided for @twoStepErrorUntrustedBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator account has to turn on two-step verification from your home or office network, or ask your server administrator to allow it once.'**
  String get twoStepErrorUntrustedBody;

  /// No description provided for @twoStepErrorOtherTitle.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong'**
  String get twoStepErrorOtherTitle;

  /// No description provided for @twoStepErrorOtherBody.
  ///
  /// In en, this message translates to:
  /// **'Try again. ({code})'**
  String twoStepErrorOtherBody(String code);

  /// No description provided for @twoStepPhoneHint.
  ///
  /// In en, this message translates to:
  /// **'Is your authenticator app on this phone? Copy the key, open the app, choose “Enter a setup key” and paste it.'**
  String get twoStepPhoneHint;

  /// No description provided for @twoStepScanOther.
  ///
  /// In en, this message translates to:
  /// **'Or scan this code from another device'**
  String get twoStepScanOther;

  /// No description provided for @addressBookTitle.
  ///
  /// In en, this message translates to:
  /// **'Address books'**
  String get addressBookTitle;

  /// Subtitle of the home page row that opens the address books, when signed in
  ///
  /// In en, this message translates to:
  /// **'Devices you saved to your account'**
  String get addressBookLinkHint;

  /// Same, when signed out
  ///
  /// In en, this message translates to:
  /// **'Sign in to use them'**
  String get addressBookLinkSignedOut;

  /// No description provided for @addressBookSignedOutTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to open your address books'**
  String get addressBookSignedOutTitle;

  /// No description provided for @addressBookSignedOutBody.
  ///
  /// In en, this message translates to:
  /// **'Address books keep your devices under your account, so they are there on every phone and computer you sign in on.'**
  String get addressBookSignedOutBody;

  /// No description provided for @addressBookLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading your address books…'**
  String get addressBookLoading;

  /// No description provided for @addressBookLoadErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the address books'**
  String get addressBookLoadErrorTitle;

  /// No description provided for @addressBookNoBooksTitle.
  ///
  /// In en, this message translates to:
  /// **'No address books yet'**
  String get addressBookNoBooksTitle;

  /// No description provided for @addressBookNoBooksBody.
  ///
  /// In en, this message translates to:
  /// **'Make one to keep your devices together.'**
  String get addressBookNoBooksBody;

  /// No description provided for @addressBookCreate.
  ///
  /// In en, this message translates to:
  /// **'New address book'**
  String get addressBookCreate;

  /// No description provided for @addressBookCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get addressBookCreateAction;

  /// No description provided for @addressBookSwitchTitle.
  ///
  /// In en, this message translates to:
  /// **'Address books'**
  String get addressBookSwitchTitle;

  /// No description provided for @addressBookSwitchTip.
  ///
  /// In en, this message translates to:
  /// **'Choose address book'**
  String get addressBookSwitchTip;

  /// No description provided for @addressBookCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No devices} =1{1 device} other{{count} devices}}'**
  String addressBookCount(int count);

  /// No description provided for @addressBookDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete this address book'**
  String get addressBookDelete;

  /// No description provided for @addressBookDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete “{name}”?'**
  String addressBookDeleteTitle(String name);

  /// No description provided for @addressBookDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'The devices in it are taken out of the book. The devices themselves are not affected.'**
  String get addressBookDeleteBody;

  /// No description provided for @addressBookEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'This address book is empty'**
  String get addressBookEmptyTitle;

  /// No description provided for @addressBookEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Add devices you have connected to before.'**
  String get addressBookEmptyBody;

  /// No description provided for @addressBookAddRecent.
  ///
  /// In en, this message translates to:
  /// **'Add from recent connections'**
  String get addressBookAddRecent;

  /// No description provided for @addressBookAliasTitle.
  ///
  /// In en, this message translates to:
  /// **'Alias in “{book}”'**
  String addressBookAliasTitle(String book);

  /// No description provided for @addressBookAliasHelper.
  ///
  /// In en, this message translates to:
  /// **'The alias is saved in the address book, so it follows your account.'**
  String get addressBookAliasHelper;

  /// No description provided for @addressBookRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from address book'**
  String get addressBookRemove;

  /// No description provided for @addressBookRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove “{name}”?'**
  String addressBookRemoveTitle(String name);

  /// No description provided for @addressBookRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'Only this entry is removed. The device and your recent connections are not affected.'**
  String get addressBookRemoveBody;

  /// No description provided for @addressBookRemoved.
  ///
  /// In en, this message translates to:
  /// **'Removed from the address book'**
  String get addressBookRemoved;

  /// No description provided for @addressBookPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Add from recent connections'**
  String get addressBookPickerTitle;

  /// No description provided for @addressBookPickerSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adding to “{book}”'**
  String addressBookPickerSubtitle(String book);

  /// No description provided for @addressBookPickerNoRecent.
  ///
  /// In en, this message translates to:
  /// **'No recent connections yet. Connect to a device first, then add it here.'**
  String get addressBookPickerNoRecent;

  /// No description provided for @addressBookPickerAllIn.
  ///
  /// In en, this message translates to:
  /// **'Every recent device is already in this address book.'**
  String get addressBookPickerAllIn;

  /// No description provided for @addressBookPickerAlready.
  ///
  /// In en, this message translates to:
  /// **'Already added'**
  String get addressBookPickerAlready;

  /// No description provided for @addressBookPickerAdded.
  ///
  /// In en, this message translates to:
  /// **'Added'**
  String get addressBookPickerAdded;

  /// No description provided for @addressBookPickerFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add'**
  String get addressBookPickerFailed;

  /// No description provided for @addressBookPickerAdd.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Add} =1{Add 1 device} other{Add {count} devices}}'**
  String addressBookPickerAdd(int count);

  /// No description provided for @addressBookPickerPartial.
  ///
  /// In en, this message translates to:
  /// **'Added {added}, but {failed} could not be added. Try again?'**
  String addressBookPickerPartial(int added, int failed);

  /// No description provided for @addressBookDone.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Added 1 device} other{Added {count} devices}}'**
  String addressBookDone(int count);

  /// No description provided for @collabActionCancelRequest.
  ///
  /// In en, this message translates to:
  /// **'Cancel request'**
  String get collabActionCancelRequest;

  /// No description provided for @collabActionCancelRequestFor.
  ///
  /// In en, this message translates to:
  /// **'Cancel the request for control from {name}'**
  String collabActionCancelRequestFor(String name);

  /// Title of the chat sheet; name is the remote device name.
  ///
  /// In en, this message translates to:
  /// **'Chat · {name}'**
  String chatTitle(String name);

  /// No description provided for @chatEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No messages yet'**
  String get chatEmptyTitle;

  /// No description provided for @chatEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Messages sent here are only seen by the other side of this session.'**
  String get chatEmptyBody;

  /// No description provided for @chatComposerHint.
  ///
  /// In en, this message translates to:
  /// **'Write a message…'**
  String get chatComposerHint;

  /// No description provided for @chatSend.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get chatSend;

  /// No description provided for @chatToday.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get chatToday;

  /// No description provided for @chatYesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get chatYesterday;

  /// No description provided for @chatNewMessages.
  ///
  /// In en, this message translates to:
  /// **'New messages'**
  String get chatNewMessages;

  /// No description provided for @chatSendFailed.
  ///
  /// In en, this message translates to:
  /// **'The message was not sent. Try again.'**
  String get chatSendFailed;

  /// No description provided for @chatFromYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get chatFromYou;

  /// No description provided for @chatFromPeer.
  ///
  /// In en, this message translates to:
  /// **'{name} said'**
  String chatFromPeer(String name);

  /// No description provided for @chatCopyMessage.
  ///
  /// In en, this message translates to:
  /// **'Copy message'**
  String get chatCopyMessage;

  /// No description provided for @collabYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get collabYou;

  /// No description provided for @collabLocalName.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get collabLocalName;

  /// No description provided for @collabUnnamed.
  ///
  /// In en, this message translates to:
  /// **'Unnamed device'**
  String get collabUnnamed;

  /// No description provided for @collabPlatformCli.
  ///
  /// In en, this message translates to:
  /// **'Command line'**
  String get collabPlatformCli;

  /// No description provided for @collabAgentName.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get collabAgentName;

  /// No description provided for @collabStackLabel.
  ///
  /// In en, this message translates to:
  /// **'{count} people in this session. Show who is here.'**
  String collabStackLabel(int count);

  /// No description provided for @collabStackMore.
  ///
  /// In en, this message translates to:
  /// **'+{count}'**
  String collabStackMore(int count);

  /// No description provided for @collabTitle.
  ///
  /// In en, this message translates to:
  /// **'Collaboration · {count} people'**
  String collabTitle(int count);

  /// No description provided for @collabTitleName.
  ///
  /// In en, this message translates to:
  /// **'Collaboration'**
  String get collabTitleName;

  /// No description provided for @collabTitleCount.
  ///
  /// In en, this message translates to:
  /// **'{count} people'**
  String collabTitleCount(int count);

  /// No description provided for @collabListLabel.
  ///
  /// In en, this message translates to:
  /// **'People in this session'**
  String get collabListLabel;

  /// No description provided for @collabRoleOperating.
  ///
  /// In en, this message translates to:
  /// **'Operating'**
  String get collabRoleOperating;

  /// No description provided for @collabRoleLocked.
  ///
  /// In en, this message translates to:
  /// **'Control locked'**
  String get collabRoleLocked;

  /// No description provided for @collabRoleViewing.
  ///
  /// In en, this message translates to:
  /// **'Viewing'**
  String get collabRoleViewing;

  /// No description provided for @collabRoleLocal.
  ///
  /// In en, this message translates to:
  /// **'At the computer'**
  String get collabRoleLocal;

  /// No description provided for @collabRoleAgent.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get collabRoleAgent;

  /// No description provided for @collabRoleRequesting.
  ///
  /// In en, this message translates to:
  /// **'Asking for control'**
  String get collabRoleRequesting;

  /// No description provided for @collabRoleViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get collabRoleViewOnly;

  /// No description provided for @collabStatusOperating.
  ///
  /// In en, this message translates to:
  /// **'{name} is operating'**
  String collabStatusOperating(String name);

  /// No description provided for @collabStatusLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control'**
  String collabStatusLocked(String name);

  /// No description provided for @collabStatusLocal.
  ///
  /// In en, this message translates to:
  /// **'Someone at the computer is using it'**
  String get collabStatusLocal;

  /// No description provided for @collabStatusMine.
  ///
  /// In en, this message translates to:
  /// **'You are operating'**
  String get collabStatusMine;

  /// No description provided for @collabStatusMineLocked.
  ///
  /// In en, this message translates to:
  /// **'You hold control'**
  String get collabStatusMineLocked;

  /// No description provided for @collabActionRequest.
  ///
  /// In en, this message translates to:
  /// **'Request control'**
  String get collabActionRequest;

  /// No description provided for @collabActionTake.
  ///
  /// In en, this message translates to:
  /// **'Take control'**
  String get collabActionTake;

  /// No description provided for @collabActionWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to approve…'**
  String collabActionWaiting(String name);

  /// No description provided for @collabActionGiveBack.
  ///
  /// In en, this message translates to:
  /// **'Give back control'**
  String get collabActionGiveBack;

  /// No description provided for @collabActionLock.
  ///
  /// In en, this message translates to:
  /// **'Lock my control'**
  String get collabActionLock;

  /// No description provided for @collabActionUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock my control'**
  String get collabActionUnlock;

  /// No description provided for @collabActionAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get collabActionAllow;

  /// No description provided for @collabActionDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get collabActionDecline;

  /// No description provided for @collabActionAllowFor.
  ///
  /// In en, this message translates to:
  /// **'Allow {name} to take control'**
  String collabActionAllowFor(String name);

  /// No description provided for @collabActionDeclineFor.
  ///
  /// In en, this message translates to:
  /// **'Decline {name}\'s request'**
  String collabActionDeclineFor(String name);

  /// No description provided for @collabHintMine.
  ///
  /// In en, this message translates to:
  /// **'You are operating. Others can point, but cannot click until you hand over.'**
  String get collabHintMine;

  /// No description provided for @collabHintMineLocked.
  ///
  /// In en, this message translates to:
  /// **'Control is locked. Others have to ask you first.'**
  String get collabHintMineLocked;

  /// No description provided for @collabHintTakeOver.
  ///
  /// In en, this message translates to:
  /// **'Once they stop, tap the screen to take over.'**
  String get collabHintTakeOver;

  /// No description provided for @collabHintLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control. Ask to take it over.'**
  String collabHintLocked(String name);

  /// No description provided for @collabHintIdle.
  ///
  /// In en, this message translates to:
  /// **'Nobody is operating. Tap the screen to start.'**
  String get collabHintIdle;

  /// No description provided for @collabHintLocal.
  ///
  /// In en, this message translates to:
  /// **'Someone at the computer is using it. Your input resumes once they stop.'**
  String get collabHintLocal;

  /// No description provided for @collabHintViewOnly.
  ///
  /// In en, this message translates to:
  /// **'You can only view this computer.'**
  String get collabHintViewOnly;

  /// No description provided for @collabRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'{name} wants control'**
  String collabRequestTitle(String name);

  /// No description provided for @collabBlockedOperating.
  ///
  /// In en, this message translates to:
  /// **'{name} is operating · tap again once they stop'**
  String collabBlockedOperating(String name);

  /// No description provided for @collabBlockedLocal.
  ///
  /// In en, this message translates to:
  /// **'Someone at the computer is using it · input resumes when they stop'**
  String get collabBlockedLocal;

  /// No description provided for @collabBlockedLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control'**
  String collabBlockedLocked(String name);

  /// No description provided for @collabRejected.
  ///
  /// In en, this message translates to:
  /// **'{name} declined your request'**
  String collabRejected(String name);

  /// No description provided for @collabFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Please try again.'**
  String get collabFailed;

  /// No description provided for @collabJoinedOne.
  ///
  /// In en, this message translates to:
  /// **'{a} joined'**
  String collabJoinedOne(String a);

  /// No description provided for @collabJoinedTwo.
  ///
  /// In en, this message translates to:
  /// **'{a} and {b} joined'**
  String collabJoinedTwo(String a, String b);

  /// No description provided for @collabJoinedMany.
  ///
  /// In en, this message translates to:
  /// **'{count} people joined, including {a}'**
  String collabJoinedMany(String a, int count);

  /// No description provided for @collabLeftOne.
  ///
  /// In en, this message translates to:
  /// **'{a} left'**
  String collabLeftOne(String a);

  /// No description provided for @collabLeftTwo.
  ///
  /// In en, this message translates to:
  /// **'{a} and {b} left'**
  String collabLeftTwo(String a, String b);

  /// No description provided for @collabLeftMany.
  ///
  /// In en, this message translates to:
  /// **'{count} people left, including {a}'**
  String collabLeftMany(String a, int count);

  /// No description provided for @collabSharedMatchWindow.
  ///
  /// In en, this message translates to:
  /// **'{name} matched the picture to a window'**
  String collabSharedMatchWindow(String name);

  /// No description provided for @collabSharedVirtualDisplay.
  ///
  /// In en, this message translates to:
  /// **'{name} changed a virtual display'**
  String collabSharedVirtualDisplay(String name);

  /// No description provided for @collabSharedSwitchDirection.
  ///
  /// In en, this message translates to:
  /// **'{name} swapped the control direction'**
  String collabSharedSwitchDirection(String name);

  /// No description provided for @collabSharedLockScreen.
  ///
  /// In en, this message translates to:
  /// **'{name} locked the screen'**
  String collabSharedLockScreen(String name);

  /// No description provided for @collabSharedLogout.
  ///
  /// In en, this message translates to:
  /// **'{name} signed out of the computer'**
  String collabSharedLogout(String name);

  /// No description provided for @collabSharedRestart.
  ///
  /// In en, this message translates to:
  /// **'{name} restarted the computer'**
  String collabSharedRestart(String name);

  /// No description provided for @collabSharedOther.
  ///
  /// In en, this message translates to:
  /// **'{name} changed the computer'**
  String collabSharedOther(String name);

  /// No description provided for @collabElsewhere.
  ///
  /// In en, this message translates to:
  /// **'{name} is on {display}'**
  String collabElsewhere(String name, String display);

  /// No description provided for @collabDisplayNumber.
  ///
  /// In en, this message translates to:
  /// **'display {number}'**
  String collabDisplayNumber(int number);

  /// No description provided for @collabSharedRestricted.
  ///
  /// In en, this message translates to:
  /// **'While several people are connected, the person operating uses this.'**
  String get collabSharedRestricted;

  /// No description provided for @collabPowerOthers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{This will disconnect 1 other person.} other{This will disconnect {count} other people.}}'**
  String collabPowerOthers(int count);

  /// No description provided for @collabHostTitle.
  ///
  /// In en, this message translates to:
  /// **'People connected'**
  String get collabHostTitle;

  /// No description provided for @collabHostStatusIdle.
  ///
  /// In en, this message translates to:
  /// **'Nobody is operating'**
  String get collabHostStatusIdle;

  /// No description provided for @collabHostStatusLocalSelf.
  ///
  /// In en, this message translates to:
  /// **'You are operating'**
  String get collabHostStatusLocalSelf;

  /// No description provided for @collabHostTransfer.
  ///
  /// In en, this message translates to:
  /// **'Hand over'**
  String get collabHostTransfer;

  /// No description provided for @collabHostTransferFor.
  ///
  /// In en, this message translates to:
  /// **'Hand control over to {name}'**
  String collabHostTransferFor(String name);

  /// No description provided for @collabHostReclaim.
  ///
  /// In en, this message translates to:
  /// **'Take back'**
  String get collabHostReclaim;

  /// No description provided for @collabHostReclaimFor.
  ///
  /// In en, this message translates to:
  /// **'Take control back from {name}'**
  String collabHostReclaimFor(String name);

  /// No description provided for @collabHostUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get collabHostUnlock;

  /// No description provided for @collabHostUnlockFor.
  ///
  /// In en, this message translates to:
  /// **'Unlock {name}\'s control'**
  String collabHostUnlockFor(String name);

  /// No description provided for @collabHostNoInput.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get collabHostNoInput;

  /// Card shown right after connecting: another device already uses the computer. {what} lists collabUseApps and collabUseMatch
  ///
  /// In en, this message translates to:
  /// **'{name} is using: {what}'**
  String collabInUse(String name, String what);

  /// Same, when it is not known which of several devices it is
  ///
  /// In en, this message translates to:
  /// **'Someone else is using: {what}'**
  String collabInUseSomeone(String what);

  /// Part of collabInUse: the remote applications a device has open
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{remote app} other{remote apps}} {apps}'**
  String collabUseApps(int count, String apps);

  /// Part of collabInUse: the computer's screen follows the size of that device's window
  ///
  /// In en, this message translates to:
  /// **'window size matching'**
  String get collabUseMatch;

  /// Under a device in the list of people. {what} as in collabInUse
  ///
  /// In en, this message translates to:
  /// **'Using {what}'**
  String collabUsing(String what);

  /// No description provided for @collabInUseHint.
  ///
  /// In en, this message translates to:
  /// **'Taking over disconnects them and puts this computer’s windows and displays back.'**
  String get collabInUseHint;

  /// No description provided for @collabInUseNotAllowed.
  ///
  /// In en, this message translates to:
  /// **'To take over, connect with the fixed password, or sign in to the account that owns this computer.'**
  String get collabInUseNotAllowed;

  /// No description provided for @collabActionTakeOver.
  ///
  /// In en, this message translates to:
  /// **'Take over'**
  String get collabActionTakeOver;

  /// No description provided for @collabActionTakeOverFrom.
  ///
  /// In en, this message translates to:
  /// **'Take over from {name}'**
  String collabActionTakeOverFrom(String name);

  /// No description provided for @collabActionUseTogether.
  ///
  /// In en, this message translates to:
  /// **'Use together'**
  String get collabActionUseTogether;

  /// No description provided for @collabActionDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get collabActionDisconnect;

  /// No description provided for @collabActionDisconnectFor.
  ///
  /// In en, this message translates to:
  /// **'Disconnect {name}'**
  String collabActionDisconnectFor(String name);

  /// No description provided for @collabDisconnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Disconnect {name}?'**
  String collabDisconnectTitle(String name);

  /// No description provided for @collabTakeOverTitle.
  ///
  /// In en, this message translates to:
  /// **'Take over from {name}?'**
  String collabTakeOverTitle(String name);

  /// No description provided for @collabDisconnectBody.
  ///
  /// In en, this message translates to:
  /// **'They are disconnected right away and do not reconnect by themselves. If they use remote apps or window size matching, this computer’s windows and displays go back.'**
  String get collabDisconnectBody;

  /// No description provided for @sessionEndedByParticipant.
  ///
  /// In en, this message translates to:
  /// **'{name} is also controlling this computer and disconnected you.'**
  String sessionEndedByParticipant(String name);

  /// No description provided for @sessionEndedByParticipantHint.
  ///
  /// In en, this message translates to:
  /// **'You can connect again if you still need this computer.'**
  String get sessionEndedByParticipantHint;

  /// Notice at the host when one controller ended the session of another
  ///
  /// In en, this message translates to:
  /// **'{by} disconnected {name}.'**
  String hostEndByParticipant(String by, String name);

  /// Product name shown in window titles.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk'**
  String get appName;

  /// No description provided for @actionCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get actionCancel;

  /// No description provided for @actionOk.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get actionOk;

  /// No description provided for @actionClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get actionClose;

  /// No description provided for @actionSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get actionSave;

  /// No description provided for @actionRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get actionRetry;

  /// No description provided for @startupFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t start'**
  String get startupFailedTitle;

  /// No description provided for @startupFailedBody.
  ///
  /// In en, this message translates to:
  /// **'The app didn\'t finish starting. Try again; if it keeps failing, close and reopen the app.'**
  String get startupFailedBody;

  /// No description provided for @actionContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get actionContinue;

  /// No description provided for @actionBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get actionBack;

  /// No description provided for @actionDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get actionDelete;

  /// No description provided for @actionRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get actionRename;

  /// No description provided for @actionCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get actionCopy;

  /// No description provided for @actionCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get actionCopied;

  /// No description provided for @actionRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get actionRefresh;

  /// No description provided for @actionShow.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get actionShow;

  /// No description provided for @actionHide.
  ///
  /// In en, this message translates to:
  /// **'Hide'**
  String get actionHide;

  /// No description provided for @actionDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get actionDone;

  /// No description provided for @actionDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get actionDisconnect;

  /// No description provided for @platformWindows.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get platformWindows;

  /// No description provided for @platformMacos.
  ///
  /// In en, this message translates to:
  /// **'macOS'**
  String get platformMacos;

  /// No description provided for @platformLinux.
  ///
  /// In en, this message translates to:
  /// **'Linux'**
  String get platformLinux;

  /// No description provided for @platformAndroid.
  ///
  /// In en, this message translates to:
  /// **'Android'**
  String get platformAndroid;

  /// No description provided for @platformIos.
  ///
  /// In en, this message translates to:
  /// **'iOS'**
  String get platformIos;

  /// No description provided for @platformWeb.
  ///
  /// In en, this message translates to:
  /// **'Web'**
  String get platformWeb;

  /// No description provided for @platformUnknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown system'**
  String get platformUnknown;

  /// No description provided for @permissionView.
  ///
  /// In en, this message translates to:
  /// **'View screen'**
  String get permissionView;

  /// No description provided for @permissionInput.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse'**
  String get permissionInput;

  /// No description provided for @permissionClipboard.
  ///
  /// In en, this message translates to:
  /// **'Clipboard'**
  String get permissionClipboard;

  /// No description provided for @permissionFile.
  ///
  /// In en, this message translates to:
  /// **'File transfer'**
  String get permissionFile;

  /// No description provided for @permissionAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get permissionAudio;

  /// No description provided for @permissionVoice.
  ///
  /// In en, this message translates to:
  /// **'Voice calls'**
  String get permissionVoice;

  /// No description provided for @permissionCamera.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get permissionCamera;

  /// No description provided for @permissionTerminal.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get permissionTerminal;

  /// No description provided for @permissionTunnel.
  ///
  /// In en, this message translates to:
  /// **'Port forwarding'**
  String get permissionTunnel;

  /// No description provided for @permissionRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart device'**
  String get permissionRestart;

  /// No description provided for @permissionAgent.
  ///
  /// In en, this message translates to:
  /// **'Agent access'**
  String get permissionAgent;

  /// No description provided for @deviceUnnamed.
  ///
  /// In en, this message translates to:
  /// **'Unnamed device'**
  String get deviceUnnamed;

  /// No description provided for @deviceUnnamedPlatform.
  ///
  /// In en, this message translates to:
  /// **'{platform} device'**
  String deviceUnnamedPlatform(String platform);

  /// No description provided for @connectProgressTitle.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {id}'**
  String connectProgressTitle(String id);

  /// No description provided for @connectStageConnecting.
  ///
  /// In en, this message translates to:
  /// **'Contacting the server and the device…'**
  String get connectStageConnecting;

  /// No description provided for @connectStageAuthenticating.
  ///
  /// In en, this message translates to:
  /// **'Verifying identity…'**
  String get connectStageAuthenticating;

  /// No description provided for @connectStageWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the other side to accept…'**
  String get connectStageWaiting;

  /// No description provided for @connectStageWaitingHint.
  ///
  /// In en, this message translates to:
  /// **'Ask the person at that device to accept the connection.'**
  String get connectStageWaitingHint;

  /// No description provided for @connectOpenServerSettings.
  ///
  /// In en, this message translates to:
  /// **'Open server settings'**
  String get connectOpenServerSettings;

  /// No description provided for @connectOfflineTitle.
  ///
  /// In en, this message translates to:
  /// **'Device is offline'**
  String get connectOfflineTitle;

  /// No description provided for @connectOfflineBody.
  ///
  /// In en, this message translates to:
  /// **'{id} cannot be reached through the server right now.'**
  String connectOfflineBody(String id);

  /// No description provided for @connectOfflineHint.
  ///
  /// In en, this message translates to:
  /// **'Make sure it is powered on, awake and connected to the internet, then try again.'**
  String get connectOfflineHint;

  /// No description provided for @connectNotFoundTitle.
  ///
  /// In en, this message translates to:
  /// **'Device not found'**
  String get connectNotFoundTitle;

  /// No description provided for @connectNotFoundBody.
  ///
  /// In en, this message translates to:
  /// **'No device is registered with the ID {id}.'**
  String connectNotFoundBody(String id);

  /// No description provided for @connectNotFoundHint.
  ///
  /// In en, this message translates to:
  /// **'Check the ID for typos. IDs may contain letters, digits, hyphens and underscores.'**
  String get connectNotFoundHint;

  /// No description provided for @connectWrongPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Password required'**
  String get connectWrongPasswordTitle;

  /// No description provided for @connectWrongPasswordRetryTitle.
  ///
  /// In en, this message translates to:
  /// **'Wrong password'**
  String get connectWrongPasswordRetryTitle;

  /// No description provided for @connectWrongPasswordBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the password of {id} to continue.'**
  String connectWrongPasswordBody(String id);

  /// No description provided for @connectWrongPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Use its one-time password or its fixed password.'**
  String get connectWrongPasswordHint;

  /// No description provided for @connectPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get connectPasswordLabel;

  /// No description provided for @connectPasswordRejected.
  ///
  /// In en, this message translates to:
  /// **'That password was not accepted. Check it and try again.'**
  String get connectPasswordRejected;

  /// No description provided for @connectPasswordShow.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get connectPasswordShow;

  /// No description provided for @connectPasswordHide.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get connectPasswordHide;

  /// No description provided for @connectRejectedTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection declined'**
  String get connectRejectedTitle;

  /// No description provided for @connectRejectedBody.
  ///
  /// In en, this message translates to:
  /// **'The person using {id} declined the request.'**
  String connectRejectedBody(String id);

  /// No description provided for @connectRejectedHint.
  ///
  /// In en, this message translates to:
  /// **'Ask them to accept the request, then try again.'**
  String get connectRejectedHint;

  /// No description provided for @connectPendingApprovalTitle.
  ///
  /// In en, this message translates to:
  /// **'This device is not approved yet'**
  String get connectPendingApprovalTitle;

  /// No description provided for @connectPendingApprovalBody.
  ///
  /// In en, this message translates to:
  /// **'The server requires device approval, and this device cannot be connected to until it is approved.'**
  String get connectPendingApprovalBody;

  /// No description provided for @connectPendingApprovalHint.
  ///
  /// In en, this message translates to:
  /// **'Ask an administrator to approve it in the admin console, or switch device registration to open.'**
  String get connectPendingApprovalHint;

  /// No description provided for @connectTimeoutTitle.
  ///
  /// In en, this message translates to:
  /// **'No answer'**
  String get connectTimeoutTitle;

  /// No description provided for @connectTimeoutBody.
  ///
  /// In en, this message translates to:
  /// **'{id} did not respond in time.'**
  String connectTimeoutBody(String id);

  /// No description provided for @connectTimeoutHint.
  ///
  /// In en, this message translates to:
  /// **'Check that the device is awake and that someone is there to accept the connection, then retry.'**
  String get connectTimeoutHint;

  /// No description provided for @connectPeerKeyChangedTitle.
  ///
  /// In en, this message translates to:
  /// **'Device identity changed'**
  String get connectPeerKeyChangedTitle;

  /// No description provided for @connectPeerKeyChangedBody.
  ///
  /// In en, this message translates to:
  /// **'The security key of {id} is different from the one you connected to before. The device may have been reinstalled, or someone may be pretending to be it.'**
  String connectPeerKeyChangedBody(String id);

  /// No description provided for @connectPeerKeyChangedHint.
  ///
  /// In en, this message translates to:
  /// **'Verify the new identity with the device owner through another channel, such as a phone call, before you connect.'**
  String get connectPeerKeyChangedHint;

  /// No description provided for @connectPeerKeyChangedConfirm.
  ///
  /// In en, this message translates to:
  /// **'I verified the new identity through a trusted channel'**
  String get connectPeerKeyChangedConfirm;

  /// No description provided for @connectPeerKeyChangedAnyway.
  ///
  /// In en, this message translates to:
  /// **'Connect anyway'**
  String get connectPeerKeyChangedAnyway;

  /// No description provided for @connectServerKeyTitle.
  ///
  /// In en, this message translates to:
  /// **'Server identity does not match'**
  String get connectServerKeyTitle;

  /// No description provided for @connectServerKeyBody.
  ///
  /// In en, this message translates to:
  /// **'The server presented a key that differs from the one you trusted. Continuing could expose your connection to an impostor.'**
  String get connectServerKeyBody;

  /// No description provided for @connectServerKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Do not continue. Check the server address in the settings and ask your administrator whether the key was changed.'**
  String get connectServerKeyHint;

  /// No description provided for @connectRateLimitedTitle.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts'**
  String get connectRateLimitedTitle;

  /// No description provided for @connectRateLimitedBody.
  ///
  /// In en, this message translates to:
  /// **'The server is limiting connection attempts to {id}.'**
  String connectRateLimitedBody(String id);

  /// No description provided for @connectRateLimitedHint.
  ///
  /// In en, this message translates to:
  /// **'Please wait a while before trying again. If this keeps happening, contact the server administrator.'**
  String get connectRateLimitedHint;

  /// No description provided for @connectBlockedTitle.
  ///
  /// In en, this message translates to:
  /// **'Disabled by the server'**
  String get connectBlockedTitle;

  /// No description provided for @connectBlockedBody.
  ///
  /// In en, this message translates to:
  /// **'This device, its network or the other device ({id}) has been disabled by the server, so the connection can\'t be made.'**
  String connectBlockedBody(String id);

  /// No description provided for @connectBlockedHint.
  ///
  /// In en, this message translates to:
  /// **'If you have questions, contact the server administrator.'**
  String get connectBlockedHint;

  /// No description provided for @connectNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Network problem'**
  String get connectNetworkTitle;

  /// No description provided for @connectNetworkBody.
  ///
  /// In en, this message translates to:
  /// **'The connection to the server or to {id} was interrupted.'**
  String connectNetworkBody(String id);

  /// No description provided for @connectNetworkHint.
  ///
  /// In en, this message translates to:
  /// **'Check your internet connection and the server address, then retry.'**
  String get connectNetworkHint;

  /// No description provided for @connectGuestLabel.
  ///
  /// In en, this message translates to:
  /// **'guest link'**
  String get connectGuestLabel;

  /// No description provided for @connectGuestUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'This guest link is invalid, expired or already used.'**
  String get connectGuestUnavailableBody;

  /// No description provided for @connectGuestUnavailableHint.
  ///
  /// In en, this message translates to:
  /// **'Ask the other side to send a new guest link.'**
  String get connectGuestUnavailableHint;

  /// No description provided for @connectUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not connect'**
  String get connectUnknownTitle;

  /// No description provided for @connectUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something unexpected happened (code: {code}).'**
  String connectUnknownBody(String code);

  /// No description provided for @connectUnknownHint.
  ///
  /// In en, this message translates to:
  /// **'Try again. If it keeps happening, check the server address in the settings.'**
  String get connectUnknownHint;

  /// No description provided for @connectSwitchToPassword.
  ///
  /// In en, this message translates to:
  /// **'Use a password instead'**
  String get connectSwitchToPassword;

  /// No description provided for @connectRememberPassword.
  ///
  /// In en, this message translates to:
  /// **'Remember this device\'s password'**
  String get connectRememberPassword;

  /// No description provided for @connectRememberPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Only a fixed password is remembered, and it stays on this device.'**
  String get connectRememberPasswordHint;

  /// No description provided for @connectPasswordRemembered.
  ///
  /// In en, this message translates to:
  /// **'Remembered the password of {name}'**
  String connectPasswordRemembered(String name);

  /// No description provided for @connectSavedPasswordRejected.
  ///
  /// In en, this message translates to:
  /// **'The saved password no longer works. Asking the other side to confirm instead.'**
  String get connectSavedPasswordRejected;

  /// No description provided for @connectSavedPasswordRejectedAsk.
  ///
  /// In en, this message translates to:
  /// **'The saved password no longer works. Enter the password again to continue.'**
  String get connectSavedPasswordRejectedAsk;

  /// No description provided for @forgetPasswordAction.
  ///
  /// In en, this message translates to:
  /// **'Forget password'**
  String get forgetPasswordAction;

  /// No description provided for @forgetPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Forget the saved password of {name}?'**
  String forgetPasswordTitle(String name);

  /// No description provided for @forgetPasswordBody.
  ///
  /// In en, this message translates to:
  /// **'Next time you will have to enter the password again or ask the other side to confirm.'**
  String get forgetPasswordBody;

  /// No description provided for @forgetPasswordDone.
  ///
  /// In en, this message translates to:
  /// **'Password forgotten'**
  String get forgetPasswordDone;

  /// No description provided for @forgetPasswordFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not forget the password. Try again.'**
  String get forgetPasswordFailed;

  /// Connection error title: the Linux computer is at the Wayland sign-in screen, which the service cannot capture unless DRM capture is on.
  ///
  /// In en, this message translates to:
  /// **'The sign-in screen can’t be controlled'**
  String get connectLinuxWaylandSignInTitle;

  /// No description provided for @connectLinuxWaylandSignInBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer is at the Wayland sign-in screen, which can’t be controlled remotely right now.'**
  String get connectLinuxWaylandSignInBody;

  /// Hint for the Wayland sign-in screen error. The quoted name is the title of the DRM switch in the settings of that computer.
  ///
  /// In en, this message translates to:
  /// **'Sign in on that computer and try again. Or ask its administrator to turn on “Screen capture at sign-in and lock screens” in KubeDesk settings.'**
  String get connectLinuxWaylandSignInHint;

  /// Connection error title: the Linux computer shows a text console (TTY).
  ///
  /// In en, this message translates to:
  /// **'The computer is at a text console'**
  String get connectLinuxTextConsoleTitle;

  /// No description provided for @connectLinuxTextConsoleBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer is on a text console (TTY), not a graphical desktop.'**
  String get connectLinuxTextConsoleBody;

  /// No description provided for @connectLinuxTextConsoleHint.
  ///
  /// In en, this message translates to:
  /// **'Switch it back to the graphical desktop, then try again.'**
  String get connectLinuxTextConsoleHint;

  /// Connection error title: the Linux computer has no graphical session.
  ///
  /// In en, this message translates to:
  /// **'There is no desktop to control'**
  String get connectLinuxNoGraphicalSessionTitle;

  /// No description provided for @connectLinuxNoGraphicalSessionBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer has no graphical desktop available.'**
  String get connectLinuxNoGraphicalSessionBody;

  /// No description provided for @connectLinuxNoGraphicalSessionHint.
  ///
  /// In en, this message translates to:
  /// **'Sign in to a desktop on that computer, then try again.'**
  String get connectLinuxNoGraphicalSessionHint;

  /// Connection error title: the Linux service is still starting the desktop helper.
  ///
  /// In en, this message translates to:
  /// **'The desktop is getting ready'**
  String get connectLinuxDesktopHelperPendingTitle;

  /// No description provided for @connectLinuxDesktopHelperPendingBody.
  ///
  /// In en, this message translates to:
  /// **'The desktop of the other computer is still getting ready and can’t be controlled yet.'**
  String get connectLinuxDesktopHelperPendingBody;

  /// No description provided for @connectLinuxDesktopHelperPendingHint.
  ///
  /// In en, this message translates to:
  /// **'Wait a moment, then try again.'**
  String get connectLinuxDesktopHelperPendingHint;

  /// Connection error title: the Linux computer is locked or at the sign-in screen, so a connection that needs local approval cannot be confirmed.
  ///
  /// In en, this message translates to:
  /// **'No one can confirm this connection'**
  String get connectLinuxConfirmationUnavailableTitle;

  /// No description provided for @connectLinuxConfirmationUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer is locked or at the sign-in screen, so nobody there can confirm this connection.'**
  String get connectLinuxConfirmationUnavailableBody;

  /// No description provided for @connectLinuxConfirmationUnavailableHint.
  ///
  /// In en, this message translates to:
  /// **'Connect with its fixed password instead, or ask them to unlock the computer, then try again.'**
  String get connectLinuxConfirmationUnavailableHint;

  /// Caption above the suggestions under the connect field.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 matching device} other{{count} matching devices}}'**
  String targetsCandCount(int count);

  /// Shown when pressing Go does not connect because the choice is ambiguous.
  ///
  /// In en, this message translates to:
  /// **'Several devices match. Tap the one you mean.'**
  String get targetsCandPick;

  /// Shown when pressing Go does not connect because the only match is just the start of a name.
  ///
  /// In en, this message translates to:
  /// **'Not an exact match. Tap the device you mean.'**
  String get targetsCandPickOne;

  /// Spoken name of the list of suggestions.
  ///
  /// In en, this message translates to:
  /// **'Matching devices'**
  String get targetsCandList;

  /// Tag on a suggestion that matched the device ID.
  ///
  /// In en, this message translates to:
  /// **'ID'**
  String get targetsCandSourceId;

  /// Tag on a suggestion that matched a local alias.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get targetsCandSourceAlias;

  /// Tag on a suggestion that came from an address book.
  ///
  /// In en, this message translates to:
  /// **'Address book'**
  String get targetsCandSourceAddressBook;

  /// Tag on a suggestion that is one of the signed-in account's devices.
  ///
  /// In en, this message translates to:
  /// **'My device'**
  String get targetsCandSourceMyDevice;

  /// Tag on a suggestion that came from the recent connections.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get targetsCandSourceRecent;

  /// Hint when what was typed looks like an ID but matches nothing known.
  ///
  /// In en, this message translates to:
  /// **'No matches. Tap Connect to use it as an ID.'**
  String get targetsCandNone;

  /// Hint when what was typed is a name (not an ID) and matches nothing.
  ///
  /// In en, this message translates to:
  /// **'No matching device.'**
  String get targetsCandNoneName;

  /// Shown after Connect was pressed with a name that matches nothing.
  ///
  /// In en, this message translates to:
  /// **'No device named “{name}”. Check the name, or enter the device ID.'**
  String targetsCandNotFound(String name);

  /// Spoken label and tooltip of the pin mark on a recent connection.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get targetsRecentPinned;

  /// Action of a recent connection without an alias.
  ///
  /// In en, this message translates to:
  /// **'Set alias…'**
  String get targetsActionAlias;

  /// Action of a recent connection that has an alias.
  ///
  /// In en, this message translates to:
  /// **'Edit alias…'**
  String get targetsActionAliasEdit;

  /// Keeps a recent connection above the others.
  ///
  /// In en, this message translates to:
  /// **'Pin to top'**
  String get targetsActionPin;

  /// No description provided for @targetsActionUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get targetsActionUnpin;

  /// No description provided for @targetsActionAddBook.
  ///
  /// In en, this message translates to:
  /// **'Add to address book…'**
  String get targetsActionAddBook;

  /// No description provided for @targetsPinned.
  ///
  /// In en, this message translates to:
  /// **'“{name}” pinned to the top'**
  String targetsPinned(String name);

  /// No description provided for @targetsUnpinned.
  ///
  /// In en, this message translates to:
  /// **'“{name}” unpinned'**
  String targetsUnpinned(String name);

  /// No description provided for @targetsPinFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change the pin. Try again.'**
  String get targetsPinFailed;

  /// No description provided for @targetsAliasTitle.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get targetsAliasTitle;

  /// No description provided for @targetsAliasLabel.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get targetsAliasLabel;

  /// No description provided for @targetsAliasHint.
  ///
  /// In en, this message translates to:
  /// **'For example: Dad\'s laptop'**
  String get targetsAliasHint;

  /// No description provided for @targetsAliasHelper.
  ///
  /// In en, this message translates to:
  /// **'Device name: {name}. Only you see the alias, and it stays on this phone.'**
  String targetsAliasHelper(String name);

  /// No description provided for @targetsAliasRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove alias'**
  String get targetsAliasRemove;

  /// No description provided for @targetsAliasSaved.
  ///
  /// In en, this message translates to:
  /// **'Alias saved'**
  String get targetsAliasSaved;

  /// No description provided for @targetsAliasRemoved.
  ///
  /// In en, this message translates to:
  /// **'Alias removed'**
  String get targetsAliasRemoved;

  /// No description provided for @targetsAliasFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save the alias. Try again.'**
  String get targetsAliasFailed;

  /// No description provided for @targetsBookTitle.
  ///
  /// In en, this message translates to:
  /// **'Add to address book'**
  String get targetsBookTitle;

  /// Caption above the list of address books.
  ///
  /// In en, this message translates to:
  /// **'Which address book?'**
  String get targetsBookPick;

  /// No description provided for @targetsBookAlias.
  ///
  /// In en, this message translates to:
  /// **'Alias in the address book'**
  String get targetsBookAlias;

  /// No description provided for @targetsBookAliasHint.
  ///
  /// In en, this message translates to:
  /// **'Optional'**
  String get targetsBookAliasHint;

  /// No description provided for @targetsBookAlreadyAdded.
  ///
  /// In en, this message translates to:
  /// **'Already in this book'**
  String get targetsBookAlreadyAdded;

  /// No description provided for @targetsBookAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get targetsBookAdd;

  /// No description provided for @targetsBookAdded.
  ///
  /// In en, this message translates to:
  /// **'Added to “{book}”'**
  String targetsBookAdded(String book);

  /// No description provided for @targetsBookNone.
  ///
  /// In en, this message translates to:
  /// **'You don\'t have an address book yet. Create one to save this device.'**
  String get targetsBookNone;

  /// No description provided for @targetsBookNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Address book name'**
  String get targetsBookNameLabel;

  /// Suggested name for a new address book.
  ///
  /// In en, this message translates to:
  /// **'Favorites'**
  String get targetsBookNameDefault;

  /// No description provided for @targetsBookCreate.
  ///
  /// In en, this message translates to:
  /// **'Create and add'**
  String get targetsBookCreate;

  /// No description provided for @targetsBookLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your address books.'**
  String get targetsBookLoadFailed;

  /// No description provided for @targetsBookErrNetwork.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t reach the server. Check the connection and try again.'**
  String get targetsBookErrNetwork;

  /// No description provided for @targetsBookErrExists.
  ///
  /// In en, this message translates to:
  /// **'This device is already in that address book.'**
  String get targetsBookErrExists;

  /// No description provided for @targetsBookErrSignedOut.
  ///
  /// In en, this message translates to:
  /// **'You\'ve been signed out. Sign in again and retry.'**
  String get targetsBookErrSignedOut;

  /// No description provided for @targetsBookErrForbidden.
  ///
  /// In en, this message translates to:
  /// **'You can\'t change that address book.'**
  String get targetsBookErrForbidden;

  /// No description provided for @targetsBookErrOther.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add the device. Try again.'**
  String get targetsBookErrOther;

  /// No description provided for @targetsBookSignInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to use address books'**
  String get targetsBookSignInTitle;

  /// No description provided for @targetsBookSignInBody.
  ///
  /// In en, this message translates to:
  /// **'Address books belong to your account, so you need to sign in first. Your recent connections stay on this phone.'**
  String get targetsBookSignInBody;

  /// No description provided for @targetsBookSignInAction.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get targetsBookSignInAction;

  /// No description provided for @targetsBookNotNow.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get targetsBookNotNow;

  /// No description provided for @deviceClaimAction.
  ///
  /// In en, this message translates to:
  /// **'Add this phone to My devices'**
  String get deviceClaimAction;

  /// No description provided for @deviceClaimAdded.
  ///
  /// In en, this message translates to:
  /// **'This phone is now in My devices.'**
  String get deviceClaimAdded;

  /// No description provided for @deviceClaimOwnedByAnother.
  ///
  /// In en, this message translates to:
  /// **'This phone belongs to another account. Ask an administrator.'**
  String get deviceClaimOwnedByAnother;

  /// No description provided for @deviceClaimPending.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server. It will be added when the connection is back.'**
  String get deviceClaimPending;

  /// No description provided for @deviceClaimFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add this phone to My devices.'**
  String get deviceClaimFailed;

  /// No description provided for @myDevicesRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from My devices'**
  String get myDevicesRemove;

  /// No description provided for @myDevicesRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get myDevicesRemoveConfirm;

  /// No description provided for @myDevicesRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove “{name}” from My devices?'**
  String myDevicesRemoveTitle(String name);

  /// No description provided for @myDevicesRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'Removing it from My devices doesn\'t delete the device or disconnect it. It just stops showing in your list. Sign in on that device again, or add it manually, to bring it back.'**
  String get myDevicesRemoveBody;

  /// No description provided for @myDevicesRemoved.
  ///
  /// In en, this message translates to:
  /// **'Removed from My devices'**
  String get myDevicesRemoved;

  /// No description provided for @myDevicesRemoveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t remove it. Try again.'**
  String get myDevicesRemoveFailed;

  /// No description provided for @myDevicesControlOnly.
  ///
  /// In en, this message translates to:
  /// **'Can only control other devices'**
  String get myDevicesControlOnly;

  /// Title of the file transfer page; name is the remote device name.
  ///
  /// In en, this message translates to:
  /// **'Files · {name}'**
  String filesPageTitle(String name);

  /// Segment that shows the files on this phone.
  ///
  /// In en, this message translates to:
  /// **'This phone'**
  String get filesTabLocal;

  /// Segment that shows the files on the remote device.
  ///
  /// In en, this message translates to:
  /// **'Remote'**
  String get filesTabRemote;

  /// No description provided for @filesRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get filesRefresh;

  /// No description provided for @filesNewFolder.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get filesNewFolder;

  /// No description provided for @filesRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get filesRename;

  /// No description provided for @filesDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get filesDelete;

  /// No description provided for @filesSelectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get filesSelectAll;

  /// No description provided for @filesCancelSelection.
  ///
  /// In en, this message translates to:
  /// **'Cancel selection'**
  String get filesCancelSelection;

  /// No description provided for @filesPathBar.
  ///
  /// In en, this message translates to:
  /// **'Current folder'**
  String get filesPathBar;

  /// No description provided for @filesItemsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Empty} =1{1 item} other{{count} items}}'**
  String filesItemsCount(int count);

  /// No description provided for @filesSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String filesSelectedCount(int count);

  /// No description provided for @filesEmptyFolder.
  ///
  /// In en, this message translates to:
  /// **'This folder is empty'**
  String get filesEmptyFolder;

  /// No description provided for @filesEmptyFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Pull down to refresh.'**
  String get filesEmptyFolderHint;

  /// No description provided for @filesLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get filesLoading;

  /// No description provided for @filesErrorTitleNotFound.
  ///
  /// In en, this message translates to:
  /// **'Folder not found'**
  String get filesErrorTitleNotFound;

  /// No description provided for @filesErrorBodyNotFound.
  ///
  /// In en, this message translates to:
  /// **'It may have been moved or deleted.'**
  String get filesErrorBodyNotFound;

  /// No description provided for @filesErrorTitleConnection.
  ///
  /// In en, this message translates to:
  /// **'Connection problem'**
  String get filesErrorTitleConnection;

  /// No description provided for @filesErrorBodyConnection.
  ///
  /// In en, this message translates to:
  /// **'Check the connection to the remote device and try again.'**
  String get filesErrorBodyConnection;

  /// No description provided for @filesErrorTitleGeneric.
  ///
  /// In en, this message translates to:
  /// **'Can\'t open this folder'**
  String get filesErrorTitleGeneric;

  /// No description provided for @filesErrorBodyGeneric.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong while reading the folder.'**
  String get filesErrorBodyGeneric;

  /// No description provided for @filesGoUp.
  ///
  /// In en, this message translates to:
  /// **'Up one level'**
  String get filesGoUp;

  /// No description provided for @filesUpload.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get filesUpload;

  /// No description provided for @filesUploadHere.
  ///
  /// In en, this message translates to:
  /// **'Upload to the remote folder'**
  String get filesUploadHere;

  /// No description provided for @filesDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get filesDownload;

  /// No description provided for @filesDownloadHere.
  ///
  /// In en, this message translates to:
  /// **'Download to this phone'**
  String get filesDownloadHere;

  /// No description provided for @filesNewFolderTitle.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get filesNewFolderTitle;

  /// No description provided for @filesNewFolderDefault.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get filesNewFolderDefault;

  /// No description provided for @filesNewFolderCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get filesNewFolderCreate;

  /// No description provided for @filesNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get filesNameLabel;

  /// No description provided for @filesRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get filesRenameTitle;

  /// No description provided for @filesNameInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a name without slashes.'**
  String get filesNameInvalid;

  /// No description provided for @filesNameExists.
  ///
  /// In en, this message translates to:
  /// **'An item with this name already exists.'**
  String get filesNameExists;

  /// No description provided for @filesDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Delete 1 item?} other{Delete {count} items?}}'**
  String filesDeleteTitle(int count);

  /// No description provided for @filesDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'The selected items will be permanently deleted on the remote device. This can\'t be undone.'**
  String get filesDeleteBody;

  /// No description provided for @filesOpFailed.
  ///
  /// In en, this message translates to:
  /// **'That didn\'t work. Check the connection and try again.'**
  String get filesOpFailed;

  /// No description provided for @filesDetailsKindFolder.
  ///
  /// In en, this message translates to:
  /// **'Folder'**
  String get filesDetailsKindFolder;

  /// No description provided for @filesDetailsKindFile.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get filesDetailsKindFile;

  /// No description provided for @filesDetailsKind.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get filesDetailsKind;

  /// No description provided for @filesDetailsSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get filesDetailsSize;

  /// No description provided for @filesDetailsModified.
  ///
  /// In en, this message translates to:
  /// **'Modified'**
  String get filesDetailsModified;

  /// No description provided for @filesDetailsPath.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get filesDetailsPath;

  /// No description provided for @filesDetailsCopyPath.
  ///
  /// In en, this message translates to:
  /// **'Copy path'**
  String get filesDetailsCopyPath;

  /// No description provided for @filesTransfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get filesTransfers;

  /// No description provided for @filesTransfersOpen.
  ///
  /// In en, this message translates to:
  /// **'Show transfers'**
  String get filesTransfersOpen;

  /// No description provided for @filesTransfersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No transfers yet'**
  String get filesTransfersEmpty;

  /// No description provided for @filesTransfersEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Select items and tap Upload or Download.'**
  String get filesTransfersEmptyHint;

  /// No description provided for @filesClearFinished.
  ///
  /// In en, this message translates to:
  /// **'Clear finished'**
  String get filesClearFinished;

  /// No description provided for @filesStripActive.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 transfer running} other{{count} transfers running}}'**
  String filesStripActive(int count);

  /// No description provided for @filesStripPaused.
  ///
  /// In en, this message translates to:
  /// **'Transfers paused'**
  String get filesStripPaused;

  /// No description provided for @filesStripConflict.
  ///
  /// In en, this message translates to:
  /// **'A transfer needs a decision'**
  String get filesStripConflict;

  /// No description provided for @filesStripFailed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 transfer failed} other{{count} transfers failed}}'**
  String filesStripFailed(int count);

  /// No description provided for @filesStripDone.
  ///
  /// In en, this message translates to:
  /// **'All transfers finished'**
  String get filesStripDone;

  /// No description provided for @filesJobTo.
  ///
  /// In en, this message translates to:
  /// **'to {path}'**
  String filesJobTo(String path);

  /// No description provided for @filesJobProgress.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total}'**
  String filesJobProgress(String done, String total);

  /// No description provided for @filesJobEta.
  ///
  /// In en, this message translates to:
  /// **'{time} left'**
  String filesJobEta(String time);

  /// No description provided for @filesDurationS.
  ///
  /// In en, this message translates to:
  /// **'{s} s'**
  String filesDurationS(int s);

  /// No description provided for @filesDurationMS.
  ///
  /// In en, this message translates to:
  /// **'{m} min {s} s'**
  String filesDurationMS(int m, int s);

  /// No description provided for @filesDurationHM.
  ///
  /// In en, this message translates to:
  /// **'{h} h {m} min'**
  String filesDurationHM(int h, int m);

  /// No description provided for @filesStateQueued.
  ///
  /// In en, this message translates to:
  /// **'Queued'**
  String get filesStateQueued;

  /// No description provided for @filesStateRunning.
  ///
  /// In en, this message translates to:
  /// **'Transferring'**
  String get filesStateRunning;

  /// No description provided for @filesStatePaused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get filesStatePaused;

  /// No description provided for @filesStateDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get filesStateDone;

  /// No description provided for @filesStateFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get filesStateFailed;

  /// No description provided for @filesStateConflict.
  ///
  /// In en, this message translates to:
  /// **'Needs a decision'**
  String get filesStateConflict;

  /// No description provided for @filesJobUploading.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get filesJobUploading;

  /// No description provided for @filesJobDownloading.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get filesJobDownloading;

  /// No description provided for @filesPause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get filesPause;

  /// No description provided for @filesResume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get filesResume;

  /// No description provided for @filesCancelJob.
  ///
  /// In en, this message translates to:
  /// **'Cancel transfer'**
  String get filesCancelJob;

  /// No description provided for @filesResolve.
  ///
  /// In en, this message translates to:
  /// **'Resolve'**
  String get filesResolve;

  /// No description provided for @filesJobErrorNotFound.
  ///
  /// In en, this message translates to:
  /// **'The file or folder was not found.'**
  String get filesJobErrorNotFound;

  /// No description provided for @filesJobErrorConnection.
  ///
  /// In en, this message translates to:
  /// **'The connection was lost.'**
  String get filesJobErrorConnection;

  /// No description provided for @filesJobErrorCancelled.
  ///
  /// In en, this message translates to:
  /// **'The transfer was cancelled.'**
  String get filesJobErrorCancelled;

  /// No description provided for @filesJobErrorGeneric.
  ///
  /// In en, this message translates to:
  /// **'The transfer could not be completed.'**
  String get filesJobErrorGeneric;

  /// No description provided for @filesConflictTitle.
  ///
  /// In en, this message translates to:
  /// **'File already exists'**
  String get filesConflictTitle;

  /// No description provided for @filesConflictBody.
  ///
  /// In en, this message translates to:
  /// **'“{name}” already exists in the destination folder.'**
  String filesConflictBody(String name);

  /// No description provided for @filesConflictExisting.
  ///
  /// In en, this message translates to:
  /// **'Existing file'**
  String get filesConflictExisting;

  /// No description provided for @filesConflictIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming file'**
  String get filesConflictIncoming;

  /// No description provided for @filesConflictNewer.
  ///
  /// In en, this message translates to:
  /// **'Newer'**
  String get filesConflictNewer;

  /// No description provided for @filesConflictOverwrite.
  ///
  /// In en, this message translates to:
  /// **'Replace'**
  String get filesConflictOverwrite;

  /// No description provided for @filesConflictSkip.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get filesConflictSkip;

  /// No description provided for @filesConflictKeepBoth.
  ///
  /// In en, this message translates to:
  /// **'Keep both'**
  String get filesConflictKeepBoth;

  /// No description provided for @filesConflictHint.
  ///
  /// In en, this message translates to:
  /// **'“Keep both” saves the incoming file under a new name.'**
  String get filesConflictHint;

  /// No description provided for @filesConflictApplyAll.
  ///
  /// In en, this message translates to:
  /// **'Apply to all remaining conflicts'**
  String get filesConflictApplyAll;

  /// No description provided for @followTitle.
  ///
  /// In en, this message translates to:
  /// **'Follow the operator'**
  String get followTitle;

  /// No description provided for @followFollowing.
  ///
  /// In en, this message translates to:
  /// **'Following {name}'**
  String followFollowing(String name);

  /// No description provided for @followFollowingLocal.
  ///
  /// In en, this message translates to:
  /// **'Following this computer'**
  String get followFollowingLocal;

  /// No description provided for @followNobody.
  ///
  /// In en, this message translates to:
  /// **'The view stays put while no one is operating'**
  String get followNobody;

  /// No description provided for @followMine.
  ///
  /// In en, this message translates to:
  /// **'You are operating, so you are not following anyone'**
  String get followMine;

  /// No description provided for @followPaused.
  ///
  /// In en, this message translates to:
  /// **'Paused because you moved the view yourself'**
  String get followPaused;

  /// No description provided for @followOff.
  ///
  /// In en, this message translates to:
  /// **'With this off, the view never switches by itself'**
  String get followOff;

  /// No description provided for @followResume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get followResume;

  /// No description provided for @followSwitched.
  ///
  /// In en, this message translates to:
  /// **'Following {name} to display {number}'**
  String followSwitched(String name, int number);

  /// No description provided for @followPausedPill.
  ///
  /// In en, this message translates to:
  /// **'Paused following {name}'**
  String followPausedPill(String name);

  /// No description provided for @followResumeAction.
  ///
  /// In en, this message translates to:
  /// **'Resume following'**
  String get followResumeAction;

  /// Title of the chat sheet while several people are connected to the computer.
  ///
  /// In en, this message translates to:
  /// **'Group chat'**
  String get chatGroupTitleName;

  /// Number of people in the group chat, shown after the title.
  ///
  /// In en, this message translates to:
  /// **'{count} people'**
  String chatGroupTitleCount(int count);

  /// Spoken form of the group chat title.
  ///
  /// In en, this message translates to:
  /// **'Group chat, {count} people'**
  String chatGroupTitle(int count);

  /// No description provided for @chatGroupBeforeJoin.
  ///
  /// In en, this message translates to:
  /// **'Messages from before you joined are not shown'**
  String get chatGroupBeforeJoin;

  /// No description provided for @chatGroupEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Messages here go to everyone connected to this computer'**
  String get chatGroupEmptyBody;

  /// Marks messages written by the person at the computer.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get chatTagLocal;

  /// Marks messages written by an agent.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get chatTagAgent;

  /// No description provided for @chatRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Sending too fast. Try again in a moment.'**
  String get chatRateLimited;

  /// No description provided for @chatUnreadCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 unread message} other{{count} unread messages}}'**
  String chatUnreadCount(int count);

  /// Spoken form of the preview of a new message.
  ///
  /// In en, this message translates to:
  /// **'{name}: {text}'**
  String chatPreviewReading(String name, String text);

  /// No description provided for @chatPreviewOpenHint.
  ///
  /// In en, this message translates to:
  /// **'Open the chat'**
  String get chatPreviewOpenHint;

  /// No description provided for @homeServerOnline.
  ///
  /// In en, this message translates to:
  /// **'Server connected'**
  String get homeServerOnline;

  /// No description provided for @homeServerConnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get homeServerConnecting;

  /// No description provided for @homeServerOffline.
  ///
  /// In en, this message translates to:
  /// **'Not connected'**
  String get homeServerOffline;

  /// No description provided for @homeServerNotSet.
  ///
  /// In en, this message translates to:
  /// **'No server set'**
  String get homeServerNotSet;

  /// No description provided for @homeServerError.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server'**
  String get homeServerError;

  /// No description provided for @homeServerSettings.
  ///
  /// In en, this message translates to:
  /// **'Server settings'**
  String get homeServerSettings;

  /// No description provided for @homeYourId.
  ///
  /// In en, this message translates to:
  /// **'Your ID'**
  String get homeYourId;

  /// No description provided for @homeIdCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy ID'**
  String get homeIdCopy;

  /// No description provided for @homeIdCopied.
  ///
  /// In en, this message translates to:
  /// **'ID copied'**
  String get homeIdCopied;

  /// No description provided for @homeIdMissing.
  ///
  /// In en, this message translates to:
  /// **'Not registered'**
  String get homeIdMissing;

  /// No description provided for @homeIdRegistering.
  ///
  /// In en, this message translates to:
  /// **'Registering…'**
  String get homeIdRegistering;

  /// No description provided for @homeOtpLabel.
  ///
  /// In en, this message translates to:
  /// **'One-time password'**
  String get homeOtpLabel;

  /// No description provided for @homeOtpShow.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get homeOtpShow;

  /// No description provided for @homeOtpHide.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get homeOtpHide;

  /// No description provided for @homeOtpRefresh.
  ///
  /// In en, this message translates to:
  /// **'Generate a new password'**
  String get homeOtpRefresh;

  /// No description provided for @homeOtpCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy password'**
  String get homeOtpCopy;

  /// No description provided for @homeOtpCopied.
  ///
  /// In en, this message translates to:
  /// **'Password copied'**
  String get homeOtpCopied;

  /// No description provided for @homeConnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect to a remote device'**
  String get homeConnectTitle;

  /// No description provided for @homeConnectHint.
  ///
  /// In en, this message translates to:
  /// **'Remote ID'**
  String get homeConnectHint;

  /// No description provided for @homeConnectButton.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get homeConnectButton;

  /// No description provided for @homeConnectClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get homeConnectClear;

  /// No description provided for @homeOptionViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get homeOptionViewOnly;

  /// No description provided for @homeOptionViewOnlyTip.
  ///
  /// In en, this message translates to:
  /// **'Watch the screen without sending keyboard or mouse input.'**
  String get homeOptionViewOnlyTip;

  /// No description provided for @homeOptionPath.
  ///
  /// In en, this message translates to:
  /// **'Route'**
  String get homeOptionPath;

  /// No description provided for @homePathAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get homePathAuto;

  /// No description provided for @homePathDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get homePathDirect;

  /// No description provided for @homePathRelay.
  ///
  /// In en, this message translates to:
  /// **'Relay'**
  String get homePathRelay;

  /// No description provided for @homePathTip.
  ///
  /// In en, this message translates to:
  /// **'Auto picks the best route and upgrades it when possible. Direct only tries a peer-to-peer link. Relay always goes through the server.'**
  String get homePathTip;

  /// No description provided for @homeRecentTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent connections'**
  String get homeRecentTitle;

  /// No description provided for @homeRecentEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No recent connections'**
  String get homeRecentEmptyTitle;

  /// No description provided for @homeRecentEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Devices you connect to will appear here.'**
  String get homeRecentEmptyBody;

  /// No description provided for @homeRecentConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get homeRecentConnect;

  /// No description provided for @homeRecentConnectViewOnly.
  ///
  /// In en, this message translates to:
  /// **'Connect (view only)'**
  String get homeRecentConnectViewOnly;

  /// No description provided for @homeRecentFill.
  ///
  /// In en, this message translates to:
  /// **'Use this ID'**
  String get homeRecentFill;

  /// No description provided for @homeRecentRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from list'**
  String get homeRecentRemove;

  /// No description provided for @homeRecentMore.
  ///
  /// In en, this message translates to:
  /// **'More actions'**
  String get homeRecentMore;

  /// No description provided for @homeRecentOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get homeRecentOnline;

  /// No description provided for @homeRecentOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get homeRecentOffline;

  /// No description provided for @homeTimeNow.
  ///
  /// In en, this message translates to:
  /// **'Just now'**
  String get homeTimeNow;

  /// No description provided for @homeTimeMinutes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 minute ago} other{{count} minutes ago}}'**
  String homeTimeMinutes(int count);

  /// No description provided for @homeTimeHours.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 hour ago} other{{count} hours ago}}'**
  String homeTimeHours(int count);

  /// No description provided for @homeTimeYesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get homeTimeYesterday;

  /// No description provided for @homeTimeDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day ago} other{{count} days ago}}'**
  String homeTimeDays(int count);

  /// No description provided for @homeSettingsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get homeSettingsTooltip;

  /// No description provided for @homeThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get homeThisDevice;

  /// No description provided for @homeConnectSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the ID shown on the other device, or scan its QR code.'**
  String get homeConnectSubtitle;

  /// No description provided for @homeConnectPaste.
  ///
  /// In en, this message translates to:
  /// **'Paste ID'**
  String get homeConnectPaste;

  /// No description provided for @homeScanButton.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get homeScanButton;

  /// No description provided for @homeScanTooltip.
  ///
  /// In en, this message translates to:
  /// **'Scan a QR code'**
  String get homeScanTooltip;

  /// No description provided for @homeOptionsToggle.
  ///
  /// In en, this message translates to:
  /// **'Connection options'**
  String get homeOptionsToggle;

  /// No description provided for @homeIdMissingHint.
  ///
  /// In en, this message translates to:
  /// **'Connect to a server to get an ID for this phone.'**
  String get homeIdMissingHint;

  /// No description provided for @homeOtpHelp.
  ///
  /// In en, this message translates to:
  /// **'Give it to the person who connects to this phone. Refresh it to invalidate the old one.'**
  String get homeOtpHelp;

  /// No description provided for @homeHostEntryTitle.
  ///
  /// In en, this message translates to:
  /// **'Let others control this phone'**
  String get homeHostEntryTitle;

  /// No description provided for @homeHostEntrySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Share the screen with a connection code'**
  String get homeHostEntrySubtitle;

  /// No description provided for @homeExperimental.
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get homeExperimental;

  /// No description provided for @homeRecentSubtitle.
  ///
  /// In en, this message translates to:
  /// **'{id} · {time}'**
  String homeRecentSubtitle(String id, String time);

  /// No description provided for @homeServerStatusSemantics.
  ///
  /// In en, this message translates to:
  /// **'Server status: {status}. Opens the server settings.'**
  String homeServerStatusSemantics(String status);

  /// No description provided for @serverErrorShow.
  ///
  /// In en, this message translates to:
  /// **'Show details'**
  String get serverErrorShow;

  /// No description provided for @serverErrorHide.
  ///
  /// In en, this message translates to:
  /// **'Hide details'**
  String get serverErrorHide;

  /// No description provided for @hostEntryTitle.
  ///
  /// In en, this message translates to:
  /// **'Share this phone'**
  String get hostEntryTitle;

  /// No description provided for @hostExperimental.
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get hostExperimental;

  /// No description provided for @hostIntroTitle.
  ///
  /// In en, this message translates to:
  /// **'Let others control this phone'**
  String get hostIntroTitle;

  /// No description provided for @hostIntroBody.
  ///
  /// In en, this message translates to:
  /// **'Share your screen and allow taps, swipes and text in focused fields. This experimental mode stops when sharing ends or the screen rotates.'**
  String get hostIntroBody;

  /// No description provided for @hostStepsTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get hostStepsTitle;

  /// No description provided for @hostScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen capture'**
  String get hostScreenTitle;

  /// No description provided for @hostScreenWhy.
  ///
  /// In en, this message translates to:
  /// **'Lets the other person see this screen. Android asks for your consent every time sharing starts and shows a recording indicator while it runs.'**
  String get hostScreenWhy;

  /// No description provided for @hostAccessibilityTitle.
  ///
  /// In en, this message translates to:
  /// **'Accessibility service'**
  String get hostAccessibilityTitle;

  /// No description provided for @hostAccessibilityWhy.
  ///
  /// In en, this message translates to:
  /// **'Lets the other person tap and type on this phone. Nothing is installed, and you can turn it off at any time in the system accessibility settings.'**
  String get hostAccessibilityWhy;

  /// No description provided for @hostGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted'**
  String get hostGranted;

  /// No description provided for @hostMissing.
  ///
  /// In en, this message translates to:
  /// **'Not granted'**
  String get hostMissing;

  /// No description provided for @hostAuthorise.
  ///
  /// In en, this message translates to:
  /// **'Authorise'**
  String get hostAuthorise;

  /// No description provided for @hostOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get hostOpenSettings;

  /// No description provided for @hostRecheck.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get hostRecheck;

  /// No description provided for @hostChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get hostChecking;

  /// No description provided for @hostPrivacyTitle.
  ///
  /// In en, this message translates to:
  /// **'What the other person can see'**
  String get hostPrivacyTitle;

  /// No description provided for @hostPrivacyBody.
  ///
  /// In en, this message translates to:
  /// **'While sharing, the other person sees everything on this screen, including notifications, and can tap and type. You can stop at any time, from the notification or from this page.'**
  String get hostPrivacyBody;

  /// No description provided for @hostPhoneTitle.
  ///
  /// In en, this message translates to:
  /// **'This phone'**
  String get hostPhoneTitle;

  /// No description provided for @hostPhoneId.
  ///
  /// In en, this message translates to:
  /// **'Device ID'**
  String get hostPhoneId;

  /// No description provided for @hostPhoneIdMissing.
  ///
  /// In en, this message translates to:
  /// **'Not registered yet'**
  String get hostPhoneIdMissing;

  /// No description provided for @hostPhoneOtp.
  ///
  /// In en, this message translates to:
  /// **'One-time password'**
  String get hostPhoneOtp;

  /// No description provided for @hostQrTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection code'**
  String get hostQrTitle;

  /// No description provided for @hostQrBody.
  ///
  /// In en, this message translates to:
  /// **'Another device scans this code to connect without typing the ID and password. The code is short-lived; refresh it if a scan fails.'**
  String get hostQrBody;

  /// No description provided for @hostQrLoading.
  ///
  /// In en, this message translates to:
  /// **'Creating the code…'**
  String get hostQrLoading;

  /// No description provided for @hostQrError.
  ///
  /// In en, this message translates to:
  /// **'Could not create the code'**
  String get hostQrError;

  /// No description provided for @hostQrRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh code'**
  String get hostQrRefresh;

  /// No description provided for @hostQrSemantics.
  ///
  /// In en, this message translates to:
  /// **'QR code for connecting to this phone'**
  String get hostQrSemantics;

  /// No description provided for @hostStart.
  ///
  /// In en, this message translates to:
  /// **'Start sharing'**
  String get hostStart;

  /// No description provided for @hostStartBlocked.
  ///
  /// In en, this message translates to:
  /// **'Grant both permissions above to start sharing.'**
  String get hostStartBlocked;

  /// No description provided for @hostNotReadyTitle.
  ///
  /// In en, this message translates to:
  /// **'Sharing is not available yet'**
  String get hostNotReadyTitle;

  /// No description provided for @hostNotReadyBody.
  ///
  /// In en, this message translates to:
  /// **'Screen sharing and remote input are delivered by the native module, which is not part of this build. Nothing was started.'**
  String get hostNotReadyBody;

  /// No description provided for @hostUnsupportedTitle.
  ///
  /// In en, this message translates to:
  /// **'This device cannot be controlled'**
  String get hostUnsupportedTitle;

  /// No description provided for @hostUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'iPhone and iPad can control other devices but cannot be controlled.'**
  String get hostUnsupportedBody;

  /// No description provided for @hostStop.
  ///
  /// In en, this message translates to:
  /// **'Stop sharing'**
  String get hostStop;

  /// No description provided for @hostWorking.
  ///
  /// In en, this message translates to:
  /// **'Updating sharing…'**
  String get hostWorking;

  /// No description provided for @hostActiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen sharing is active'**
  String get hostActiveTitle;

  /// No description provided for @hostActiveBody.
  ///
  /// In en, this message translates to:
  /// **'Only approved connections can view and control this phone. Stop sharing here or from the notification.'**
  String get hostActiveBody;

  /// No description provided for @hostErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not update screen sharing'**
  String get hostErrorTitle;

  /// No description provided for @hostErrorBody.
  ///
  /// In en, this message translates to:
  /// **'Check the permissions and server connection, then try again.'**
  String get hostErrorBody;

  /// Headline of the full-screen page that asks the person holding the phone to allow or reject a connection.
  ///
  /// In en, this message translates to:
  /// **'{name} wants to control this phone'**
  String hostApprovalHeadline(String name);

  /// No description provided for @hostFieldId.
  ///
  /// In en, this message translates to:
  /// **'ID'**
  String get hostFieldId;

  /// No description provided for @hostFieldFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint'**
  String get hostFieldFingerprint;

  /// No description provided for @hostSasLabel.
  ///
  /// In en, this message translates to:
  /// **'Security code'**
  String get hostSasLabel;

  /// No description provided for @hostSasHint.
  ///
  /// In en, this message translates to:
  /// **'Check that the other person sees the same code. If it differs, reject the request.'**
  String get hostSasHint;

  /// No description provided for @hostApprovalPermissions.
  ///
  /// In en, this message translates to:
  /// **'Permissions to grant'**
  String get hostApprovalPermissions;

  /// No description provided for @hostPermissionLocked.
  ///
  /// In en, this message translates to:
  /// **'Required for every connection'**
  String get hostPermissionLocked;

  /// No description provided for @hostCountdown.
  ///
  /// In en, this message translates to:
  /// **'Auto-rejects in {seconds} s'**
  String hostCountdown(int seconds);

  /// No description provided for @hostReject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get hostReject;

  /// No description provided for @hostAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get hostAllow;

  /// No description provided for @hostAllowLocked.
  ///
  /// In en, this message translates to:
  /// **'Allow ({seconds})'**
  String hostAllowLocked(int seconds);

  /// No description provided for @hostScamTitle.
  ///
  /// In en, this message translates to:
  /// **'Scam warning'**
  String get hostScamTitle;

  /// No description provided for @hostScamBody.
  ///
  /// In en, this message translates to:
  /// **'This device has never connected to your phone before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Reject.'**
  String get hostScamBody;

  /// Notice at the host when the idle limit ended an incoming session and its length is not known
  ///
  /// In en, this message translates to:
  /// **'{name} had no activity for a long time and was disconnected automatically.'**
  String hostEndIdle(String name);

  /// Same, with the idle limit that applied
  ///
  /// In en, this message translates to:
  /// **'{name} had no activity for {minutes, plural, =1{1 minute} other{{minutes} minutes}} and was disconnected automatically.'**
  String hostEndIdleMinutes(String name, int minutes);

  /// Notice at the host when an administrator rule or a policy change ended an incoming session
  ///
  /// In en, this message translates to:
  /// **'{name} was disconnected by an administrator policy.'**
  String hostEndPolicy(String name);

  /// No description provided for @hostEndEndedHere.
  ///
  /// In en, this message translates to:
  /// **'You disconnected {name}.'**
  String hostEndEndedHere(String name);

  /// No description provided for @hostEndShutdown.
  ///
  /// In en, this message translates to:
  /// **'{name} was disconnected because KubeDesk closed.'**
  String hostEndShutdown(String name);

  /// No description provided for @hostEndControllerLeft.
  ///
  /// In en, this message translates to:
  /// **'{name} ended the connection.'**
  String hostEndControllerLeft(String name);

  /// No description provided for @hostEndNetwork.
  ///
  /// In en, this message translates to:
  /// **'The connection to {name} dropped (network problem).'**
  String hostEndNetwork(String name);

  /// No description provided for @hostEndProtocol.
  ///
  /// In en, this message translates to:
  /// **'The connection with {name} ended because of a protocol error.'**
  String hostEndProtocol(String name);

  /// No description provided for @hostEndAuth.
  ///
  /// In en, this message translates to:
  /// **'The connection with {name} ended because authentication failed.'**
  String hostEndAuth(String name);

  /// No description provided for @hostEndPermission.
  ///
  /// In en, this message translates to:
  /// **'The connection with {name} ended because a permission was denied.'**
  String hostEndPermission(String name);

  /// No description provided for @hostEndInternal.
  ///
  /// In en, this message translates to:
  /// **'The connection with {name} ended because of an internal error.'**
  String hostEndInternal(String name);

  /// No description provided for @hostEndOther.
  ///
  /// In en, this message translates to:
  /// **'The connection with {name} has ended.'**
  String hostEndOther(String name);

  /// No description provided for @hostEndDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get hostEndDismiss;

  /// Notice at the host when the IP allowlist refused a connection whose source address is not known
  ///
  /// In en, this message translates to:
  /// **'A connection was refused: it is not on the IP allowlist.'**
  String get hostRejectIp;

  /// No description provided for @hostRejectIpFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection from {address} was refused: it is not on the IP allowlist.'**
  String hostRejectIpFrom(String address);

  /// Notice at the host when no free incoming connection slot was left
  ///
  /// In en, this message translates to:
  /// **'A connection was refused: too many connections are already open.'**
  String get hostRejectLimit;

  /// No description provided for @hostRejectLimitFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection from {address} was refused: too many connections are already open.'**
  String hostRejectLimitFrom(String address);

  /// Notice at the host when the person here declined a request or the local policy refused it
  ///
  /// In en, this message translates to:
  /// **'A connection request was refused: it was declined or does not fit the policy of this device.'**
  String get hostRejectDenied;

  /// No description provided for @hostRejectDeniedFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection request from {address} was refused: it was declined or does not fit the policy of this device.'**
  String hostRejectDeniedFrom(String address);

  /// Notice at the host when a connection request was not confirmed before its deadline
  ///
  /// In en, this message translates to:
  /// **'A connection request was refused: nobody confirmed it in time.'**
  String get hostRejectTimeout;

  /// No description provided for @hostRejectTimeoutFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection request from {address} was refused: nobody confirmed it in time.'**
  String hostRejectTimeoutFrom(String address);

  /// Notice at the host when a connection failed to authenticate
  ///
  /// In en, this message translates to:
  /// **'A connection was refused: authentication failed.'**
  String get hostRejectAuth;

  /// No description provided for @hostRejectAuthFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection from {address} was refused: authentication failed.'**
  String hostRejectAuthFrom(String address);

  /// Several failed authentications in a row, shown as one notice; the source address is not known or differs
  ///
  /// In en, this message translates to:
  /// **'{count} connections in a row failed to authenticate and were refused.'**
  String hostRejectAuthMany(int count);

  /// No description provided for @hostRejectAuthManyFrom.
  ///
  /// In en, this message translates to:
  /// **'{count} connections in a row from {address} failed to authenticate and were refused.'**
  String hostRejectAuthManyFrom(String address, int count);

  /// Notice at the host for a refusal this version does not know
  ///
  /// In en, this message translates to:
  /// **'A connection was refused.'**
  String get hostRejectOther;

  /// No description provided for @hostRejectOtherFrom.
  ///
  /// In en, this message translates to:
  /// **'A connection from {address} was refused.'**
  String hostRejectOtherFrom(String address);

  /// No description provided for @nearbyEntryTooltip.
  ///
  /// In en, this message translates to:
  /// **'Nearby devices'**
  String get nearbyEntryTooltip;

  /// No description provided for @nearbyTitle.
  ///
  /// In en, this message translates to:
  /// **'Nearby devices'**
  String get nearbyTitle;

  /// No description provided for @nearbySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Cast, extend your screen and share a keyboard and mouse between devices close to you.'**
  String get nearbySubtitle;

  /// No description provided for @nearbySecondScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screen'**
  String get nearbySecondScreenTitle;

  /// No description provided for @nearbySecondScreenBody.
  ///
  /// In en, this message translates to:
  /// **'Use this device as an extra screen of a computer.'**
  String get nearbySecondScreenBody;

  /// No description provided for @nearbyKeyboardTitle.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse across screens'**
  String get nearbyKeyboardTitle;

  /// No description provided for @nearbyKeyboardBody.
  ///
  /// In en, this message translates to:
  /// **'Move one keyboard and mouse between several computers as if they were one.'**
  String get nearbyKeyboardBody;

  /// No description provided for @castTitle.
  ///
  /// In en, this message translates to:
  /// **'Cast'**
  String get castTitle;

  /// No description provided for @castBody.
  ///
  /// In en, this message translates to:
  /// **'Show a screen or a window of this device on another one nearby, or receive what others cast to this one.'**
  String get castBody;

  /// No description provided for @castSendTitle.
  ///
  /// In en, this message translates to:
  /// **'Cast to another device'**
  String get castSendTitle;

  /// No description provided for @castSearching.
  ///
  /// In en, this message translates to:
  /// **'Looking for devices…'**
  String get castSearching;

  /// No description provided for @castGroupLan.
  ///
  /// In en, this message translates to:
  /// **'On this network'**
  String get castGroupLan;

  /// No description provided for @castGroupBook.
  ///
  /// In en, this message translates to:
  /// **'Your devices'**
  String get castGroupBook;

  /// No description provided for @castReachLan.
  ///
  /// In en, this message translates to:
  /// **'On this network'**
  String get castReachLan;

  /// No description provided for @castReachServer.
  ///
  /// In en, this message translates to:
  /// **'Over the internet'**
  String get castReachServer;

  /// No description provided for @castTargetReady.
  ///
  /// In en, this message translates to:
  /// **'Ready to receive'**
  String get castTargetReady;

  /// No description provided for @castTargetNotReady.
  ///
  /// In en, this message translates to:
  /// **'Receiving is off'**
  String get castTargetNotReady;

  /// No description provided for @castTargetNotReadyTip.
  ///
  /// In en, this message translates to:
  /// **'This device doesn\'t say it is receiving casts. It may need “Receive casts” turned on first.'**
  String get castTargetNotReadyTip;

  /// No description provided for @castTargetOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get castTargetOffline;

  /// No description provided for @castTargetTrusted.
  ///
  /// In en, this message translates to:
  /// **'Trusted'**
  String get castTargetTrusted;

  /// No description provided for @castTargetAction.
  ///
  /// In en, this message translates to:
  /// **'Cast'**
  String get castTargetAction;

  /// No description provided for @castEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No devices to cast to yet'**
  String get castEmptyTitle;

  /// No description provided for @castEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'On the other device, turn on “Receive casts” and it will show up here. Both devices need to be on the same network, or signed in to the same account.'**
  String get castEmptyBody;

  /// No description provided for @castDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Cast to {name}'**
  String castDialogTitle(String name);

  /// No description provided for @castContentTitle.
  ///
  /// In en, this message translates to:
  /// **'What to cast'**
  String get castContentTitle;

  /// No description provided for @castContentScreens.
  ///
  /// In en, this message translates to:
  /// **'Screens'**
  String get castContentScreens;

  /// No description provided for @castContentWindows.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get castContentWindows;

  /// No description provided for @castContentSingle.
  ///
  /// In en, this message translates to:
  /// **'The whole screen'**
  String get castContentSingle;

  /// No description provided for @castContentLoading.
  ///
  /// In en, this message translates to:
  /// **'Reading what can be cast…'**
  String get castContentLoading;

  /// No description provided for @castContentNone.
  ///
  /// In en, this message translates to:
  /// **'Nothing can be cast from this device right now. Check that KubeDesk may record the screen.'**
  String get castContentNone;

  /// No description provided for @castContentSize.
  ///
  /// In en, this message translates to:
  /// **'{width} × {height}'**
  String castContentSize(int width, int height);

  /// No description provided for @castOptionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Options'**
  String get castOptionsTitle;

  /// No description provided for @castOptionAudio.
  ///
  /// In en, this message translates to:
  /// **'Include sound'**
  String get castOptionAudio;

  /// No description provided for @castOptionAudioBody.
  ///
  /// In en, this message translates to:
  /// **'Play the sound of this device on the other one.'**
  String get castOptionAudioBody;

  /// No description provided for @castOptionControl.
  ///
  /// In en, this message translates to:
  /// **'Let them control this device'**
  String get castOptionControl;

  /// No description provided for @castOptionControlBody.
  ///
  /// In en, this message translates to:
  /// **'They can use their keyboard and mouse on this device. Only turn this on for someone you fully trust. Off by default.'**
  String get castOptionControlBody;

  /// No description provided for @castCodeTitle.
  ///
  /// In en, this message translates to:
  /// **'Cast code'**
  String get castCodeTitle;

  /// No description provided for @castCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Find the 6 digits on the other device, under “Receive casts”. Leave it empty and the other side has to tap Allow.'**
  String get castCodeHint;

  /// No description provided for @castCodeTrusted.
  ///
  /// In en, this message translates to:
  /// **'This is one of your trusted devices, so you can start without a code. If it has not turned on “Trusted devices cast directly”, the other side has to tap Allow.'**
  String get castCodeTrusted;

  /// No description provided for @castCodeUse.
  ///
  /// In en, this message translates to:
  /// **'Use a code instead'**
  String get castCodeUse;

  /// No description provided for @castCodeInvalid.
  ///
  /// In en, this message translates to:
  /// **'A cast code has 6 digits.'**
  String get castCodeInvalid;

  /// No description provided for @castCodeSemantics.
  ///
  /// In en, this message translates to:
  /// **'Cast code, 6 digits'**
  String get castCodeSemantics;

  /// No description provided for @castStart.
  ///
  /// In en, this message translates to:
  /// **'Start casting'**
  String get castStart;

  /// No description provided for @castPhaseConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {name}…'**
  String castPhaseConnecting(String name);

  /// No description provided for @castPhaseWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to accept…'**
  String castPhaseWaiting(String name);

  /// No description provided for @castPhaseWaitingBody.
  ///
  /// In en, this message translates to:
  /// **'Ask them to tap Allow on their screen.'**
  String get castPhaseWaitingBody;

  /// No description provided for @castPhaseLive.
  ///
  /// In en, this message translates to:
  /// **'Casting to {name}'**
  String castPhaseLive(String name);

  /// No description provided for @castPhaseEnded.
  ///
  /// In en, this message translates to:
  /// **'Cast ended'**
  String get castPhaseEnded;

  /// No description provided for @castEndedLocal.
  ///
  /// In en, this message translates to:
  /// **'You stopped casting.'**
  String get castEndedLocal;

  /// No description provided for @castEndedRemote.
  ///
  /// In en, this message translates to:
  /// **'The other device stopped the cast.'**
  String get castEndedRemote;

  /// No description provided for @castEndedBroadcast.
  ///
  /// In en, this message translates to:
  /// **'The screen broadcast ended.'**
  String get castEndedBroadcast;

  /// No description provided for @castEndedOther.
  ///
  /// In en, this message translates to:
  /// **'The connection to the other device ended.'**
  String get castEndedOther;

  /// No description provided for @nearbySasTitle.
  ///
  /// In en, this message translates to:
  /// **'Security code'**
  String get nearbySasTitle;

  /// No description provided for @nearbySasSenderHint.
  ///
  /// In en, this message translates to:
  /// **'Ask {name} to check that its screen shows the same code before it allows.'**
  String nearbySasSenderHint(String name);

  /// No description provided for @nearbySasReceiverHint.
  ///
  /// In en, this message translates to:
  /// **'Check that {name}\'s screen shows the same code. If it differs, decline.'**
  String nearbySasReceiverHint(String name);

  /// No description provided for @castEndedReplaced.
  ///
  /// In en, this message translates to:
  /// **'The other device started receiving a cast from another device, so this cast has ended.'**
  String get castEndedReplaced;

  /// No description provided for @castErrorReplacedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other device switched to another cast'**
  String get castErrorReplacedTitle;

  /// No description provided for @castErrorReplacedBody.
  ///
  /// In en, this message translates to:
  /// **'It accepted a cast from another device while yours was still connecting. Cast again if you want your screen shown there.'**
  String get castErrorReplacedBody;

  /// No description provided for @castScanWaitingSas.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to accept · code {code}'**
  String castScanWaitingSas(String name, String code);

  /// No description provided for @castSendingTitle.
  ///
  /// In en, this message translates to:
  /// **'Casting now'**
  String get castSendingTitle;

  /// No description provided for @castSendingScreen.
  ///
  /// In en, this message translates to:
  /// **'Their screen: {width} × {height}, {rate} Hz'**
  String castSendingScreen(int width, int height, int rate);

  /// No description provided for @castStopShort.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get castStopShort;

  /// No description provided for @castStopAll.
  ///
  /// In en, this message translates to:
  /// **'Stop all'**
  String get castStopAll;

  /// No description provided for @castDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get castDismiss;

  /// No description provided for @castRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get castRetry;

  /// No description provided for @castChangeCode.
  ///
  /// In en, this message translates to:
  /// **'Enter the code again'**
  String get castChangeCode;

  /// No description provided for @castErrorCodeWrongTitle.
  ///
  /// In en, this message translates to:
  /// **'That cast code is wrong'**
  String get castErrorCodeWrongTitle;

  /// No description provided for @castErrorCodeWrongBody.
  ///
  /// In en, this message translates to:
  /// **'Check the 6 digits on the other screen and try again. After 5 wrong tries the other device switches to a new code.'**
  String get castErrorCodeWrongBody;

  /// No description provided for @castErrorCodeExpiredTitle.
  ///
  /// In en, this message translates to:
  /// **'The cast code has expired'**
  String get castErrorCodeExpiredTitle;

  /// No description provided for @castErrorCodeExpiredBody.
  ///
  /// In en, this message translates to:
  /// **'The code was used or has been replaced. Look at the code on the other screen now and try again.'**
  String get castErrorCodeExpiredBody;

  /// No description provided for @castErrorRejectedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other side declined the cast'**
  String get castErrorRejectedTitle;

  /// No description provided for @castErrorRejectedBody.
  ///
  /// In en, this message translates to:
  /// **'They tapped Decline, or didn\'t answer in time. Talk to them first, then try again.'**
  String get castErrorRejectedBody;

  /// No description provided for @castErrorBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'The other device is busy'**
  String get castErrorBusyTitle;

  /// No description provided for @castErrorBusyBody.
  ///
  /// In en, this message translates to:
  /// **'It is answering another request or receiving another cast. Try again in a moment.'**
  String get castErrorBusyBody;

  /// No description provided for @castErrorReceiveDisabledTitle.
  ///
  /// In en, this message translates to:
  /// **'The other device hasn\'t enabled receiving casts'**
  String get castErrorReceiveDisabledTitle;

  /// No description provided for @castErrorReceiveDisabledBody.
  ///
  /// In en, this message translates to:
  /// **'Turn on Receive casts on the other device, then try again.'**
  String get castErrorReceiveDisabledBody;

  /// No description provided for @castErrorUnsupportedTitle.
  ///
  /// In en, this message translates to:
  /// **'Casting isn\'t supported here'**
  String get castErrorUnsupportedTitle;

  /// No description provided for @castErrorUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'The other device is on a version that can\'t receive casts, or this device has no screen encoder it can use. Update both devices to the latest version.'**
  String get castErrorUnsupportedBody;

  /// No description provided for @castErrorPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Casting is turned off by policy'**
  String get castErrorPolicyTitle;

  /// No description provided for @castErrorPolicyBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator has turned off sending or receiving casts. Contact your administrator.'**
  String get castErrorPolicyBody;

  /// No description provided for @castErrorUnreachableTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the other device'**
  String get castErrorUnreachableTitle;

  /// No description provided for @castErrorUnreachableBody.
  ///
  /// In en, this message translates to:
  /// **'Make sure it is online, on the same network or able to reach the server, and that no firewall blocks it.'**
  String get castErrorUnreachableBody;

  /// No description provided for @nearAppClosedTitle.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk isn\'t open on the other computer'**
  String get nearAppClosedTitle;

  /// No description provided for @nearAppClosedBody.
  ///
  /// In en, this message translates to:
  /// **'The computer is on, but the KubeDesk app on it is closed. Open KubeDesk there and try again.'**
  String get nearAppClosedBody;

  /// No description provided for @castErrorUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t start the cast'**
  String get castErrorUnknownTitle;

  /// No description provided for @castErrorUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong while connecting. Try again.'**
  String get castErrorUnknownBody;

  /// No description provided for @castReceiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Receive casts'**
  String get castReceiveTitle;

  /// No description provided for @castReceiveBody.
  ///
  /// In en, this message translates to:
  /// **'While on, devices nearby can show their screen on this one.'**
  String get castReceiveBody;

  /// No description provided for @castReceiveOffNote.
  ///
  /// In en, this message translates to:
  /// **'While it is off, this device doesn\'t appear in other devices\' cast lists.'**
  String get castReceiveOffNote;

  /// No description provided for @castCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Cast code'**
  String get castCodeLabel;

  /// No description provided for @castCodeHow.
  ///
  /// In en, this message translates to:
  /// **'Ask the sender to type this code under Cast, or to scan the QR code with a phone. A code works once and changes after it is used.'**
  String get castCodeHow;

  /// No description provided for @castCodeFresh.
  ///
  /// In en, this message translates to:
  /// **'New code'**
  String get castCodeFresh;

  /// No description provided for @castCodeCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy code'**
  String get castCodeCopy;

  /// No description provided for @castCodeCopied.
  ///
  /// In en, this message translates to:
  /// **'Code copied'**
  String get castCodeCopied;

  /// No description provided for @castQrLabel.
  ///
  /// In en, this message translates to:
  /// **'QR code with the cast code'**
  String get castQrLabel;

  /// No description provided for @castTrustedTitle.
  ///
  /// In en, this message translates to:
  /// **'Trusted devices cast directly'**
  String get castTrustedTitle;

  /// No description provided for @castTrustedBody.
  ///
  /// In en, this message translates to:
  /// **'Devices on your account and devices you allowed before can cast here without a code or a confirmation. Off by default.'**
  String get castTrustedBody;

  /// No description provided for @castReceivingNow.
  ///
  /// In en, this message translates to:
  /// **'Receiving {name}'**
  String castReceivingNow(String name);

  /// No description provided for @castReceivingShow.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get castReceivingShow;

  /// No description provided for @castStopReceiving.
  ///
  /// In en, this message translates to:
  /// **'Stop receiving'**
  String get castStopReceiving;

  /// No description provided for @castOfferHeadline.
  ///
  /// In en, this message translates to:
  /// **'{name} wants to cast to this device'**
  String castOfferHeadline(String name);

  /// No description provided for @castOfferSource.
  ///
  /// In en, this message translates to:
  /// **'Showing'**
  String get castOfferSource;

  /// No description provided for @castOfferSound.
  ///
  /// In en, this message translates to:
  /// **'Sound'**
  String get castOfferSound;

  /// No description provided for @castOfferSoundOn.
  ///
  /// In en, this message translates to:
  /// **'Plays on this device'**
  String get castOfferSoundOn;

  /// No description provided for @castOfferSoundOff.
  ///
  /// In en, this message translates to:
  /// **'No sound'**
  String get castOfferSoundOff;

  /// No description provided for @castOfferControl.
  ///
  /// In en, this message translates to:
  /// **'Control'**
  String get castOfferControl;

  /// No description provided for @castOfferControlOn.
  ///
  /// In en, this message translates to:
  /// **'The sender lets you operate the picture with your keyboard and mouse.'**
  String get castOfferControlOn;

  /// No description provided for @castOfferControlOff.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get castOfferControlOff;

  /// No description provided for @castOfferReplaces.
  ///
  /// In en, this message translates to:
  /// **'Allowing ends the cast you are receiving now.'**
  String get castOfferReplaces;

  /// No description provided for @castOfferFirstContact.
  ///
  /// In en, this message translates to:
  /// **'This device has never cast to you before. Allow it only if you know who it is.'**
  String get castOfferFirstContact;

  /// No description provided for @castOfferAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow cast'**
  String get castOfferAllow;

  /// No description provided for @castViewerCanControl.
  ///
  /// In en, this message translates to:
  /// **'You can operate this screen'**
  String get castViewerCanControl;

  /// No description provided for @castViewerViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get castViewerViewOnly;

  /// No description provided for @castViewerWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the picture…'**
  String get castViewerWaiting;

  /// No description provided for @castViewerEnded.
  ///
  /// In en, this message translates to:
  /// **'The cast has ended'**
  String get castViewerEnded;

  /// No description provided for @castBarOne.
  ///
  /// In en, this message translates to:
  /// **'Casting to {name}'**
  String castBarOne(String name);

  /// No description provided for @castBarMany.
  ///
  /// In en, this message translates to:
  /// **'Casting to {name} and {others, plural, =1{1 other device} other{{others} other devices}}'**
  String castBarMany(String name, int total, int others);

  /// No description provided for @nearbyEntrySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Cast, second screen, keyboard and mouse'**
  String get nearbyEntrySubtitle;

  /// No description provided for @nearbyStatusCasting.
  ///
  /// In en, this message translates to:
  /// **'Casting'**
  String get nearbyStatusCasting;

  /// No description provided for @nearbyStatusReceiving.
  ///
  /// In en, this message translates to:
  /// **'Receiving on'**
  String get nearbyStatusReceiving;

  /// No description provided for @castScan.
  ///
  /// In en, this message translates to:
  /// **'Scan to cast'**
  String get castScan;

  /// No description provided for @scanTitleCast.
  ///
  /// In en, this message translates to:
  /// **'Scan to cast'**
  String get scanTitleCast;

  /// No description provided for @scanHintCast.
  ///
  /// In en, this message translates to:
  /// **'Scan the code under “Receive casts” on the other device'**
  String get scanHintCast;

  /// No description provided for @castDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get castDone;

  /// No description provided for @castCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get castCancel;

  /// No description provided for @castBarStopSemantics.
  ///
  /// In en, this message translates to:
  /// **'Stop casting to {name}'**
  String castBarStopSemantics(String name);

  /// No description provided for @castBarOpenSemantics.
  ///
  /// In en, this message translates to:
  /// **'Open Nearby devices'**
  String get castBarOpenSemantics;

  /// No description provided for @castTargetsError.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t look for devices'**
  String get castTargetsError;

  /// No description provided for @castScanConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get castScanConnecting;

  /// No description provided for @castScanAgain.
  ///
  /// In en, this message translates to:
  /// **'Scan again'**
  String get castScanAgain;

  /// No description provided for @scanNoticeNeedCast.
  ///
  /// In en, this message translates to:
  /// **'This isn\'t a cast code. Scan the code under “Receive casts” on the other device.'**
  String get scanNoticeNeedCast;

  /// No description provided for @castScanBody.
  ///
  /// In en, this message translates to:
  /// **'Scan the QR code shown under “Receive casts” on the other device.'**
  String get castScanBody;

  /// No description provided for @castReceiveSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Receive from another device'**
  String get castReceiveSectionTitle;

  /// No description provided for @castViewerCanControlShort.
  ///
  /// In en, this message translates to:
  /// **'Can operate'**
  String get castViewerCanControlShort;

  /// No description provided for @castPhaseBroadcast.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the broadcast to start…'**
  String get castPhaseBroadcast;

  /// No description provided for @castPhaseBroadcastBody.
  ///
  /// In en, this message translates to:
  /// **'Tap Start Broadcast to begin. You can stop it any time from Control Center.'**
  String get castPhaseBroadcastBody;

  /// No description provided for @castBarBroadcast.
  ///
  /// In en, this message translates to:
  /// **'Waiting to start the broadcast · {name}'**
  String castBarBroadcast(String name);

  /// No description provided for @castBarBroadcastSemantics.
  ///
  /// In en, this message translates to:
  /// **'Start the broadcast to {name}'**
  String castBarBroadcastSemantics(String name);

  /// No description provided for @castViewerStopTitle.
  ///
  /// In en, this message translates to:
  /// **'Stop receiving this cast?'**
  String get castViewerStopTitle;

  /// No description provided for @castViewerStopBody.
  ///
  /// In en, this message translates to:
  /// **'The cast ends and the sender\'s screen is no longer shown here.'**
  String get castViewerStopBody;

  /// No description provided for @castViewerStopConfirm.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get castViewerStopConfirm;

  /// No description provided for @castViewerKeepWatching.
  ///
  /// In en, this message translates to:
  /// **'Keep watching'**
  String get castViewerKeepWatching;

  /// No description provided for @nearbyKvmOnlyDesktop.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse sharing is only available on Windows and Mac computers. Open Nearby devices on a computer to set it up.'**
  String get nearbyKvmOnlyDesktop;

  /// No description provided for @nearbyKvmOnlyDesktopTitle.
  ///
  /// In en, this message translates to:
  /// **'Desktop only'**
  String get nearbyKvmOnlyDesktopTitle;

  /// No description provided for @castBroadcastPickerSemantics.
  ///
  /// In en, this message translates to:
  /// **'System broadcast button'**
  String get castBroadcastPickerSemantics;

  /// No description provided for @nearbyStatusBroadcast.
  ///
  /// In en, this message translates to:
  /// **'Waiting'**
  String get nearbyStatusBroadcast;

  /// No description provided for @serverSetupAddressLabel.
  ///
  /// In en, this message translates to:
  /// **'Server address'**
  String get serverSetupAddressLabel;

  /// No description provided for @serverSetupAddressHint.
  ///
  /// In en, this message translates to:
  /// **'example.com'**
  String get serverSetupAddressHint;

  /// No description provided for @serverSetupAddressHelp.
  ///
  /// In en, this message translates to:
  /// **'A domain name or an http(s) address. Nothing else needs to be filled in.'**
  String get serverSetupAddressHelp;

  /// No description provided for @serverSetupCheck.
  ///
  /// In en, this message translates to:
  /// **'Check server'**
  String get serverSetupCheck;

  /// No description provided for @serverSetupChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get serverSetupChecking;

  /// No description provided for @serverSetupVerifyBody.
  ///
  /// In en, this message translates to:
  /// **'Compare this fingerprint with the one published by the server\'s owner. If they match, you are talking to the right server.'**
  String get serverSetupVerifyBody;

  /// No description provided for @serverSetupServerName.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get serverSetupServerName;

  /// No description provided for @serverSetupAddress.
  ///
  /// In en, this message translates to:
  /// **'Address'**
  String get serverSetupAddress;

  /// No description provided for @serverSetupFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint'**
  String get serverSetupFingerprint;

  /// No description provided for @serverSetupCopyFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Copy fingerprint'**
  String get serverSetupCopyFingerprint;

  /// No description provided for @serverSetupHttpTitle.
  ///
  /// In en, this message translates to:
  /// **'This address uses plain http'**
  String get serverSetupHttpTitle;

  /// No description provided for @serverSetupHttpBody.
  ///
  /// In en, this message translates to:
  /// **'The connection is not encrypted, so the fingerprint cannot be authenticated by the transport. Verify it through another trusted channel before you continue.'**
  String get serverSetupHttpBody;

  /// No description provided for @serverSetupHttpConfirm.
  ///
  /// In en, this message translates to:
  /// **'I compared this fingerprint through a trusted channel'**
  String get serverSetupHttpConfirm;

  /// No description provided for @serverSetupAlreadyTrusted.
  ///
  /// In en, this message translates to:
  /// **'This server is already trusted. Its fingerprint matches the one you confirmed before.'**
  String get serverSetupAlreadyTrusted;

  /// No description provided for @serverSetupSelfSignedTitle.
  ///
  /// In en, this message translates to:
  /// **'This server uses a self-signed certificate'**
  String get serverSetupSelfSignedTitle;

  /// No description provided for @serverSetupSelfSignedBody.
  ///
  /// In en, this message translates to:
  /// **'Its identity is vouched for by the fingerprint above. Ask the server\'s administrator to confirm that fingerprint first. If it matches, choose Trust and continue.'**
  String get serverSetupSelfSignedBody;

  /// No description provided for @serverSetupSelfSignedTrusted.
  ///
  /// In en, this message translates to:
  /// **'Self-signed · fingerprint confirmed'**
  String get serverSetupSelfSignedTrusted;

  /// No description provided for @serverSetupTrust.
  ///
  /// In en, this message translates to:
  /// **'Trust and continue'**
  String get serverSetupTrust;

  /// No description provided for @serverSetupContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get serverSetupContinue;

  /// No description provided for @serverSetupSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get serverSetupSaving;

  /// No description provided for @serverSetupErrorNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Cannot reach the server'**
  String get serverSetupErrorNetworkTitle;

  /// No description provided for @serverSetupErrorNetworkBody.
  ///
  /// In en, this message translates to:
  /// **'The server did not answer. Check the address for typos and make sure this device is online. If the server only offers plain http, type the address with http:// in front.'**
  String get serverSetupErrorNetworkBody;

  /// No description provided for @serverSetupErrorKeyTitle.
  ///
  /// In en, this message translates to:
  /// **'The server key does not match'**
  String get serverSetupErrorKeyTitle;

  /// No description provided for @serverSetupErrorKeyBody.
  ///
  /// In en, this message translates to:
  /// **'This server presents a different key than the one pinned for it. The key was either replaced on purpose or someone is intercepting the connection. Do not continue; ask the server\'s owner for the current fingerprint.'**
  String get serverSetupErrorKeyBody;

  /// No description provided for @serverSetupErrorGenericTitle.
  ///
  /// In en, this message translates to:
  /// **'The server check failed'**
  String get serverSetupErrorGenericTitle;

  /// No description provided for @serverSetupErrorGenericBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong (code: {code}). Try again in a moment.'**
  String serverSetupErrorGenericBody(String code);

  /// No description provided for @onboardingWelcome.
  ///
  /// In en, this message translates to:
  /// **'Welcome to {product}'**
  String onboardingWelcome(String product);

  /// No description provided for @onboardingWelcomeBody.
  ///
  /// In en, this message translates to:
  /// **'Point the app at your server and you are ready to connect. It takes about a minute.'**
  String get onboardingWelcomeBody;

  /// No description provided for @onboardingStepServer.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get onboardingStepServer;

  /// No description provided for @onboardingStepVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify'**
  String get onboardingStepVerify;

  /// No description provided for @onboardingStepSemantics.
  ///
  /// In en, this message translates to:
  /// **'Step {current} of {total}: {name}'**
  String onboardingStepSemantics(int current, int total, String name);

  /// No description provided for @onboardingLater.
  ///
  /// In en, this message translates to:
  /// **'Set up later'**
  String get onboardingLater;

  /// No description provided for @serverSetupBack.
  ///
  /// In en, this message translates to:
  /// **'Use another address'**
  String get serverSetupBack;

  /// Privacy line under the server address field.
  ///
  /// In en, this message translates to:
  /// **'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. You can enter your own server instead.'**
  String get serverSetupPrivacy;

  /// Where to read the privacy notice; the address is shown as text that can be copied.
  ///
  /// In en, this message translates to:
  /// **'Privacy notice: {url}'**
  String privacyNoticeAt(String url);

  /// Address of the privacy page in the language of the app.
  ///
  /// In en, this message translates to:
  /// **'https://desk.usekube.com/en/privacy/'**
  String get privacyPageUrl;

  /// No description provided for @powerCountChanged.
  ///
  /// In en, this message translates to:
  /// **'The number of people connected changed. Please confirm again'**
  String get powerCountChanged;

  /// Title of the page that lists the apps of the other computer, and the toolbar button that opens it
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get remoteAppsTitle;

  /// Entry in the menu of a device: connect and pick an app to use on the phone
  ///
  /// In en, this message translates to:
  /// **'Open app'**
  String get remoteAppsOpen;

  /// No description provided for @remoteAppsSearch.
  ///
  /// In en, this message translates to:
  /// **'Search apps'**
  String get remoteAppsSearch;

  /// No description provided for @remoteAppsCurrent.
  ///
  /// In en, this message translates to:
  /// **'On this phone'**
  String get remoteAppsCurrent;

  /// No description provided for @remoteAppsRecent.
  ///
  /// In en, this message translates to:
  /// **'Recently used'**
  String get remoteAppsRecent;

  /// No description provided for @remoteAppsRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get remoteAppsRunning;

  /// No description provided for @remoteAppsOthers.
  ///
  /// In en, this message translates to:
  /// **'Other apps'**
  String get remoteAppsOthers;

  /// No description provided for @remoteAppsNotLaunchable.
  ///
  /// In en, this message translates to:
  /// **'Not running, and cannot be started from here'**
  String get remoteAppsNotLaunchable;

  /// No description provided for @remoteAppsUntitled.
  ///
  /// In en, this message translates to:
  /// **'Untitled window'**
  String get remoteAppsUntitled;

  /// No description provided for @remoteAppsNewWindow.
  ///
  /// In en, this message translates to:
  /// **'New window'**
  String get remoteAppsNewWindow;

  /// No description provided for @remoteAppsDesktop.
  ///
  /// In en, this message translates to:
  /// **'Full desktop'**
  String get remoteAppsDesktop;

  /// No description provided for @remoteAppsDesktopHint.
  ///
  /// In en, this message translates to:
  /// **'The app keeps running on the computer'**
  String get remoteAppsDesktopHint;

  /// No description provided for @remoteAppsQuit.
  ///
  /// In en, this message translates to:
  /// **'Quit {app}'**
  String remoteAppsQuit(String app);

  /// No description provided for @remoteAppsQuitTitle.
  ///
  /// In en, this message translates to:
  /// **'Quit {app}?'**
  String remoteAppsQuitTitle(String app);

  /// No description provided for @remoteAppsQuitBody.
  ///
  /// In en, this message translates to:
  /// **'It closes on the computer. If something is not saved, the app may ask about it on the screen.'**
  String get remoteAppsQuitBody;

  /// No description provided for @remoteAppsQuitConfirm.
  ///
  /// In en, this message translates to:
  /// **'Quit'**
  String get remoteAppsQuitConfirm;

  /// No description provided for @remoteAppsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No apps to open'**
  String get remoteAppsEmpty;

  /// No description provided for @remoteAppsNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No app is called “{query}”'**
  String remoteAppsNoMatch(String query);

  /// No description provided for @remoteAppsFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the app list'**
  String get remoteAppsFailed;

  /// No description provided for @remoteAppsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Apps cannot be opened now'**
  String get remoteAppsUnavailable;

  /// No description provided for @remoteAppsOccupied.
  ///
  /// In en, this message translates to:
  /// **'{name} is using a remote app'**
  String remoteAppsOccupied(String name);

  /// No description provided for @remoteAppsOccupiedUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another connection is using a remote app'**
  String get remoteAppsOccupiedUnknown;

  /// No description provided for @remoteAppsOccupiedHint.
  ///
  /// In en, this message translates to:
  /// **'You can open one here once that is over.'**
  String get remoteAppsOccupiedHint;

  /// No description provided for @remoteAppsOccupiedTakeOver.
  ///
  /// In en, this message translates to:
  /// **'Choose an app to take over and open it here. That disconnects them.'**
  String get remoteAppsOccupiedTakeOver;

  /// No description provided for @remoteAppsTakeOver.
  ///
  /// In en, this message translates to:
  /// **'Take over and open'**
  String get remoteAppsTakeOver;

  /// No description provided for @remoteAppsTakeOverTitle.
  ///
  /// In en, this message translates to:
  /// **'Take over and open {app}?'**
  String remoteAppsTakeOverTitle(String app);

  /// No description provided for @remoteAppsTakeOverBody.
  ///
  /// In en, this message translates to:
  /// **'{name} is disconnected right away and does not reconnect automatically. This computer’s windows and displays go back.'**
  String remoteAppsTakeOverBody(String name);

  /// No description provided for @remoteAppsTakingOver.
  ///
  /// In en, this message translates to:
  /// **'Disconnecting {name}…'**
  String remoteAppsTakingOver(String name);

  /// No description provided for @remoteAppsTakeOverFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not take over from {name}: {reason}'**
  String remoteAppsTakeOverFailed(String name, String reason);

  /// No description provided for @remoteAppOpening.
  ///
  /// In en, this message translates to:
  /// **'Opening {app}…'**
  String remoteAppOpening(String app);

  /// No description provided for @remoteAppOpeningHint.
  ///
  /// In en, this message translates to:
  /// **'The computer is getting its windows ready. This can take a few seconds.'**
  String get remoteAppOpeningHint;

  /// No description provided for @remoteAppUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Single apps cannot be opened: {reason}'**
  String remoteAppUnsupported(String reason);

  /// No description provided for @remoteAppOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'{app} could not be opened: {reason}'**
  String remoteAppOpenFailed(String app, String reason);

  /// No description provided for @remoteAppWindowFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not switch windows: {reason}'**
  String remoteAppWindowFailed(String reason);

  /// No description provided for @remoteAppLeaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not go back to the desktop: {reason}'**
  String remoteAppLeaveFailed(String reason);

  /// No description provided for @remoteAppQuitFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not quit the app: {reason}'**
  String remoteAppQuitFailed(String reason);

  /// No description provided for @remoteAppWhyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the other computer cannot do it yet (it needs macOS 14 or later and the latest KubeDesk)'**
  String get remoteAppWhyUnsupported;

  /// No description provided for @remoteAppWhyDisabled.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not allowed virtual displays (turn on “Allow controllers to use virtual displays” in its Settings › Host security)'**
  String get remoteAppWhyDisabled;

  /// No description provided for @remoteAppWhyViewDenied.
  ///
  /// In en, this message translates to:
  /// **'this connection may not view the other computer\'s screen'**
  String get remoteAppWhyViewDenied;

  /// No description provided for @remoteAppWhyInputDenied.
  ///
  /// In en, this message translates to:
  /// **'this connection may not control the other computer'**
  String get remoteAppWhyInputDenied;

  /// No description provided for @remoteAppWhyScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not given KubeDesk the Screen Recording permission (System Settings › Privacy & Security)'**
  String get remoteAppWhyScreenRecording;

  /// No description provided for @remoteAppWhyAccessibility.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not given KubeDesk the Accessibility permission, so it cannot move the app\'s windows'**
  String get remoteAppWhyAccessibility;

  /// No description provided for @remoteAppWhyOccupied.
  ///
  /// In en, this message translates to:
  /// **'another connection is using a remote app'**
  String get remoteAppWhyOccupied;

  /// No description provided for @remoteAppWhyControl.
  ///
  /// In en, this message translates to:
  /// **'you do not have control, take control first'**
  String get remoteAppWhyControl;

  /// No description provided for @remoteAppWhyAppNotFound.
  ///
  /// In en, this message translates to:
  /// **'the app is no longer on the other computer\'s list'**
  String get remoteAppWhyAppNotFound;

  /// No description provided for @remoteAppWhyLaunch.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not open the app'**
  String get remoteAppWhyLaunch;

  /// No description provided for @remoteAppWhyNoWindow.
  ///
  /// In en, this message translates to:
  /// **'the app did not open a window in time'**
  String get remoteAppWhyNoWindow;

  /// No description provided for @remoteAppWhyWindowGone.
  ///
  /// In en, this message translates to:
  /// **'the window is closed already'**
  String get remoteAppWhyWindowGone;

  /// No description provided for @remoteAppWhyBusy.
  ///
  /// In en, this message translates to:
  /// **'the app\'s windows are in use by another feature of the other computer, or are still being put back; try again in a moment'**
  String get remoteAppWhyBusy;

  /// No description provided for @remoteAppWhyCreation.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not create the screen; KubeDesk may need a restart there'**
  String get remoteAppWhyCreation;

  /// No description provided for @remoteAppWhyMove.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not move the app\'s windows'**
  String get remoteAppWhyMove;

  /// No description provided for @remoteAppWhyCapture.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not capture the app'**
  String get remoteAppWhyCapture;

  /// No description provided for @remoteAppWhyNotActive.
  ///
  /// In en, this message translates to:
  /// **'no remote app is open any more'**
  String get remoteAppWhyNotActive;

  /// No description provided for @remoteAppWhyNotAllowed.
  ///
  /// In en, this message translates to:
  /// **'this connection is not allowed to do that'**
  String get remoteAppWhyNotAllowed;

  /// No description provided for @remoteAppWhyTimeout.
  ///
  /// In en, this message translates to:
  /// **'the other computer did not finish in time, try again'**
  String get remoteAppWhyTimeout;

  /// No description provided for @remoteAppWhyOther.
  ///
  /// In en, this message translates to:
  /// **'something went wrong'**
  String get remoteAppWhyOther;

  /// No description provided for @remoteAppNoticeBlocked.
  ///
  /// In en, this message translates to:
  /// **'That tap was not on this app, so it was not sent'**
  String get remoteAppNoticeBlocked;

  /// No description provided for @remoteAppNoticeBlockedBy.
  ///
  /// In en, this message translates to:
  /// **'That tap landed on “{owner}”, so it was not sent'**
  String remoteAppNoticeBlockedBy(String owner);

  /// No description provided for @remoteAppNoticeForeground.
  ///
  /// In en, this message translates to:
  /// **'“{name}” came to the front on the other computer, so keys cannot reach this app for now'**
  String remoteAppNoticeForeground(String name);

  /// No description provided for @remoteAppNoticeForegroundUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another app came to the front on the other computer, so keys cannot reach this app for now'**
  String get remoteAppNoticeForegroundUnknown;

  /// No description provided for @remoteAppNoticeSystem.
  ///
  /// In en, this message translates to:
  /// **'The other computer shows a “{name}” dialog that cannot be seen here. Go back to the full desktop to see it.'**
  String remoteAppNoticeSystem(String name);

  /// No description provided for @remoteAppNoticeSystemUnknown.
  ///
  /// In en, this message translates to:
  /// **'The other computer shows a system dialog that cannot be seen here. Go back to the full desktop to see it.'**
  String get remoteAppNoticeSystemUnknown;

  /// No description provided for @remoteAppEndedExited.
  ///
  /// In en, this message translates to:
  /// **'{app} has quit on the other computer'**
  String remoteAppEndedExited(String app);

  /// No description provided for @remoteAppEndedTakenOver.
  ///
  /// In en, this message translates to:
  /// **'{name} took over the remote app'**
  String remoteAppEndedTakenOver(String name);

  /// No description provided for @remoteAppEndedTakenOverUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another connection took over the remote app'**
  String get remoteAppEndedTakenOverUnknown;

  /// No description provided for @remoteAppEndedHost.
  ///
  /// In en, this message translates to:
  /// **'The other computer ended the remote app'**
  String get remoteAppEndedHost;

  /// No description provided for @remoteAppEndedDisconnected.
  ///
  /// In en, this message translates to:
  /// **'The connection was interrupted, so the app went back to the computer'**
  String get remoteAppEndedDisconnected;

  /// No description provided for @remoteAppEndedFailed.
  ///
  /// In en, this message translates to:
  /// **'The remote app ended: {reason}'**
  String remoteAppEndedFailed(String reason);

  /// Title of the scanner page when no camera preview is shown.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get scanTitleAny;

  /// No description provided for @scanTitleLogin.
  ///
  /// In en, this message translates to:
  /// **'Scan sign-in code'**
  String get scanTitleLogin;

  /// No description provided for @scanTitleConnect.
  ///
  /// In en, this message translates to:
  /// **'Scan to connect'**
  String get scanTitleConnect;

  /// No description provided for @scanHintAny.
  ///
  /// In en, this message translates to:
  /// **'Scan a KubeDesk QR code'**
  String get scanHintAny;

  /// No description provided for @scanHintLogin.
  ///
  /// In en, this message translates to:
  /// **'Scan the sign-in code on the web console'**
  String get scanHintLogin;

  /// No description provided for @scanHintConnect.
  ///
  /// In en, this message translates to:
  /// **'Scan the code on the device you want to control'**
  String get scanHintConnect;

  /// No description provided for @scanClose.
  ///
  /// In en, this message translates to:
  /// **'Close scanner'**
  String get scanClose;

  /// No description provided for @scanTorchOn.
  ///
  /// In en, this message translates to:
  /// **'Turn on flashlight'**
  String get scanTorchOn;

  /// No description provided for @scanTorchOff.
  ///
  /// In en, this message translates to:
  /// **'Turn off flashlight'**
  String get scanTorchOff;

  /// No description provided for @scanEnterManually.
  ///
  /// In en, this message translates to:
  /// **'Enter code manually'**
  String get scanEnterManually;

  /// No description provided for @scanManualTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter code manually'**
  String get scanManualTitle;

  /// No description provided for @scanManualLabel.
  ///
  /// In en, this message translates to:
  /// **'Code text'**
  String get scanManualLabel;

  /// No description provided for @scanManualHint.
  ///
  /// In en, this message translates to:
  /// **'Paste the text of the code'**
  String get scanManualHint;

  /// No description provided for @scanManualPaste.
  ///
  /// In en, this message translates to:
  /// **'Paste'**
  String get scanManualPaste;

  /// No description provided for @scanResolving.
  ///
  /// In en, this message translates to:
  /// **'Reading code…'**
  String get scanResolving;

  /// No description provided for @scanCameraStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting camera…'**
  String get scanCameraStarting;

  /// No description provided for @scanDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera access is off'**
  String get scanDeniedTitle;

  /// No description provided for @scanDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk uses the camera only to read QR codes. Open the system Settings, find this app, allow Camera, then come back here.'**
  String get scanDeniedBody;

  /// No description provided for @scanDeniedRetry.
  ///
  /// In en, this message translates to:
  /// **'I allowed it, try again'**
  String get scanDeniedRetry;

  /// No description provided for @scanNoCameraTitle.
  ///
  /// In en, this message translates to:
  /// **'No camera available'**
  String get scanNoCameraTitle;

  /// No description provided for @scanNoCameraBody.
  ///
  /// In en, this message translates to:
  /// **'This device has no camera. You can still enter the code by hand.'**
  String get scanNoCameraBody;

  /// No description provided for @scanFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The camera could not start'**
  String get scanFailedTitle;

  /// No description provided for @scanFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Another app may be using it. Close other camera apps and try again.'**
  String get scanFailedBody;

  /// No description provided for @scanNoticeInvalid.
  ///
  /// In en, this message translates to:
  /// **'This is not a KubeDesk code.'**
  String get scanNoticeInvalid;

  /// No description provided for @scanNoticeExpired.
  ///
  /// In en, this message translates to:
  /// **'This code has expired. Show a new one and scan again.'**
  String get scanNoticeExpired;

  /// No description provided for @scanNoticeGeneric.
  ///
  /// In en, this message translates to:
  /// **'Could not read the code ({code}).'**
  String scanNoticeGeneric(String code);

  /// No description provided for @scanNoticeNeedLogin.
  ///
  /// In en, this message translates to:
  /// **'That is a connection code. Scan the sign-in code shown on the web console instead.'**
  String get scanNoticeNeedLogin;

  /// No description provided for @scanNoticeNeedConnect.
  ///
  /// In en, this message translates to:
  /// **'That is a sign-in code. Scan the code shown on the device you want to control instead.'**
  String get scanNoticeNeedConnect;

  /// No description provided for @scanLoginTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to web console'**
  String get scanLoginTitle;

  /// No description provided for @scanLoginBody.
  ///
  /// In en, this message translates to:
  /// **'A web page is asking to sign in with your account. Approve only if you opened it yourself.'**
  String get scanLoginBody;

  /// No description provided for @scanLoginClient.
  ///
  /// In en, this message translates to:
  /// **'Browser'**
  String get scanLoginClient;

  /// No description provided for @scanLoginServer.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get scanLoginServer;

  /// No description provided for @scanLoginAccount.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get scanLoginAccount;

  /// No description provided for @scanLoginExpiresIn.
  ///
  /// In en, this message translates to:
  /// **'Expires in {time}'**
  String scanLoginExpiresIn(String time);

  /// No description provided for @scanLoginExpired.
  ///
  /// In en, this message translates to:
  /// **'This code has expired. Refresh the web page and scan again.'**
  String get scanLoginExpired;

  /// No description provided for @scanLoginNoAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'This phone is not signed in'**
  String get scanLoginNoAccountTitle;

  /// No description provided for @scanLoginNoAccountBody.
  ///
  /// In en, this message translates to:
  /// **'Sign in to an account in this app first, then scan again.'**
  String get scanLoginNoAccountBody;

  /// No description provided for @scanLoginApprove.
  ///
  /// In en, this message translates to:
  /// **'Approve sign-in'**
  String get scanLoginApprove;

  /// No description provided for @scanLoginReject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get scanLoginReject;

  /// No description provided for @scanLoginApproving.
  ///
  /// In en, this message translates to:
  /// **'Signing in…'**
  String get scanLoginApproving;

  /// No description provided for @scanLoginDone.
  ///
  /// In en, this message translates to:
  /// **'Signed in on the web console'**
  String get scanLoginDone;

  /// No description provided for @scanLoginDoneBody.
  ///
  /// In en, this message translates to:
  /// **'You can go back to your browser.'**
  String get scanLoginDoneBody;

  /// No description provided for @scanLoginErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign-in did not go through'**
  String get scanLoginErrorTitle;

  /// No description provided for @scanLoginErrorExpired.
  ///
  /// In en, this message translates to:
  /// **'Code expired, refresh the page and scan again.'**
  String get scanLoginErrorExpired;

  /// No description provided for @scanLoginErrorNotSignedIn.
  ///
  /// In en, this message translates to:
  /// **'This phone is not signed in to an account.'**
  String get scanLoginErrorNotSignedIn;

  /// No description provided for @scanLoginErrorNetwork.
  ///
  /// In en, this message translates to:
  /// **'Network problem. Check the connection and try again.'**
  String get scanLoginErrorNetwork;

  /// No description provided for @scanLoginErrorGeneric.
  ///
  /// In en, this message translates to:
  /// **'Sign-in failed ({code}).'**
  String scanLoginErrorGeneric(String code);

  /// No description provided for @scanConnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect to this device?'**
  String get scanConnectTitle;

  /// No description provided for @scanConnectId.
  ///
  /// In en, this message translates to:
  /// **'ID'**
  String get scanConnectId;

  /// No description provided for @scanConnectOneTime.
  ///
  /// In en, this message translates to:
  /// **'The code includes a one-time password, so you will not be asked for one.'**
  String get scanConnectOneTime;

  /// No description provided for @scanConnectNoCode.
  ///
  /// In en, this message translates to:
  /// **'The code has no password. You may be asked for one.'**
  String get scanConnectNoCode;

  /// No description provided for @scanConnectServerTitle.
  ///
  /// In en, this message translates to:
  /// **'Different server'**
  String get scanConnectServerTitle;

  /// No description provided for @scanConnectServerBody.
  ///
  /// In en, this message translates to:
  /// **'This device is registered on {server}, which is not the server set up in this app. The connection may fail.'**
  String scanConnectServerBody(String server);

  /// No description provided for @scanConnectButton.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get scanConnectButton;

  /// No description provided for @scanAdminTitle.
  ///
  /// In en, this message translates to:
  /// **'Approve admin sign-in'**
  String get scanAdminTitle;

  /// No description provided for @scanAdminWarnTitle.
  ///
  /// In en, this message translates to:
  /// **'If you approve, this browser can manage the whole server for 30 minutes.'**
  String get scanAdminWarnTitle;

  /// No description provided for @scanAdminWarnBody.
  ///
  /// In en, this message translates to:
  /// **'Approve only if you started this sign-in yourself, from the browser described below.'**
  String get scanAdminWarnBody;

  /// No description provided for @scanAdminIp.
  ///
  /// In en, this message translates to:
  /// **'IP address'**
  String get scanAdminIp;

  /// No description provided for @scanAdminUnknown.
  ///
  /// In en, this message translates to:
  /// **'Not provided'**
  String get scanAdminUnknown;

  /// No description provided for @scanAdminApprove.
  ///
  /// In en, this message translates to:
  /// **'Approve'**
  String get scanAdminApprove;

  /// No description provided for @scanAdminConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Approve admin sign-in?'**
  String get scanAdminConfirmTitle;

  /// No description provided for @scanAdminConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'The browser at {ip} will be able to manage the whole server for 30 minutes.'**
  String scanAdminConfirmBody(String ip);

  /// No description provided for @scanAdminConfirmBodyNoIp.
  ///
  /// In en, this message translates to:
  /// **'This browser will be able to manage the whole server for 30 minutes.'**
  String get scanAdminConfirmBodyNoIp;

  /// No description provided for @scanAdminDone.
  ///
  /// In en, this message translates to:
  /// **'Admin sign-in approved'**
  String get scanAdminDone;

  /// No description provided for @scanAdminDoneBody.
  ///
  /// In en, this message translates to:
  /// **'The browser can manage the server for 30 minutes. You can go back to it now.'**
  String get scanAdminDoneBody;

  /// No description provided for @scanAdminNeedTwoStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Approving from outside your network needs two-step verification'**
  String get scanAdminNeedTwoStepTitle;

  /// No description provided for @scanAdminNeedTwoStepBody.
  ///
  /// In en, this message translates to:
  /// **'Turn it on, then sign out and sign in again with your password and a code.'**
  String get scanAdminNeedTwoStepBody;

  /// No description provided for @scanAdminNeedTwoStepOr.
  ///
  /// In en, this message translates to:
  /// **'You can also sign in to the app on your home or office network.'**
  String get scanAdminNeedTwoStepOr;

  /// No description provided for @scanAdminNeedTwoStepAction.
  ///
  /// In en, this message translates to:
  /// **'Turn on two-step verification'**
  String get scanAdminNeedTwoStepAction;

  /// No description provided for @scanAdminNeedCodeTitle.
  ///
  /// In en, this message translates to:
  /// **'This sign-in did not use a code'**
  String get scanAdminNeedCodeTitle;

  /// No description provided for @scanAdminNeedCodeBody.
  ///
  /// In en, this message translates to:
  /// **'Sign out, sign in again with your password and a code, then scan again.'**
  String get scanAdminNeedCodeBody;

  /// No description provided for @scanAdminNeedCodeAction.
  ///
  /// In en, this message translates to:
  /// **'Sign out and sign in again'**
  String get scanAdminNeedCodeAction;

  /// No description provided for @scanAdminNotAdminTitle.
  ///
  /// In en, this message translates to:
  /// **'This account is not an administrator'**
  String get scanAdminNotAdminTitle;

  /// No description provided for @scanAdminNotAdminBody.
  ///
  /// In en, this message translates to:
  /// **'Sign in to an administrator account on your home or office network first, then scan again to approve.'**
  String get scanAdminNotAdminBody;

  /// No description provided for @secondDisplayTitle.
  ///
  /// In en, this message translates to:
  /// **'Be the second screen of a computer'**
  String get secondDisplayTitle;

  /// No description provided for @secondDisplayBody.
  ///
  /// In en, this message translates to:
  /// **'Connect to a computer and show an extra screen of it on this device.'**
  String get secondDisplayBody;

  /// No description provided for @secondDisplayAction.
  ///
  /// In en, this message translates to:
  /// **'Connect to a computer…'**
  String get secondDisplayAction;

  /// No description provided for @secondNeedsHostTitle.
  ///
  /// In en, this message translates to:
  /// **'This device can only be a second screen'**
  String get secondNeedsHostTitle;

  /// No description provided for @secondSessionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screens now'**
  String get secondSessionsTitle;

  /// No description provided for @secondSessionDisplay.
  ///
  /// In en, this message translates to:
  /// **'This device is a second screen of {name}'**
  String secondSessionDisplay(String name);

  /// No description provided for @secondSessionSideRate.
  ///
  /// In en, this message translates to:
  /// **'{side} · {width} × {height} · {rate} Hz'**
  String secondSessionSideRate(String side, int width, int height, int rate);

  /// No description provided for @secondSessionSide.
  ///
  /// In en, this message translates to:
  /// **'{side} · {width} × {height}'**
  String secondSessionSide(String side, int width, int height);

  /// No description provided for @secondPhaseConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get secondPhaseConnecting;

  /// No description provided for @secondPhaseWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the other side to accept'**
  String get secondPhaseWaiting;

  /// No description provided for @secondPhaseLive.
  ///
  /// In en, this message translates to:
  /// **'In use'**
  String get secondPhaseLive;

  /// No description provided for @secondPhaseReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get secondPhaseReconnecting;

  /// No description provided for @secondPhaseEnded.
  ///
  /// In en, this message translates to:
  /// **'Ended'**
  String get secondPhaseEnded;

  /// No description provided for @secondStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get secondStop;

  /// No description provided for @secondEndedLocal.
  ///
  /// In en, this message translates to:
  /// **'You stopped the second screen.'**
  String get secondEndedLocal;

  /// No description provided for @secondEndedRemote.
  ///
  /// In en, this message translates to:
  /// **'The other device ended the second screen.'**
  String get secondEndedRemote;

  /// No description provided for @secondEndedOther.
  ///
  /// In en, this message translates to:
  /// **'The connection to the other device ended.'**
  String get secondEndedOther;

  /// No description provided for @secondSideLeft.
  ///
  /// In en, this message translates to:
  /// **'Left'**
  String get secondSideLeft;

  /// No description provided for @secondSideRight.
  ///
  /// In en, this message translates to:
  /// **'Right'**
  String get secondSideRight;

  /// No description provided for @secondSideTop.
  ///
  /// In en, this message translates to:
  /// **'Above'**
  String get secondSideTop;

  /// No description provided for @secondSideBottom.
  ///
  /// In en, this message translates to:
  /// **'Below'**
  String get secondSideBottom;

  /// No description provided for @secondSideMain.
  ///
  /// In en, this message translates to:
  /// **'Main screen'**
  String get secondSideMain;

  /// No description provided for @secondSideDisplayPrompt.
  ///
  /// In en, this message translates to:
  /// **'Choose a direction in the other computer’s display layout'**
  String get secondSideDisplayPrompt;

  /// No description provided for @secondSideHint.
  ///
  /// In en, this message translates to:
  /// **'Other displays in that direction may sit between the main screen and the second screen.'**
  String get secondSideHint;

  /// No description provided for @secondBecomeDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Be the second screen of a computer'**
  String get secondBecomeDialogTitle;

  /// No description provided for @secondBecomeComputer.
  ///
  /// In en, this message translates to:
  /// **'Computer'**
  String get secondBecomeComputer;

  /// No description provided for @secondBecomeIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Device ID or address'**
  String get secondBecomeIdLabel;

  /// No description provided for @secondBecomeNearby.
  ///
  /// In en, this message translates to:
  /// **'Found on this network'**
  String get secondBecomeNearby;

  /// No description provided for @secondBecomeBook.
  ///
  /// In en, this message translates to:
  /// **'Your devices'**
  String get secondBecomeBook;

  /// No description provided for @secondBecomePassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get secondBecomePassword;

  /// No description provided for @secondBecomePasswordHint.
  ///
  /// In en, this message translates to:
  /// **'The password of that computer. Without one, the person there has to tap Allow.'**
  String get secondBecomePasswordHint;

  /// No description provided for @secondBecomeStart.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get secondBecomeStart;

  /// No description provided for @secondBecomeConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {name}…'**
  String secondBecomeConnecting(String name);

  /// No description provided for @secondBecomeWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to accept…'**
  String secondBecomeWaiting(String name);

  /// No description provided for @secondBecomeNoHost.
  ///
  /// In en, this message translates to:
  /// **'Pick a computer or type its ID.'**
  String get secondBecomeNoHost;

  /// No description provided for @secondErrorNoDriverTitle.
  ///
  /// In en, this message translates to:
  /// **'No virtual display driver'**
  String get secondErrorNoDriverTitle;

  /// No description provided for @secondErrorNoDriverBody.
  ///
  /// In en, this message translates to:
  /// **'The computer that would host the screen has no virtual display driver installed.'**
  String get secondErrorNoDriverBody;

  /// No description provided for @secondErrorDisabledTitle.
  ///
  /// In en, this message translates to:
  /// **'Virtual displays are turned off'**
  String get secondErrorDisabledTitle;

  /// No description provided for @secondErrorDisabledBody.
  ///
  /// In en, this message translates to:
  /// **'Turn on “Allow controllers to add virtual displays” in Settings on the computer that hosts the screen.'**
  String get secondErrorDisabledBody;

  /// No description provided for @secondErrorPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screens are turned off by policy'**
  String get secondErrorPolicyTitle;

  /// No description provided for @secondErrorPolicyBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator has turned off second screens. Contact your administrator.'**
  String get secondErrorPolicyBody;

  /// No description provided for @secondErrorBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'Already in use'**
  String get secondErrorBusyTitle;

  /// No description provided for @secondErrorBusyBody.
  ///
  /// In en, this message translates to:
  /// **'That computer or device is busy with another second screen. Try again in a moment.'**
  String get secondErrorBusyBody;

  /// No description provided for @secondErrorDisplayFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add a virtual display'**
  String get secondErrorDisplayFailedTitle;

  /// No description provided for @secondErrorDisplayFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Try again in a moment.'**
  String get secondErrorDisplayFailedBody;

  /// No description provided for @secondErrorRejectedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other side declined'**
  String get secondErrorRejectedTitle;

  /// No description provided for @secondErrorRejectedBody.
  ///
  /// In en, this message translates to:
  /// **'They tapped Decline, or didn\'t answer in time. Talk to them first, then try again.'**
  String get secondErrorRejectedBody;

  /// No description provided for @secondErrorUnsupportedTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screens are not supported here'**
  String get secondErrorUnsupportedTitle;

  /// No description provided for @secondErrorUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'The other device is on a version that can\'t do this, or this system can\'t host a second screen. Update both devices to the latest version.'**
  String get secondErrorUnsupportedBody;

  /// No description provided for @secondErrorUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t set up the second screen'**
  String get secondErrorUnknownTitle;

  /// No description provided for @secondErrorUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong while connecting. Try again.'**
  String get secondErrorUnknownBody;

  /// No description provided for @secondViewerExit.
  ///
  /// In en, this message translates to:
  /// **'Leave'**
  String get secondViewerExit;

  /// No description provided for @secondViewerReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting to {name}…'**
  String secondViewerReconnecting(String name);

  /// No description provided for @secondViewerReconnectingBody.
  ///
  /// In en, this message translates to:
  /// **'The extra screen stays open for a short while. It is closed if the connection does not come back.'**
  String get secondViewerReconnectingBody;

  /// No description provided for @secondViewerEnded.
  ///
  /// In en, this message translates to:
  /// **'The second screen has ended'**
  String get secondViewerEnded;

  /// No description provided for @secondSupportPhoneBody.
  ///
  /// In en, this message translates to:
  /// **'Phones and tablets can only be the second screen of a computer. They can\'t use another device as a second screen.'**
  String get secondSupportPhoneBody;

  /// No description provided for @secondBecomeSearching.
  ///
  /// In en, this message translates to:
  /// **'Looking for computers on this network…'**
  String get secondBecomeSearching;

  /// No description provided for @secondBecomeNoneFound.
  ///
  /// In en, this message translates to:
  /// **'No computer found on this network. Type the ID of one below.'**
  String get secondBecomeNoneFound;

  /// No description provided for @secondBecomeSelected.
  ///
  /// In en, this message translates to:
  /// **'Selected'**
  String get secondBecomeSelected;

  /// No description provided for @secondBecomeCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get secondBecomeCancel;

  /// No description provided for @secondRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get secondRetry;

  /// No description provided for @secondViewerHandle.
  ///
  /// In en, this message translates to:
  /// **'Show the way out of the second screen'**
  String get secondViewerHandle;

  /// No description provided for @secondViewerTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screen of {name}'**
  String secondViewerTitle(String name);

  /// No description provided for @homeServerRetryNow.
  ///
  /// In en, this message translates to:
  /// **'Retry now'**
  String get homeServerRetryNow;

  /// No description provided for @settingsServerReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get settingsServerReconnect;

  /// No description provided for @connectServerUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server'**
  String get connectServerUnavailableTitle;

  /// No description provided for @connectServerUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'The connection to your server is down, so {id} couldn\'t be looked up. The device itself may be fine.'**
  String connectServerUnavailableBody(String id);

  /// No description provided for @connectServerUnavailableHint.
  ///
  /// In en, this message translates to:
  /// **'The app keeps trying to reconnect. Try again in a moment, or check the network and the server address.'**
  String get connectServerUnavailableHint;

  /// No description provided for @accountListStale.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server. Showing the last list.'**
  String get accountListStale;

  /// No description provided for @serverErrorKeyMismatch.
  ///
  /// In en, this message translates to:
  /// **'The server\'s identity doesn\'t match the one this device remembers. The server may have been reinstalled, or someone may be posing as it. Check with your administrator, then trust it again in the server settings.'**
  String get serverErrorKeyMismatch;

  /// No description provided for @serverErrorProtocol.
  ///
  /// In en, this message translates to:
  /// **'The server\'s version isn\'t compatible with this app. Update the app or the server.'**
  String get serverErrorProtocol;

  /// No description provided for @serverErrorRejected.
  ///
  /// In en, this message translates to:
  /// **'The server refused this device. Contact your administrator.'**
  String get serverErrorRejected;

  /// No description provided for @serverErrorInvalidArgument.
  ///
  /// In en, this message translates to:
  /// **'The server address or device ID is invalid. Check the server settings.'**
  String get serverErrorInvalidArgument;

  /// No description provided for @serverErrorInvalidKey.
  ///
  /// In en, this message translates to:
  /// **'The server doesn\'t accept this device\'s identity. Contact your administrator.'**
  String get serverErrorInvalidKey;

  /// No description provided for @serverErrorIdTaken.
  ///
  /// In en, this message translates to:
  /// **'This device\'s ID is already in use. Contact your administrator.'**
  String get serverErrorIdTaken;

  /// No description provided for @serverErrorBlocked.
  ///
  /// In en, this message translates to:
  /// **'This device or its network has been disabled by the server, so it can\'t register. If you have questions, contact the server administrator.'**
  String get serverErrorBlocked;

  /// No description provided for @serverErrorRateLimited.
  ///
  /// In en, this message translates to:
  /// **'The server is limiting registrations from this network for now. Try again later, or contact the server administrator.'**
  String get serverErrorRateLimited;

  /// No description provided for @serverErrorGeneric.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server, and the app has stopped retrying. Check the network and the server settings, then try again.'**
  String get serverErrorGeneric;

  /// No description provided for @sessionQualityAuto.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get sessionQualityAuto;

  /// No description provided for @sessionQualitySpeed.
  ///
  /// In en, this message translates to:
  /// **'Speed first'**
  String get sessionQualitySpeed;

  /// No description provided for @sessionQualityBalanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get sessionQualityBalanced;

  /// No description provided for @sessionQualityQuality.
  ///
  /// In en, this message translates to:
  /// **'Quality first'**
  String get sessionQualityQuality;

  /// No description provided for @sessionKeyboardMapped.
  ///
  /// In en, this message translates to:
  /// **'Mapped keys'**
  String get sessionKeyboardMapped;

  /// No description provided for @sessionKeyboardMappedHint.
  ///
  /// In en, this message translates to:
  /// **'Sends physical keys. Best for shortcuts and games.'**
  String get sessionKeyboardMappedHint;

  /// No description provided for @sessionKeyboardTranslate.
  ///
  /// In en, this message translates to:
  /// **'Translate characters'**
  String get sessionKeyboardTranslate;

  /// No description provided for @sessionKeyboardTranslateHint.
  ///
  /// In en, this message translates to:
  /// **'Sends the characters you type, following your own layout.'**
  String get sessionKeyboardTranslateHint;

  /// No description provided for @sessionClipboardOn.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync is on'**
  String get sessionClipboardOn;

  /// No description provided for @sessionClipboardOff.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync is off'**
  String get sessionClipboardOff;

  /// No description provided for @sessionInfoPeer.
  ///
  /// In en, this message translates to:
  /// **'Remote device'**
  String get sessionInfoPeer;

  /// No description provided for @sessionInfoPath.
  ///
  /// In en, this message translates to:
  /// **'Connection'**
  String get sessionInfoPath;

  /// No description provided for @sessionPathDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get sessionPathDirect;

  /// No description provided for @sessionPathRelayQuic.
  ///
  /// In en, this message translates to:
  /// **'Relay (QUIC)'**
  String get sessionPathRelayQuic;

  /// No description provided for @sessionPathRelayWs.
  ///
  /// In en, this message translates to:
  /// **'Relay (WebSocket)'**
  String get sessionPathRelayWs;

  /// No description provided for @sessionPathLan.
  ///
  /// In en, this message translates to:
  /// **'LAN direct'**
  String get sessionPathLan;

  /// No description provided for @sessionPathInternet.
  ///
  /// In en, this message translates to:
  /// **'Internet direct'**
  String get sessionPathInternet;

  /// No description provided for @sessionPathOverlay.
  ///
  /// In en, this message translates to:
  /// **'Overlay network'**
  String get sessionPathOverlay;

  /// No description provided for @sessionPathHintLan.
  ///
  /// In en, this message translates to:
  /// **'A direct link inside the same local network. Usually the fastest kind.'**
  String get sessionPathHintLan;

  /// No description provided for @sessionPathHintInternet.
  ///
  /// In en, this message translates to:
  /// **'A direct link between the two devices, made by punching through NAT. No server forwards the data.'**
  String get sessionPathHintInternet;

  /// No description provided for @sessionPathHintOverlay.
  ///
  /// In en, this message translates to:
  /// **'Data goes through an overlay network tool, VPN or proxy (such as Tailscale). They may be relaying as well, so this is not always faster than a relay.'**
  String get sessionPathHintOverlay;

  /// No description provided for @sessionPathHintDirect.
  ///
  /// In en, this message translates to:
  /// **'A direct link between the two devices. No server forwards the data.'**
  String get sessionPathHintDirect;

  /// No description provided for @sessionPathHintRelayQuic.
  ///
  /// In en, this message translates to:
  /// **'Data is forwarded by a relay server over QUIC. Used when no direct link works.'**
  String get sessionPathHintRelayQuic;

  /// No description provided for @sessionPathHintRelayWs.
  ///
  /// In en, this message translates to:
  /// **'Data is forwarded by a relay server over WebSocket, for networks that block UDP. Latency is usually higher.'**
  String get sessionPathHintRelayWs;

  /// No description provided for @sessionInfoRtt.
  ///
  /// In en, this message translates to:
  /// **'Latency'**
  String get sessionInfoRtt;

  /// No description provided for @sessionInfoFps.
  ///
  /// In en, this message translates to:
  /// **'Frame rate'**
  String get sessionInfoFps;

  /// No description provided for @sessionInfoBitrate.
  ///
  /// In en, this message translates to:
  /// **'Bitrate'**
  String get sessionInfoBitrate;

  /// No description provided for @sessionInfoTraffic.
  ///
  /// In en, this message translates to:
  /// **'Traffic (approx.)'**
  String get sessionInfoTraffic;

  /// Bytes sent (up arrow) and received (down arrow) in this session, each already formatted with its unit
  ///
  /// In en, this message translates to:
  /// **'↑ {sent}  ↓ {received}'**
  String sessionTrafficValue(String sent, String received);

  /// No description provided for @sessionTrafficHint.
  ///
  /// In en, this message translates to:
  /// **'Data sent (↑) and received (↓) in this session. Counted after encryption, without the overhead of the connection itself, so the figure is approximate.'**
  String get sessionTrafficHint;

  /// Spoken form of the sent and received byte counts of a session
  ///
  /// In en, this message translates to:
  /// **'Sent {sent}, received {received}'**
  String sessionTrafficSpoken(String sent, String received);

  /// No description provided for @sessionInfoCodec.
  ///
  /// In en, this message translates to:
  /// **'Codec'**
  String get sessionInfoCodec;

  /// No description provided for @sessionInfoDecode.
  ///
  /// In en, this message translates to:
  /// **'Decode time'**
  String get sessionInfoDecode;

  /// No description provided for @sessionInfoSas.
  ///
  /// In en, this message translates to:
  /// **'Security code'**
  String get sessionInfoSas;

  /// No description provided for @sessionSasHint.
  ///
  /// In en, this message translates to:
  /// **'Compare this code with the one shown on the other computer. If they differ, someone may be intercepting the connection.'**
  String get sessionSasHint;

  /// No description provided for @sessionUnitMs.
  ///
  /// In en, this message translates to:
  /// **'{value} ms'**
  String sessionUnitMs(int value);

  /// No description provided for @sessionUnitFps.
  ///
  /// In en, this message translates to:
  /// **'{value} fps'**
  String sessionUnitFps(int value);

  /// No description provided for @sessionUnitKbps.
  ///
  /// In en, this message translates to:
  /// **'{value} kbps'**
  String sessionUnitKbps(int value);

  /// No description provided for @sessionUnitDecodeMs.
  ///
  /// In en, this message translates to:
  /// **'{value} ms'**
  String sessionUnitDecodeMs(String value);

  /// No description provided for @sessionWaitingPicture.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the first picture…'**
  String get sessionWaitingPicture;

  /// No description provided for @sessionEndedTitle.
  ///
  /// In en, this message translates to:
  /// **'Session ended'**
  String get sessionEndedTitle;

  /// No description provided for @sessionEndedLocal.
  ///
  /// In en, this message translates to:
  /// **'You disconnected.'**
  String get sessionEndedLocal;

  /// No description provided for @sessionEndedRemote.
  ///
  /// In en, this message translates to:
  /// **'The other side ended the session.'**
  String get sessionEndedRemote;

  /// No description provided for @sessionEndedOffline.
  ///
  /// In en, this message translates to:
  /// **'The device went offline.'**
  String get sessionEndedOffline;

  /// No description provided for @sessionEndedNotFound.
  ///
  /// In en, this message translates to:
  /// **'The device could not be found.'**
  String get sessionEndedNotFound;

  /// No description provided for @sessionEndedWrongPassword.
  ///
  /// In en, this message translates to:
  /// **'The password was rejected.'**
  String get sessionEndedWrongPassword;

  /// No description provided for @sessionEndedRejected.
  ///
  /// In en, this message translates to:
  /// **'The request was declined.'**
  String get sessionEndedRejected;

  /// No description provided for @sessionEndedTimeout.
  ///
  /// In en, this message translates to:
  /// **'The other side did not respond in time.'**
  String get sessionEndedTimeout;

  /// No description provided for @sessionEndedPeerKeyChanged.
  ///
  /// In en, this message translates to:
  /// **'The identity key of the device changed. Reconnect and review the warning.'**
  String get sessionEndedPeerKeyChanged;

  /// No description provided for @sessionEndedServerKeyMismatch.
  ///
  /// In en, this message translates to:
  /// **'The server identity does not match the trusted one.'**
  String get sessionEndedServerKeyMismatch;

  /// No description provided for @sessionEndedRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Try again later.'**
  String get sessionEndedRateLimited;

  /// No description provided for @sessionEndedNetwork.
  ///
  /// In en, this message translates to:
  /// **'The network connection was lost.'**
  String get sessionEndedNetwork;

  /// No description provided for @sessionEndedPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'The other side withdrew your access. Ask them to allow it again, then reconnect.'**
  String get sessionEndedPermissionDenied;

  /// No description provided for @sessionEndedVideoDecode.
  ///
  /// In en, this message translates to:
  /// **'The remote video could not be decoded.'**
  String get sessionEndedVideoDecode;

  /// No description provided for @sessionEndedUnknown.
  ///
  /// In en, this message translates to:
  /// **'The session ended unexpectedly.'**
  String get sessionEndedUnknown;

  /// No description provided for @sessionCtrlAltDelSent.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+Alt+Del sent'**
  String get sessionCtrlAltDelSent;

  /// No description provided for @sessionDisplayItem.
  ///
  /// In en, this message translates to:
  /// **'{name} ({width}×{height})'**
  String sessionDisplayItem(String name, int width, int height);

  /// No description provided for @sessionDisplayPrimary.
  ///
  /// In en, this message translates to:
  /// **'primary'**
  String get sessionDisplayPrimary;

  /// Name of the screen that takes the size of the controller's window, in the list of displays
  ///
  /// In en, this message translates to:
  /// **'Window match display'**
  String get sessionDisplayNameMatch;

  /// Name of a virtual display a controller added, numbered in the order they came
  ///
  /// In en, this message translates to:
  /// **'Virtual display {number}'**
  String sessionDisplayNameVirtual(int number);

  /// Name of a display that the other computer gave no name, numbered from the left
  ///
  /// In en, this message translates to:
  /// **'Display {number}'**
  String sessionDisplayNameUnnamed(int number);

  /// Name of one of several displays that are called the same
  ///
  /// In en, this message translates to:
  /// **'{name} ({number})'**
  String sessionDisplayNumbered(String name, int number);

  /// No description provided for @sessionClipboardSent.
  ///
  /// In en, this message translates to:
  /// **'Last sent: {summary}'**
  String sessionClipboardSent(String summary);

  /// No description provided for @sessionClipboardReceived.
  ///
  /// In en, this message translates to:
  /// **'Last received: {summary}'**
  String sessionClipboardReceived(String summary);

  /// No description provided for @sessionModeTouchpad.
  ///
  /// In en, this message translates to:
  /// **'Touchpad mode'**
  String get sessionModeTouchpad;

  /// No description provided for @sessionModeDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct tap'**
  String get sessionModeDirect;

  /// No description provided for @sessionModeTouchpadHint.
  ///
  /// In en, this message translates to:
  /// **'Slide to move the cursor like on a laptop touchpad, tap to click. Hold still and lift for a right click, or hold and slide to drag. Scroll with the bar on the right.'**
  String get sessionModeTouchpadHint;

  /// No description provided for @sessionModeDirectHint.
  ///
  /// In en, this message translates to:
  /// **'The cursor jumps to where your finger touches. Slide one finger to move the picture. Scroll with the bar on the right.'**
  String get sessionModeDirectHint;

  /// No description provided for @sessionToolbarMode.
  ///
  /// In en, this message translates to:
  /// **'Touch mode: {mode}. Tap to change.'**
  String sessionToolbarMode(String mode);

  /// No description provided for @sessionToolbarKeyboardShow.
  ///
  /// In en, this message translates to:
  /// **'Show keyboard'**
  String get sessionToolbarKeyboardShow;

  /// No description provided for @sessionToolbarKeyboardHide.
  ///
  /// In en, this message translates to:
  /// **'Hide keyboard'**
  String get sessionToolbarKeyboardHide;

  /// No description provided for @sessionToolbarKeys.
  ///
  /// In en, this message translates to:
  /// **'Special keys'**
  String get sessionToolbarKeys;

  /// No description provided for @sessionToolbarKeysHide.
  ///
  /// In en, this message translates to:
  /// **'Hide special keys'**
  String get sessionToolbarKeysHide;

  /// No description provided for @sessionToolbarMore.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get sessionToolbarMore;

  /// No description provided for @sessionToolbarCollapse.
  ///
  /// In en, this message translates to:
  /// **'Hide toolbar'**
  String get sessionToolbarCollapse;

  /// No description provided for @sessionToolbarExpand.
  ///
  /// In en, this message translates to:
  /// **'Show toolbar'**
  String get sessionToolbarExpand;

  /// No description provided for @sessionToolbarZoomReset.
  ///
  /// In en, this message translates to:
  /// **'Fit to screen'**
  String get sessionToolbarZoomReset;

  /// No description provided for @sessionKeysMore.
  ///
  /// In en, this message translates to:
  /// **'More keys'**
  String get sessionKeysMore;

  /// No description provided for @sessionKeysLess.
  ///
  /// In en, this message translates to:
  /// **'Fewer keys'**
  String get sessionKeysLess;

  /// No description provided for @sessionKeysModifierHint.
  ///
  /// In en, this message translates to:
  /// **'Tap a modifier for the next key only. Press and hold to keep it down.'**
  String get sessionKeysModifierHint;

  /// No description provided for @sessionKeyOnce.
  ///
  /// In en, this message translates to:
  /// **'on for the next key'**
  String get sessionKeyOnce;

  /// No description provided for @sessionKeyLocked.
  ///
  /// In en, this message translates to:
  /// **'held down'**
  String get sessionKeyLocked;

  /// No description provided for @sessionMoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Session options'**
  String get sessionMoreTitle;

  /// No description provided for @sessionMoreSectionPicture.
  ///
  /// In en, this message translates to:
  /// **'Picture'**
  String get sessionMoreSectionPicture;

  /// No description provided for @sessionMoreSectionInput.
  ///
  /// In en, this message translates to:
  /// **'Input'**
  String get sessionMoreSectionInput;

  /// No description provided for @sessionMoreSectionTools.
  ///
  /// In en, this message translates to:
  /// **'Tools'**
  String get sessionMoreSectionTools;

  /// No description provided for @sessionMoreDisplays.
  ///
  /// In en, this message translates to:
  /// **'Display'**
  String get sessionMoreDisplays;

  /// No description provided for @sessionMoreQuality.
  ///
  /// In en, this message translates to:
  /// **'Picture quality'**
  String get sessionMoreQuality;

  /// No description provided for @sessionMoreViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get sessionMoreViewOnly;

  /// No description provided for @sessionMoreViewOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Block touch and keyboard input.'**
  String get sessionMoreViewOnlyHint;

  /// No description provided for @sessionMoreKeyboardMode.
  ///
  /// In en, this message translates to:
  /// **'Keyboard mode'**
  String get sessionMoreKeyboardMode;

  /// No description provided for @sessionMoreClipboard.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync'**
  String get sessionMoreClipboard;

  /// No description provided for @sessionMoreFiles.
  ///
  /// In en, this message translates to:
  /// **'File transfer'**
  String get sessionMoreFiles;

  /// No description provided for @sessionMoreChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get sessionMoreChat;

  /// No description provided for @sessionMoreZoom.
  ///
  /// In en, this message translates to:
  /// **'Zoom {percent}%'**
  String sessionMoreZoom(int percent);

  /// No description provided for @sessionMoreFit.
  ///
  /// In en, this message translates to:
  /// **'Fit to screen'**
  String get sessionMoreFit;

  /// No description provided for @sessionMoreActual.
  ///
  /// In en, this message translates to:
  /// **'Actual size'**
  String get sessionMoreActual;

  /// No description provided for @sessionMoreSpeed.
  ///
  /// In en, this message translates to:
  /// **'Cursor speed'**
  String get sessionMoreSpeed;

  /// No description provided for @sessionMoreNatural.
  ///
  /// In en, this message translates to:
  /// **'Natural scrolling'**
  String get sessionMoreNatural;

  /// No description provided for @sessionMoreNaturalHint.
  ///
  /// In en, this message translates to:
  /// **'In direct tap mode, two fingers scroll the content the way they move.'**
  String get sessionMoreNaturalHint;

  /// No description provided for @sessionMoreHelp.
  ///
  /// In en, this message translates to:
  /// **'Touch gestures'**
  String get sessionMoreHelp;

  /// No description provided for @sessionMoreInfo.
  ///
  /// In en, this message translates to:
  /// **'Connection details'**
  String get sessionMoreInfo;

  /// No description provided for @sessionMoreCtrlAltDel.
  ///
  /// In en, this message translates to:
  /// **'Send Ctrl+Alt+Del'**
  String get sessionMoreCtrlAltDel;

  /// No description provided for @sessionMoreDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get sessionMoreDisconnect;

  /// No description provided for @sessionDisconnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Disconnect from {name}?'**
  String sessionDisconnectTitle(String name);

  /// No description provided for @sessionDisconnectBody.
  ///
  /// In en, this message translates to:
  /// **'The remote session will end.'**
  String get sessionDisconnectBody;

  /// No description provided for @sessionKeepConnected.
  ///
  /// In en, this message translates to:
  /// **'Stay connected'**
  String get sessionKeepConnected;

  /// No description provided for @sessionEndedBack.
  ///
  /// In en, this message translates to:
  /// **'Back to home'**
  String get sessionEndedBack;

  /// No description provided for @sessionViewOnlyBadge.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get sessionViewOnlyBadge;

  /// No description provided for @sessionPickQuality.
  ///
  /// In en, this message translates to:
  /// **'Picture quality'**
  String get sessionPickQuality;

  /// No description provided for @sessionPickDisplay.
  ///
  /// In en, this message translates to:
  /// **'Choose a display'**
  String get sessionPickDisplay;

  /// No description provided for @sessionHelpTitle.
  ///
  /// In en, this message translates to:
  /// **'Touch gestures'**
  String get sessionHelpTitle;

  /// No description provided for @sessionGestureSlide.
  ///
  /// In en, this message translates to:
  /// **'Slide one finger'**
  String get sessionGestureSlide;

  /// No description provided for @sessionGestureTap.
  ///
  /// In en, this message translates to:
  /// **'Tap'**
  String get sessionGestureTap;

  /// No description provided for @sessionGestureTwoTap.
  ///
  /// In en, this message translates to:
  /// **'Tap with two fingers'**
  String get sessionGestureTwoTap;

  /// No description provided for @sessionGestureHold.
  ///
  /// In en, this message translates to:
  /// **'Touch and hold'**
  String get sessionGestureHold;

  /// No description provided for @sessionGestureHoldSlide.
  ///
  /// In en, this message translates to:
  /// **'Touch and hold, then slide'**
  String get sessionGestureHoldSlide;

  /// No description provided for @sessionGestureTwoSlide.
  ///
  /// In en, this message translates to:
  /// **'Slide two fingers'**
  String get sessionGestureTwoSlide;

  /// No description provided for @sessionGesturePinch.
  ///
  /// In en, this message translates to:
  /// **'Pinch'**
  String get sessionGesturePinch;

  /// No description provided for @sessionActionLeftClickHere.
  ///
  /// In en, this message translates to:
  /// **'Left click where you touch'**
  String get sessionActionLeftClickHere;

  /// No description provided for @sessionActionRightClick.
  ///
  /// In en, this message translates to:
  /// **'Right click'**
  String get sessionActionRightClick;

  /// No description provided for @sessionActionScrollOrMove.
  ///
  /// In en, this message translates to:
  /// **'Scroll; a zoomed-in picture moves first, then scrolls at its edge'**
  String get sessionActionScrollOrMove;

  /// No description provided for @sessionActionZoom.
  ///
  /// In en, this message translates to:
  /// **'Zoom and move the picture'**
  String get sessionActionZoom;

  /// No description provided for @sessionCoachMore.
  ///
  /// In en, this message translates to:
  /// **'All gestures'**
  String get sessionCoachMore;

  /// No description provided for @sessionCoachGotIt.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get sessionCoachGotIt;

  /// No description provided for @sessionAssistSection.
  ///
  /// In en, this message translates to:
  /// **'Remote computer'**
  String get sessionAssistSection;

  /// No description provided for @sessionAssistAudio.
  ///
  /// In en, this message translates to:
  /// **'Remote sound'**
  String get sessionAssistAudio;

  /// No description provided for @sessionAssistAudioHint.
  ///
  /// In en, this message translates to:
  /// **'Hear what the other computer plays'**
  String get sessionAssistAudioHint;

  /// No description provided for @sessionAssistVolume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get sessionAssistVolume;

  /// No description provided for @sessionAssistVolumePercent.
  ///
  /// In en, this message translates to:
  /// **'{percent}%'**
  String sessionAssistVolumePercent(int percent);

  /// No description provided for @sessionAssistPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode'**
  String get sessionAssistPrivacy;

  /// No description provided for @sessionAssistPrivacyHint.
  ///
  /// In en, this message translates to:
  /// **'Blacks out the other computer\'s screen while you work'**
  String get sessionAssistPrivacyHint;

  /// No description provided for @sessionAssistPrivacyBlock.
  ///
  /// In en, this message translates to:
  /// **'Also lock their keyboard and mouse'**
  String get sessionAssistPrivacyBlock;

  /// No description provided for @sessionAssistPrivacyBlockHint.
  ///
  /// In en, this message translates to:
  /// **'Anyone at that computer cannot use it until you turn this off.'**
  String get sessionAssistPrivacyBlockHint;

  /// No description provided for @sessionAssistPrivacyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support privacy mode.'**
  String get sessionAssistPrivacyUnsupported;

  /// No description provided for @sessionAssistPrivacyBadge.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode on'**
  String get sessionAssistPrivacyBadge;

  /// No description provided for @sessionAssistPower.
  ///
  /// In en, this message translates to:
  /// **'Power'**
  String get sessionAssistPower;

  /// No description provided for @sessionAssistPowerHint.
  ///
  /// In en, this message translates to:
  /// **'Lock, sign out or restart'**
  String get sessionAssistPowerHint;

  /// No description provided for @sessionAssistLock.
  ///
  /// In en, this message translates to:
  /// **'Lock screen'**
  String get sessionAssistLock;

  /// No description provided for @sessionAssistLogout.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get sessionAssistLogout;

  /// No description provided for @sessionAssistRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get sessionAssistRestart;

  /// No description provided for @sessionAssistConfirmLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Lock the screen of {name}?'**
  String sessionAssistConfirmLockTitle(String name);

  /// No description provided for @sessionAssistConfirmLogoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign out on {name}?'**
  String sessionAssistConfirmLogoutTitle(String name);

  /// No description provided for @sessionAssistConfirmRestartTitle.
  ///
  /// In en, this message translates to:
  /// **'Restart {name}?'**
  String sessionAssistConfirmRestartTitle(String name);

  /// No description provided for @sessionAssistConfirmLockBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer shows its lock screen. The password is needed to continue there.'**
  String get sessionAssistConfirmLockBody;

  /// No description provided for @sessionAssistConfirmLogoutBody.
  ///
  /// In en, this message translates to:
  /// **'The current user on the other computer is signed out. Unsaved work there may be lost.'**
  String get sessionAssistConfirmLogoutBody;

  /// No description provided for @sessionAssistConfirmRestartBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer restarts and this connection drops. Unsaved work there may be lost.'**
  String get sessionAssistConfirmRestartBody;

  /// No description provided for @sessionAssistReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect automatically after restart'**
  String get sessionAssistReconnect;

  /// No description provided for @sessionAssistReconnectHint.
  ///
  /// In en, this message translates to:
  /// **'Waits up to 5 minutes for the computer to come back.'**
  String get sessionAssistReconnectHint;

  /// No description provided for @sessionAssistWaitingTitle.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the other computer to restart…'**
  String get sessionAssistWaitingTitle;

  /// No description provided for @sessionAssistWaitingBody.
  ///
  /// In en, this message translates to:
  /// **'The session continues by itself once it is back. It gives up after 5 minutes.'**
  String get sessionAssistWaitingBody;

  /// No description provided for @sessionAssistWaitingCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel and disconnect'**
  String get sessionAssistWaitingCancel;

  /// No description provided for @sessionAssistLockSent.
  ///
  /// In en, this message translates to:
  /// **'Lock request sent'**
  String get sessionAssistLockSent;

  /// No description provided for @sessionAssistLogoutSent.
  ///
  /// In en, this message translates to:
  /// **'Sign-out request sent'**
  String get sessionAssistLogoutSent;

  /// No description provided for @sessionAssistRestartSent.
  ///
  /// In en, this message translates to:
  /// **'Restart request sent'**
  String get sessionAssistRestartSent;

  /// No description provided for @sessionAssistNotAllowed.
  ///
  /// In en, this message translates to:
  /// **'Not allowed by the other side'**
  String get sessionAssistNotAllowed;

  /// No description provided for @sessionAssistUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support this.'**
  String get sessionAssistUnsupported;

  /// No description provided for @sessionAssistFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Please try again.'**
  String get sessionAssistFailed;

  /// No description provided for @sessionAssistRecording.
  ///
  /// In en, this message translates to:
  /// **'Recording'**
  String get sessionAssistRecording;

  /// No description provided for @sessionAssistViewOnlyByHost.
  ///
  /// In en, this message translates to:
  /// **'The other side allows viewing only'**
  String get sessionAssistViewOnlyByHost;

  /// No description provided for @sessionAssistPermsOff.
  ///
  /// In en, this message translates to:
  /// **'The other side turned off: {list}'**
  String sessionAssistPermsOff(String list);

  /// No description provided for @sessionAssistPermsOn.
  ///
  /// In en, this message translates to:
  /// **'The other side turned on: {list}'**
  String sessionAssistPermsOn(String list);

  /// No description provided for @sessionAssistListSeparator.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get sessionAssistListSeparator;

  /// No description provided for @sessionAssistPermView.
  ///
  /// In en, this message translates to:
  /// **'View screen'**
  String get sessionAssistPermView;

  /// No description provided for @sessionAssistPermInput.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse'**
  String get sessionAssistPermInput;

  /// No description provided for @sessionAssistPermClipboardRead.
  ///
  /// In en, this message translates to:
  /// **'Read clipboard'**
  String get sessionAssistPermClipboardRead;

  /// No description provided for @sessionAssistPermClipboardWrite.
  ///
  /// In en, this message translates to:
  /// **'Write clipboard'**
  String get sessionAssistPermClipboardWrite;

  /// No description provided for @sessionAssistPermFileRead.
  ///
  /// In en, this message translates to:
  /// **'Read files'**
  String get sessionAssistPermFileRead;

  /// No description provided for @sessionAssistPermFileWrite.
  ///
  /// In en, this message translates to:
  /// **'Write files'**
  String get sessionAssistPermFileWrite;

  /// No description provided for @sessionAssistPermAudio.
  ///
  /// In en, this message translates to:
  /// **'Sound'**
  String get sessionAssistPermAudio;

  /// No description provided for @sessionAssistPermRestart.
  ///
  /// In en, this message translates to:
  /// **'Lock, sign out, restart'**
  String get sessionAssistPermRestart;

  /// No description provided for @sessionAssistPermPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode'**
  String get sessionAssistPermPrivacy;

  /// No description provided for @sessionAssistPermAnnotation.
  ///
  /// In en, this message translates to:
  /// **'Annotations'**
  String get sessionAssistPermAnnotation;

  /// No description provided for @sessionAssistPermChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get sessionAssistPermChat;

  /// No description provided for @sessionAssistPermTerminal.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get sessionAssistPermTerminal;

  /// No description provided for @sessionAssistPermTunnel.
  ///
  /// In en, this message translates to:
  /// **'Port forwarding'**
  String get sessionAssistPermTunnel;

  /// No description provided for @sessionEndedDisconnectedByHost.
  ///
  /// In en, this message translates to:
  /// **'The person at the other computer disconnected you.'**
  String get sessionEndedDisconnectedByHost;

  /// No description provided for @sessionEndedDisconnectedByHostHint.
  ///
  /// In en, this message translates to:
  /// **'They did it on purpose. If you still need access, talk to them first.'**
  String get sessionEndedDisconnectedByHostHint;

  /// No description provided for @sessionEndedHostShutdown.
  ///
  /// In en, this message translates to:
  /// **'The other computer’s app or service quit, or the computer is shutting down.'**
  String get sessionEndedHostShutdown;

  /// No description provided for @sessionEndedHostShutdownHint.
  ///
  /// In en, this message translates to:
  /// **'You can connect again once it is switched back on and the app is running.'**
  String get sessionEndedHostShutdownHint;

  /// No description provided for @sessionEndedConnectionLost.
  ///
  /// In en, this message translates to:
  /// **'You were disconnected for too long, so the other side ended this session.'**
  String get sessionEndedConnectionLost;

  /// No description provided for @sessionEndedPeerSessionLost.
  ///
  /// In en, this message translates to:
  /// **'The session was lost and could not be restored.'**
  String get sessionEndedPeerSessionLost;

  /// No description provided for @sessionReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get sessionReconnect;

  /// No description provided for @sessionRestoring.
  ///
  /// In en, this message translates to:
  /// **'Restoring the connection…'**
  String get sessionRestoring;

  /// No description provided for @sessionEndedByPolicy.
  ///
  /// In en, this message translates to:
  /// **'A server or administrator rule ended this session.'**
  String get sessionEndedByPolicy;

  /// No description provided for @sessionEndedByPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'It is a rule, not a network fault. Ask your administrator if you need to continue.'**
  String get sessionEndedByPolicyHint;

  /// No description provided for @sessionLinkStalled.
  ///
  /// In en, this message translates to:
  /// **'Network unstable, waiting for the other side…'**
  String get sessionLinkStalled;

  /// No description provided for @sessionLinkReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Network unstable, reconnecting…'**
  String get sessionLinkReconnecting;

  /// No description provided for @sessionLinkReconnectingAttempt.
  ///
  /// In en, this message translates to:
  /// **'Network unstable, reconnecting… (attempt {attempt})'**
  String sessionLinkReconnectingAttempt(int attempt);

  /// No description provided for @sessionLinkWillResume.
  ///
  /// In en, this message translates to:
  /// **'The picture carries on by itself once the connection recovers.'**
  String get sessionLinkWillResume;

  /// No description provided for @sessionHostInputBadge.
  ///
  /// In en, this message translates to:
  /// **'Your actions may not arrive'**
  String get sessionHostInputBadge;

  /// No description provided for @sessionTouchViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View-only mode is on, so touches are not sent.'**
  String get sessionTouchViewOnly;

  /// No description provided for @sessionTouchHostDenied.
  ///
  /// In en, this message translates to:
  /// **'The other side has not allowed control. Ask them to switch on “Keyboard and mouse”.'**
  String get sessionTouchHostDenied;

  /// No description provided for @sessionTouchIssueSecure.
  ///
  /// In en, this message translates to:
  /// **'The other computer is showing a sign-in or administrator prompt. Your touches are still sent, but they may not reach it: only a computer with the background service installed can be controlled there.'**
  String get sessionTouchIssueSecure;

  /// No description provided for @sessionTouchIssueAccess.
  ///
  /// In en, this message translates to:
  /// **'The other Mac has not allowed Accessibility yet. Your touches are still sent, but may not arrive. Ask them to allow the app in System Settings → Privacy & Security.'**
  String get sessionTouchIssueAccess;

  /// No description provided for @sessionTouchIssueElevated.
  ///
  /// In en, this message translates to:
  /// **'The other computer is showing an administrator window. Your touches are still sent, but the system there may block them. Ask them to close it, or to install the background service.'**
  String get sessionTouchIssueElevated;

  /// No description provided for @sessionTouchIssueFailed.
  ///
  /// In en, this message translates to:
  /// **'The other computer may not be receiving your touches. They are still sent; ask them to check the system permissions and restart the app.'**
  String get sessionTouchIssueFailed;

  /// No description provided for @cameraEntry.
  ///
  /// In en, this message translates to:
  /// **'View camera'**
  String get cameraEntry;

  /// No description provided for @cameraEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Look at a camera of the other computer. They have to agree each time.'**
  String get cameraEntryHint;

  /// No description provided for @cameraDeviceFallback.
  ///
  /// In en, this message translates to:
  /// **'Camera {number}'**
  String cameraDeviceFallback(int number);

  /// No description provided for @cameraPageTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get cameraPageTitle;

  /// No description provided for @cameraPickerIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose the camera to look at. The other side has to agree every time you open one. You get the picture only, no sound; to talk, use a voice call.'**
  String get cameraPickerIntro;

  /// No description provided for @cameraPickerLoading.
  ///
  /// In en, this message translates to:
  /// **'Asking for the cameras…'**
  String get cameraPickerLoading;

  /// No description provided for @cameraPickerEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No camera found'**
  String get cameraPickerEmptyTitle;

  /// No description provided for @cameraPickerEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer has no camera it can use, or none is plugged in.'**
  String get cameraPickerEmptyBody;

  /// No description provided for @cameraPickerError.
  ///
  /// In en, this message translates to:
  /// **'The other computer\'s cameras could not be listed.'**
  String get cameraPickerError;

  /// No description provided for @cameraPickerPolicy.
  ///
  /// In en, this message translates to:
  /// **'An administrator rule on the other computer does not allow looking at its camera.'**
  String get cameraPickerPolicy;

  /// No description provided for @cameraResolutionUpTo.
  ///
  /// In en, this message translates to:
  /// **'Up to {size}'**
  String cameraResolutionUpTo(String size);

  /// No description provided for @cameraRequestFailed.
  ///
  /// In en, this message translates to:
  /// **'The request to see the camera could not be sent.'**
  String get cameraRequestFailed;

  /// No description provided for @cameraPageSwitch.
  ///
  /// In en, this message translates to:
  /// **'Switch camera'**
  String get cameraPageSwitch;

  /// No description provided for @cameraPageClose.
  ///
  /// In en, this message translates to:
  /// **'Close camera'**
  String get cameraPageClose;

  /// No description provided for @cameraPageLive.
  ///
  /// In en, this message translates to:
  /// **'Camera of the other computer'**
  String get cameraPageLive;

  /// No description provided for @cameraPageRequesting.
  ///
  /// In en, this message translates to:
  /// **'Sending the request…'**
  String get cameraPageRequesting;

  /// No description provided for @cameraPageWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to agree…'**
  String cameraPageWaiting(String name);

  /// No description provided for @cameraPageWaitingHint.
  ///
  /// In en, this message translates to:
  /// **'A question is on their screen. It is cancelled after 30 seconds without an answer.'**
  String get cameraPageWaitingHint;

  /// No description provided for @cameraPageStarting.
  ///
  /// In en, this message translates to:
  /// **'Opening the camera…'**
  String get cameraPageStarting;

  /// No description provided for @cameraPageStartingHint.
  ///
  /// In en, this message translates to:
  /// **'If their system asks whether KubeDesk may use the camera, they have to allow it there.'**
  String get cameraPageStartingHint;

  /// No description provided for @cameraPageNoPicture.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the first picture…'**
  String get cameraPageNoPicture;

  /// No description provided for @cameraPageClosedTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera closed'**
  String get cameraPageClosedTitle;

  /// No description provided for @cameraPageClosedBody.
  ///
  /// In en, this message translates to:
  /// **'Choose a camera to look again. The other side has to agree again.'**
  String get cameraPageClosedBody;

  /// No description provided for @cameraPageChoose.
  ///
  /// In en, this message translates to:
  /// **'Choose a camera'**
  String get cameraPageChoose;

  /// No description provided for @cameraPageAskAgain.
  ///
  /// In en, this message translates to:
  /// **'Ask again'**
  String get cameraPageAskAgain;

  /// No description provided for @cameraPageCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel request'**
  String get cameraPageCancel;

  /// No description provided for @cameraPageBack.
  ///
  /// In en, this message translates to:
  /// **'Back to the session'**
  String get cameraPageBack;

  /// No description provided for @cameraPageEndedTitle.
  ///
  /// In en, this message translates to:
  /// **'The connection ended'**
  String get cameraPageEndedTitle;

  /// No description provided for @cameraPageEndedBody.
  ///
  /// In en, this message translates to:
  /// **'The camera cannot be seen any more.'**
  String get cameraPageEndedBody;

  /// No description provided for @cameraFailDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'They declined'**
  String get cameraFailDeniedTitle;

  /// No description provided for @cameraFailDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'{name} did not agree to show their camera.'**
  String cameraFailDeniedBody(String name);

  /// No description provided for @cameraFailPermissionTitle.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk has no camera access there'**
  String get cameraFailPermissionTitle;

  /// No description provided for @cameraFailPermissionBody.
  ///
  /// In en, this message translates to:
  /// **'The system on {name} has not allowed KubeDesk to use the camera. They can allow it in the system settings (macOS: Privacy & Security > Camera; Windows: Settings > Privacy & security > Camera). Then ask again.'**
  String cameraFailPermissionBody(String name);

  /// No description provided for @cameraFailBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'The camera is used by another program'**
  String get cameraFailBusyTitle;

  /// No description provided for @cameraFailBusyBody.
  ///
  /// In en, this message translates to:
  /// **'Ask them to close the program that uses it (a video call, for example), then ask again.'**
  String get cameraFailBusyBody;

  /// No description provided for @cameraFailRevokedTitle.
  ///
  /// In en, this message translates to:
  /// **'They turned the camera off'**
  String get cameraFailRevokedTitle;

  /// No description provided for @cameraFailRevokedBody.
  ///
  /// In en, this message translates to:
  /// **'{name} closed the camera on their computer, or took the permission back. Looking again needs their agreement again.'**
  String cameraFailRevokedBody(String name);

  /// No description provided for @cameraFailNotFoundTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera not found'**
  String get cameraFailNotFoundTitle;

  /// No description provided for @cameraFailNotFoundBody.
  ///
  /// In en, this message translates to:
  /// **'It may have been unplugged or switched off. Choose another one.'**
  String get cameraFailNotFoundBody;

  /// No description provided for @cameraFailPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Cameras are off by policy'**
  String get cameraFailPolicyTitle;

  /// No description provided for @cameraFailPolicyBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator rule on {name} does not allow looking at its camera.'**
  String cameraFailPolicyBody(String name);

  /// No description provided for @cameraFailTimeoutTitle.
  ///
  /// In en, this message translates to:
  /// **'No answer'**
  String get cameraFailTimeoutTitle;

  /// No description provided for @cameraFailTimeoutBody.
  ///
  /// In en, this message translates to:
  /// **'{name} did not answer in time. Ask again when they are at their computer.'**
  String cameraFailTimeoutBody(String name);

  /// No description provided for @cameraFailUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'The camera cannot be seen right now'**
  String get cameraFailUnavailableTitle;

  /// No description provided for @cameraFailUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'The connection changed, or the other side does not support it at the moment.'**
  String get cameraFailUnavailableBody;

  /// No description provided for @cameraFailTitle.
  ///
  /// In en, this message translates to:
  /// **'The camera did not work'**
  String get cameraFailTitle;

  /// No description provided for @cameraFailBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong on the other computer while opening it. You can try again or choose another camera.'**
  String get cameraFailBody;

  /// No description provided for @sessionToolbarSendClipboard.
  ///
  /// In en, this message translates to:
  /// **'Send clipboard'**
  String get sessionToolbarSendClipboard;

  /// No description provided for @sessionClipCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied to this phone'**
  String get sessionClipCopied;

  /// No description provided for @sessionClipSentNote.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sent to the computer'**
  String get sessionClipSentNote;

  /// No description provided for @sessionClipEmpty.
  ///
  /// In en, this message translates to:
  /// **'This phone’s clipboard is empty'**
  String get sessionClipEmpty;

  /// No description provided for @sessionClipSyncOff.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync is off. Turn it on under More.'**
  String get sessionClipSyncOff;

  /// No description provided for @sessionClipNotAllowedNote.
  ///
  /// In en, this message translates to:
  /// **'The other side doesn’t allow sending the clipboard'**
  String get sessionClipNotAllowedNote;

  /// No description provided for @sessionClipUnsupportedNote.
  ///
  /// In en, this message translates to:
  /// **'What the computer copied can’t be synced. For files, use file transfer.'**
  String get sessionClipUnsupportedNote;

  /// No description provided for @sessionClipWriteFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t copy to this phone’s clipboard'**
  String get sessionClipWriteFailed;

  /// No description provided for @sessionClipReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t read this phone’s clipboard'**
  String get sessionClipReadFailed;

  /// No description provided for @sessionClipImageTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The image is too large to send'**
  String get sessionClipImageTooLarge;

  /// No description provided for @sessionClipTooLarge.
  ///
  /// In en, this message translates to:
  /// **'Too large to send'**
  String get sessionClipTooLarge;

  /// No description provided for @sessionClipBusy.
  ///
  /// In en, this message translates to:
  /// **'The last item is still being sent'**
  String get sessionClipBusy;

  /// No description provided for @sessionClipSendFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t send the clipboard'**
  String get sessionClipSendFailed;

  /// No description provided for @sessionClipOffSummary.
  ///
  /// In en, this message translates to:
  /// **'Off. Turn on to copy text and images between this phone and the computer.'**
  String get sessionClipOffSummary;

  /// No description provided for @sessionClipOnSummary.
  ///
  /// In en, this message translates to:
  /// **'On. Text and images are copied both ways.'**
  String get sessionClipOnSummary;

  /// No description provided for @sessionClipHow.
  ///
  /// In en, this message translates to:
  /// **'This phone’s clipboard is sent when you come back to the app, when you tap Send clipboard, and before a paste shortcut. The system may show a notice when the app reads it.'**
  String get sessionClipHow;

  /// No description provided for @sessionClipHowManual.
  ///
  /// In en, this message translates to:
  /// **'This phone’s clipboard is sent when you tap Send clipboard and before a paste shortcut. iOS asks you to allow each time the app reads the clipboard.'**
  String get sessionClipHowManual;

  /// No description provided for @sessionClipImage.
  ///
  /// In en, this message translates to:
  /// **'Image'**
  String get sessionClipImage;

  /// No description provided for @sessionClipUnsupportedTitle.
  ///
  /// In en, this message translates to:
  /// **'This can’t be copied'**
  String get sessionClipUnsupportedTitle;

  /// No description provided for @sessionClipUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'The clipboard syncs text and images only. To move files, use file transfer.'**
  String get sessionClipUnsupportedBody;

  /// No description provided for @sessionClipToggleFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t change clipboard sync. Try again.'**
  String get sessionClipToggleFailed;

  /// Row of the options sheet that chooses which video codec the picture of the session uses
  ///
  /// In en, this message translates to:
  /// **'Codec'**
  String get sessionCodecTitle;

  /// Codec choice that leaves the pick to the two computers
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get sessionCodecAuto;

  /// Name of the VP9 video codec
  ///
  /// In en, this message translates to:
  /// **'VP9'**
  String get sessionCodecVp9;

  /// Name of the VP8 video codec
  ///
  /// In en, this message translates to:
  /// **'VP8'**
  String get sessionCodecVp8;

  /// Name of the AV1 video codec
  ///
  /// In en, this message translates to:
  /// **'AV1'**
  String get sessionCodecAv1;

  /// Name of the H.264 video codec
  ///
  /// In en, this message translates to:
  /// **'H.264'**
  String get sessionCodecH264;

  /// Name of the HEVC video codec, also known as H.265
  ///
  /// In en, this message translates to:
  /// **'HEVC (H.265)'**
  String get sessionCodecHevc;

  /// Tag on the codec that the picture is using right now
  ///
  /// In en, this message translates to:
  /// **'In use'**
  String get sessionCodecInUse;

  /// Line under the codec row: the codec the picture uses
  ///
  /// In en, this message translates to:
  /// **'Using {codec}'**
  String sessionCodecCurrent(String codec);

  /// Line under the codec row while a chosen codec has not taken over yet
  ///
  /// In en, this message translates to:
  /// **'{chosen} selected, still on {current}'**
  String sessionCodecSwitching(String chosen, String current);

  /// Line under the codec row when the other computer cannot switch during a session
  ///
  /// In en, this message translates to:
  /// **'{chosen} selected for the next connection'**
  String sessionCodecNextTime(String chosen);

  /// Note under the codec choices when the other computer offers a single codec
  ///
  /// In en, this message translates to:
  /// **'The other computer supports only this codec, so there is nothing else to pick.'**
  String get sessionCodecSingleNote;

  /// Note under the codec choices when the other computer cannot switch during a session
  ///
  /// In en, this message translates to:
  /// **'The other computer runs an older version. A choice applies on the next connection.'**
  String get sessionCodecLegacyNote;

  /// Toast after a codec was chosen that the other computer can only use from the next connection
  ///
  /// In en, this message translates to:
  /// **'The other computer is an older version. This applies on the next connection.'**
  String get sessionCodecNextToast;

  /// Toast when the request to change the codec failed
  ///
  /// In en, this message translates to:
  /// **'Could not change the codec'**
  String get sessionCodecFailed;

  /// No description provided for @sessionElevateEntry.
  ///
  /// In en, this message translates to:
  /// **'Request administrator permission'**
  String get sessionElevateEntry;

  /// No description provided for @sessionElevateEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Windows asks the person at the computer to confirm.'**
  String get sessionElevateEntryHint;

  /// No description provided for @sessionElevateEntryBusy.
  ///
  /// In en, this message translates to:
  /// **'A request is in progress'**
  String get sessionElevateEntryBusy;

  /// No description provided for @sessionElevateWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the other side to approve…'**
  String get sessionElevateWaiting;

  /// No description provided for @sessionElevateRejected.
  ///
  /// In en, this message translates to:
  /// **'The other side declined the request.'**
  String get sessionElevateRejected;

  /// No description provided for @sessionElevateWorking.
  ///
  /// In en, this message translates to:
  /// **'Switching to administrator mode. The other side has to confirm the Windows prompt (UAC).'**
  String get sessionElevateWorking;

  /// No description provided for @sessionElevateReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get sessionElevateReconnecting;

  /// No description provided for @sessionElevateOn.
  ///
  /// In en, this message translates to:
  /// **'Administrator mode is on'**
  String get sessionElevateOn;

  /// No description provided for @sessionElevateFailedConsent.
  ///
  /// In en, this message translates to:
  /// **'The other side did not respond in time, so the request was cancelled.'**
  String get sessionElevateFailedConsent;

  /// No description provided for @sessionElevateFailedUacCancelled.
  ///
  /// In en, this message translates to:
  /// **'The other side cancelled the Windows confirmation (UAC).'**
  String get sessionElevateFailedUacCancelled;

  /// No description provided for @sessionElevateFailedUacTimeout.
  ///
  /// In en, this message translates to:
  /// **'The other side did not finish the Windows confirmation (UAC) in time.'**
  String get sessionElevateFailedUacTimeout;

  /// No description provided for @sessionElevateFailedLauncher.
  ///
  /// In en, this message translates to:
  /// **'The program file on the other computer changed, so it cannot switch to administrator mode. Ask them to reopen the program and try again.'**
  String get sessionElevateFailedLauncher;

  /// No description provided for @sessionElevateFailedService.
  ///
  /// In en, this message translates to:
  /// **'Administrator mode did not start. Try again later, or ask them to reopen the program.'**
  String get sessionElevateFailedService;

  /// No description provided for @sessionElevateFailedHostState.
  ///
  /// In en, this message translates to:
  /// **'The other computer changed state, so the request was cancelled. Try again later.'**
  String get sessionElevateFailedHostState;

  /// No description provided for @sessionElevateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not turn on administrator mode. Try again later.'**
  String get sessionElevateFailed;

  /// No description provided for @sessionElevateBadge.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get sessionElevateBadge;

  /// No description provided for @sessionMoreTouchMode.
  ///
  /// In en, this message translates to:
  /// **'Touch mode'**
  String get sessionMoreTouchMode;

  /// No description provided for @sessionPickTouchMode.
  ///
  /// In en, this message translates to:
  /// **'Touch mode'**
  String get sessionPickTouchMode;

  /// No description provided for @sessionRecommended.
  ///
  /// In en, this message translates to:
  /// **'Recommended'**
  String get sessionRecommended;

  /// No description provided for @sessionGestureDoubleTap.
  ///
  /// In en, this message translates to:
  /// **'Double tap'**
  String get sessionGestureDoubleTap;

  /// No description provided for @sessionGestureHoldLift.
  ///
  /// In en, this message translates to:
  /// **'Touch and hold, then lift'**
  String get sessionGestureHoldLift;

  /// No description provided for @sessionGestureBarDrag.
  ///
  /// In en, this message translates to:
  /// **'Drag the scroll bar'**
  String get sessionGestureBarDrag;

  /// No description provided for @sessionGestureBarTap.
  ///
  /// In en, this message translates to:
  /// **'Tap an arrow of the scroll bar'**
  String get sessionGestureBarTap;

  /// No description provided for @sessionGestureBarHold.
  ///
  /// In en, this message translates to:
  /// **'Hold an arrow of the scroll bar'**
  String get sessionGestureBarHold;

  /// No description provided for @sessionActionMoveCursor.
  ///
  /// In en, this message translates to:
  /// **'Move the cursor; quick strokes go further'**
  String get sessionActionMoveCursor;

  /// No description provided for @sessionActionLeftClickAtCursor.
  ///
  /// In en, this message translates to:
  /// **'Left click at the cursor'**
  String get sessionActionLeftClickAtCursor;

  /// No description provided for @sessionActionDoubleClickAtCursor.
  ///
  /// In en, this message translates to:
  /// **'Double click at the cursor'**
  String get sessionActionDoubleClickAtCursor;

  /// No description provided for @sessionActionMagnifier.
  ///
  /// In en, this message translates to:
  /// **'A buzz and a magnifier round the cursor'**
  String get sessionActionMagnifier;

  /// No description provided for @sessionActionRightClickAtCursor.
  ///
  /// In en, this message translates to:
  /// **'Right click at the cursor'**
  String get sessionActionRightClickAtCursor;

  /// No description provided for @sessionActionDragAtCursor.
  ///
  /// In en, this message translates to:
  /// **'Hold the left button and move the cursor; lift to let go'**
  String get sessionActionDragAtCursor;

  /// No description provided for @sessionActionMovePicture.
  ///
  /// In en, this message translates to:
  /// **'Move the picture anywhere; a quarter of it stays on screen'**
  String get sessionActionMovePicture;

  /// No description provided for @sessionActionFitPicture.
  ///
  /// In en, this message translates to:
  /// **'Fit the picture to the screen'**
  String get sessionActionFitPicture;

  /// No description provided for @sessionActionBarDrag.
  ///
  /// In en, this message translates to:
  /// **'Scroll, and glide on after a flick; drag sideways to scroll sideways'**
  String get sessionActionBarDrag;

  /// No description provided for @sessionActionBarTap.
  ///
  /// In en, this message translates to:
  /// **'Scroll about three lines'**
  String get sessionActionBarTap;

  /// No description provided for @sessionActionBarHold.
  ///
  /// In en, this message translates to:
  /// **'Keep scrolling, faster and faster'**
  String get sessionActionBarHold;

  /// No description provided for @sessionCoachBodyTouchpad.
  ///
  /// In en, this message translates to:
  /// **'Slide to move the cursor, tap to click. Hold still, then lift for a right click. Two fingers move and zoom the picture; tapping with two fingers fits it. Scroll with the bar on the right.'**
  String get sessionCoachBodyTouchpad;

  /// No description provided for @sessionCoachBodyDirect.
  ///
  /// In en, this message translates to:
  /// **'Tap to click where you touch, tap twice to double-click, touch and hold to right-click. Slide one finger to move the picture. Scroll with two fingers or the bar on the right; pinch to zoom.'**
  String get sessionCoachBodyDirect;

  /// Title of the one-time hint after the touch modes were merged
  ///
  /// In en, this message translates to:
  /// **'Touch gestures have changed'**
  String get sessionCoachChangedTitle;

  /// No description provided for @sessionCoachChangedSlide.
  ///
  /// In en, this message translates to:
  /// **'Sliding one finger now moves the cursor, like a laptop touchpad, and no longer scrolls: use the bar on the right.'**
  String get sessionCoachChangedSlide;

  /// No description provided for @sessionCoachChangedTwoTap.
  ///
  /// In en, this message translates to:
  /// **'Tapping with two fingers is no longer a right click: touch and hold, then lift. It now fits the picture to the screen.'**
  String get sessionCoachChangedTwoTap;

  /// Shown in the magnifier while the left button is held, after the finger slid
  ///
  /// In en, this message translates to:
  /// **'Dragging'**
  String get sessionLoupeHolding;

  /// Shown in the magnifier after a long press: lifting the finger right clicks
  ///
  /// In en, this message translates to:
  /// **'Right click'**
  String get sessionLoupeRightClick;

  /// Accessibility label of the scroll bar along the right edge of the picture
  ///
  /// In en, this message translates to:
  /// **'Scroll bar'**
  String get sessionScrollBar;

  /// No description provided for @sessionScrollUp.
  ///
  /// In en, this message translates to:
  /// **'Scroll up'**
  String get sessionScrollUp;

  /// No description provided for @sessionScrollDown.
  ///
  /// In en, this message translates to:
  /// **'Scroll down'**
  String get sessionScrollDown;

  /// No description provided for @sessionActionPanPicture.
  ///
  /// In en, this message translates to:
  /// **'Move the picture'**
  String get sessionActionPanPicture;

  /// No description provided for @sessionActionDoubleClickHere.
  ///
  /// In en, this message translates to:
  /// **'Double click where you touch'**
  String get sessionActionDoubleClickHere;

  /// Opens the list of what each touch gesture does, from the touch mode picker and the settings
  ///
  /// In en, this message translates to:
  /// **'Gesture guide'**
  String get sessionGuideEntry;

  /// Accessibility label of the button in the toolbar that scrolls when held and slid
  ///
  /// In en, this message translates to:
  /// **'Scroll stick'**
  String get sessionToolbarStick;

  /// No description provided for @sessionStickHint.
  ///
  /// In en, this message translates to:
  /// **'Press and hold, then slide up, down, left or right to scroll. The further you slide, the faster it goes; lift to stop.'**
  String get sessionStickHint;

  /// No description provided for @sessionGestureStick.
  ///
  /// In en, this message translates to:
  /// **'Hold the scroll stick, then slide'**
  String get sessionGestureStick;

  /// No description provided for @sessionActionStick.
  ///
  /// In en, this message translates to:
  /// **'Scroll that way, faster the further you slide; a slight slide goes a line at a time'**
  String get sessionActionStick;

  /// Switch in the session options that draws or hides the cursor
  ///
  /// In en, this message translates to:
  /// **'Show cursor'**
  String get sessionPrefShowCursor;

  /// No description provided for @sessionPrefShowCursorHint.
  ///
  /// In en, this message translates to:
  /// **'Draws the cursor on the picture. This session only.'**
  String get sessionPrefShowCursorHint;

  /// No description provided for @sessionPrefShowCursorOffTouchpad.
  ///
  /// In en, this message translates to:
  /// **'In touchpad mode you will not see where a click lands. This session only.'**
  String get sessionPrefShowCursorOffTouchpad;

  /// No description provided for @sessionPrefSwapButtons.
  ///
  /// In en, this message translates to:
  /// **'Swap mouse buttons'**
  String get sessionPrefSwapButtons;

  /// No description provided for @sessionPrefSwapHint.
  ///
  /// In en, this message translates to:
  /// **'A tap acts as a right click and a two-finger tap as a left click. This session only.'**
  String get sessionPrefSwapHint;

  /// Switch in the session options, shown when the phone controls a Mac and a hardware keyboard may be attached
  ///
  /// In en, this message translates to:
  /// **'Mac-style shortcuts'**
  String get sessionMacShortcuts;

  /// No description provided for @sessionMacShortcutsHint.
  ///
  /// In en, this message translates to:
  /// **'On a hardware keyboard, Ctrl acts as Command. This session only.'**
  String get sessionMacShortcutsHint;

  /// Toast when the session did not take the change
  ///
  /// In en, this message translates to:
  /// **'Could not change the shortcut mapping'**
  String get sessionMacShortcutsFailed;

  /// No description provided for @openSessionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Open sessions'**
  String get openSessionsTitle;

  /// No description provided for @openSessionConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get openSessionConnected;

  /// No description provided for @openSessionReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting'**
  String get openSessionReconnecting;

  /// No description provided for @openSessionEnded.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get openSessionEnded;

  /// No description provided for @openSessionCurrent.
  ///
  /// In en, this message translates to:
  /// **'Current'**
  String get openSessionCurrent;

  /// No description provided for @openSessionDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect from {name}'**
  String openSessionDisconnect(String name);

  /// No description provided for @openSessionDismiss.
  ///
  /// In en, this message translates to:
  /// **'Remove {name} from the list'**
  String openSessionDismiss(String name);

  /// No description provided for @openSessionKept.
  ///
  /// In en, this message translates to:
  /// **'“{name}” stays connected. Return to it or disconnect it on the home page.'**
  String openSessionKept(String name);

  /// No description provided for @switchTitle.
  ///
  /// In en, this message translates to:
  /// **'Switch session'**
  String get switchTitle;

  /// No description provided for @switchTooltip.
  ///
  /// In en, this message translates to:
  /// **'Switch session'**
  String get switchTooltip;

  /// No description provided for @switchHint.
  ///
  /// In en, this message translates to:
  /// **'Touch and hold the switch button to go back to the previous session.'**
  String get switchHint;

  /// No description provided for @switchConnectOther.
  ///
  /// In en, this message translates to:
  /// **'Connect to another device'**
  String get switchConnectOther;

  /// No description provided for @sessionLimitTitle.
  ///
  /// In en, this message translates to:
  /// **'{count} sessions are open already'**
  String sessionLimitTitle(int count);

  /// No description provided for @sessionLimitBody.
  ///
  /// In en, this message translates to:
  /// **'Disconnect one of them to connect to another device.'**
  String get sessionLimitBody;

  /// No description provided for @sessionLimitDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get sessionLimitDisconnect;

  /// No description provided for @sessionVoiceEntry.
  ///
  /// In en, this message translates to:
  /// **'Voice call'**
  String get sessionVoiceEntry;

  /// No description provided for @sessionVoiceEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Talk with the other side through your microphone. Separate from Remote audio.'**
  String get sessionVoiceEntryHint;

  /// No description provided for @sessionVoiceEntryBusy.
  ///
  /// In en, this message translates to:
  /// **'A call is already going'**
  String get sessionVoiceEntryBusy;

  /// No description provided for @sessionVoiceCalling.
  ///
  /// In en, this message translates to:
  /// **'Calling {name}…'**
  String sessionVoiceCalling(String name);

  /// No description provided for @sessionVoiceConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting the call…'**
  String get sessionVoiceConnecting;

  /// No description provided for @sessionVoiceInCallWith.
  ///
  /// In en, this message translates to:
  /// **'In a call with {name}'**
  String sessionVoiceInCallWith(String name);

  /// No description provided for @sessionVoiceYouMuted.
  ///
  /// In en, this message translates to:
  /// **'You are muted'**
  String get sessionVoiceYouMuted;

  /// No description provided for @sessionVoicePeerMuted.
  ///
  /// In en, this message translates to:
  /// **'The other side is muted'**
  String get sessionVoicePeerMuted;

  /// No description provided for @sessionVoiceMute.
  ///
  /// In en, this message translates to:
  /// **'Mute microphone'**
  String get sessionVoiceMute;

  /// No description provided for @sessionVoiceUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute microphone'**
  String get sessionVoiceUnmute;

  /// No description provided for @sessionVoiceHangUp.
  ///
  /// In en, this message translates to:
  /// **'Hang up'**
  String get sessionVoiceHangUp;

  /// No description provided for @sessionVoiceCancelCall.
  ///
  /// In en, this message translates to:
  /// **'Cancel call'**
  String get sessionVoiceCancelCall;

  /// No description provided for @sessionVoiceAnswer.
  ///
  /// In en, this message translates to:
  /// **'Answer'**
  String get sessionVoiceAnswer;

  /// No description provided for @sessionVoiceDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get sessionVoiceDecline;

  /// No description provided for @sessionVoiceIncoming.
  ///
  /// In en, this message translates to:
  /// **'{name} is calling you'**
  String sessionVoiceIncoming(String name);

  /// No description provided for @sessionVoiceIncomingCountdown.
  ///
  /// In en, this message translates to:
  /// **'Stops ringing in {seconds} s'**
  String sessionVoiceIncomingCountdown(int seconds);

  /// No description provided for @sessionVoiceEndPeerRejected.
  ///
  /// In en, this message translates to:
  /// **'The other side declined the call.'**
  String get sessionVoiceEndPeerRejected;

  /// No description provided for @sessionVoiceEndNoAnswer.
  ///
  /// In en, this message translates to:
  /// **'The other side did not answer.'**
  String get sessionVoiceEndNoAnswer;

  /// No description provided for @sessionVoiceEndMissed.
  ///
  /// In en, this message translates to:
  /// **'Missed call.'**
  String get sessionVoiceEndMissed;

  /// No description provided for @sessionVoiceEndPeerHungUp.
  ///
  /// In en, this message translates to:
  /// **'The other side hung up.'**
  String get sessionVoiceEndPeerHungUp;

  /// No description provided for @sessionVoiceEndBusy.
  ///
  /// In en, this message translates to:
  /// **'The other side is busy with another call. Try again later.'**
  String get sessionVoiceEndBusy;

  /// No description provided for @sessionVoiceEndPeerMic.
  ///
  /// In en, this message translates to:
  /// **'The other side has not allowed KubeDesk to use the microphone, so the call could not connect. Ask them to allow it in the system settings.'**
  String get sessionVoiceEndPeerMic;

  /// No description provided for @sessionVoiceEndRevoked.
  ///
  /// In en, this message translates to:
  /// **'Voice calls were turned off, so the call ended.'**
  String get sessionVoiceEndRevoked;

  /// No description provided for @sessionVoiceEndUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot take calls right now.'**
  String get sessionVoiceEndUnavailable;

  /// No description provided for @sessionVoiceEndMedia.
  ///
  /// In en, this message translates to:
  /// **'The audio device failed and the call ended. Check the microphone and speakers, then try again.'**
  String get sessionVoiceEndMedia;

  /// No description provided for @sessionVoiceEndMicDenied.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone, so the call could not start.'**
  String get sessionVoiceEndMicDenied;

  /// No description provided for @sessionVoiceErrPermission.
  ///
  /// In en, this message translates to:
  /// **'Voice calls are not allowed in this session.'**
  String get sessionVoiceErrPermission;

  /// No description provided for @sessionVoiceErrBusy.
  ///
  /// In en, this message translates to:
  /// **'A call is already in progress.'**
  String get sessionVoiceErrBusy;

  /// No description provided for @sessionVoiceErrUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot take calls right now.'**
  String get sessionVoiceErrUnavailable;

  /// No description provided for @sessionVoiceErrGeneric.
  ///
  /// In en, this message translates to:
  /// **'The call did not work. Try again.'**
  String get sessionVoiceErrGeneric;

  /// No description provided for @sessionVoiceMicExplainTitle.
  ///
  /// In en, this message translates to:
  /// **'Use your microphone for calls?'**
  String get sessionVoiceMicExplainTitle;

  /// No description provided for @sessionVoiceMicExplainBody.
  ///
  /// In en, this message translates to:
  /// **'A call lets the other side hear you, so KubeDesk needs your microphone while the call is on. Next, the system asks you to confirm.'**
  String get sessionVoiceMicExplainBody;

  /// No description provided for @sessionVoiceMicContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get sessionVoiceMicContinue;

  /// No description provided for @sessionVoiceMicNotNow.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get sessionVoiceMicNotNow;

  /// No description provided for @sessionVoiceMicDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Microphone access is off'**
  String get sessionVoiceMicDeniedTitle;

  /// No description provided for @sessionVoiceMicDeniedBodyAndroid.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone. Open the app settings, go to Permissions > Microphone and allow it, then try again.'**
  String get sessionVoiceMicDeniedBodyAndroid;

  /// No description provided for @sessionVoiceMicDeniedBodyIos.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone. Open Settings, find KubeDesk and turn on Microphone, then try again.'**
  String get sessionVoiceMicDeniedBodyIos;

  /// No description provided for @sessionVoiceMicOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get sessionVoiceMicOpenSettings;

  /// No description provided for @sessionVoiceMicSettingsFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the settings. Open them yourself and allow the microphone for KubeDesk.'**
  String get sessionVoiceMicSettingsFailed;

  /// No description provided for @winSessionConsole.
  ///
  /// In en, this message translates to:
  /// **'Console'**
  String get winSessionConsole;

  /// No description provided for @winSessionRdp.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop'**
  String get winSessionRdp;

  /// No description provided for @winSessionConsoleLogin.
  ///
  /// In en, this message translates to:
  /// **'Console (login screen)'**
  String get winSessionConsoleLogin;

  /// No description provided for @winSessionLabel.
  ///
  /// In en, this message translates to:
  /// **'{kind} · {user}'**
  String winSessionLabel(String kind, String user);

  /// No description provided for @winSessionDisconnectedShort.
  ///
  /// In en, this message translates to:
  /// **'disconnected'**
  String get winSessionDisconnectedShort;

  /// No description provided for @winSessionPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose a Windows session'**
  String get winSessionPickerTitle;

  /// No description provided for @winSessionPickerSwitchTitle.
  ///
  /// In en, this message translates to:
  /// **'Switch Windows session'**
  String get winSessionPickerSwitchTitle;

  /// No description provided for @winSessionPickerIntro.
  ///
  /// In en, this message translates to:
  /// **'{name} has more than one Windows session. Choose the one you want to see and control.'**
  String winSessionPickerIntro(String name);

  /// No description provided for @winSessionPickerSwitchIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose another Windows session on {name}. The picture, keyboard, files and clipboard then belong to that session.'**
  String winSessionPickerSwitchIntro(String name);

  /// No description provided for @winSessionStatusActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get winSessionStatusActive;

  /// No description provided for @winSessionStatusDisconnected.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get winSessionStatusDisconnected;

  /// No description provided for @winSessionLoggedOn.
  ///
  /// In en, this message translates to:
  /// **'Signed in {time}'**
  String winSessionLoggedOn(String time);

  /// No description provided for @winSessionNobody.
  ///
  /// In en, this message translates to:
  /// **'Nobody is signed in'**
  String get winSessionNobody;

  /// No description provided for @winSessionDisconnectedWhy.
  ///
  /// In en, this message translates to:
  /// **'Disconnected, so there is no picture. It can be chosen again once the person reconnects.'**
  String get winSessionDisconnectedWhy;

  /// No description provided for @winSessionCurrent.
  ///
  /// In en, this message translates to:
  /// **'Current'**
  String get winSessionCurrent;

  /// No description provided for @winSessionErrDisconnected.
  ///
  /// In en, this message translates to:
  /// **'That session just disconnected.'**
  String get winSessionErrDisconnected;

  /// No description provided for @winSessionErrStale.
  ///
  /// In en, this message translates to:
  /// **'The list has changed. Choose again.'**
  String get winSessionErrStale;

  /// No description provided for @winSessionErrRejected.
  ///
  /// In en, this message translates to:
  /// **'The other side did not allow switching to that session.'**
  String get winSessionErrRejected;

  /// No description provided for @winSessionErrBusy.
  ///
  /// In en, this message translates to:
  /// **'A switch is already in progress. Try again in a moment.'**
  String get winSessionErrBusy;

  /// No description provided for @winSessionErrUnavailable.
  ///
  /// In en, this message translates to:
  /// **'That session cannot be used right now.'**
  String get winSessionErrUnavailable;

  /// No description provided for @winSessionErrOther.
  ///
  /// In en, this message translates to:
  /// **'Switching did not work.'**
  String get winSessionErrOther;

  /// No description provided for @winSessionMenuEntry.
  ///
  /// In en, this message translates to:
  /// **'Switch Windows session'**
  String get winSessionMenuEntry;

  /// No description provided for @winSessionMenuEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Choose another sign-in on the other computer.'**
  String get winSessionMenuEntryHint;

  /// No description provided for @winSessionNoticeDisconnected.
  ///
  /// In en, this message translates to:
  /// **'The other side\'s remote desktop disconnected. The picture is paused.'**
  String get winSessionNoticeDisconnected;

  /// No description provided for @winSessionNoticeDisconnectedHint.
  ///
  /// In en, this message translates to:
  /// **'It carries on by itself when they reconnect.'**
  String get winSessionNoticeDisconnectedHint;

  /// No description provided for @winSessionNoticePreparing.
  ///
  /// In en, this message translates to:
  /// **'Getting that session\'s desktop ready…'**
  String get winSessionNoticePreparing;

  /// No description provided for @sessionEndedWindowsSession.
  ///
  /// In en, this message translates to:
  /// **'The Windows session you chose has ended.'**
  String get sessionEndedWindowsSession;

  /// No description provided for @sessionEndedWindowsSessionHint.
  ///
  /// In en, this message translates to:
  /// **'The person signed out there, or the session was replaced by another sign-in. Connect again to choose a session.'**
  String get sessionEndedWindowsSessionHint;

  /// No description provided for @winSessionWhyVoiceRdp.
  ///
  /// In en, this message translates to:
  /// **'Voice calls do not work in a Remote Desktop session. Switch to the console session to use them.'**
  String get winSessionWhyVoiceRdp;

  /// No description provided for @winSessionWhyVoiceLogin.
  ///
  /// In en, this message translates to:
  /// **'The console is at the sign-in screen. Voice calls work once somebody has signed in.'**
  String get winSessionWhyVoiceLogin;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsSectionServer.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get settingsSectionServer;

  /// No description provided for @settingsSectionAppearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsSectionAppearance;

  /// No description provided for @settingsSectionConnection.
  ///
  /// In en, this message translates to:
  /// **'Connection defaults'**
  String get settingsSectionConnection;

  /// No description provided for @settingsSectionAbout.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsSectionAbout;

  /// No description provided for @settingsServerAddress.
  ///
  /// In en, this message translates to:
  /// **'Server address'**
  String get settingsServerAddress;

  /// No description provided for @settingsServerNotConfigured.
  ///
  /// In en, this message translates to:
  /// **'Not configured'**
  String get settingsServerNotConfigured;

  /// No description provided for @settingsServerChange.
  ///
  /// In en, this message translates to:
  /// **'Change server…'**
  String get settingsServerChange;

  /// No description provided for @settingsServerSetUp.
  ///
  /// In en, this message translates to:
  /// **'Set up server…'**
  String get settingsServerSetUp;

  /// No description provided for @settingsServerChangeTitle.
  ///
  /// In en, this message translates to:
  /// **'Change server'**
  String get settingsServerChangeTitle;

  /// No description provided for @settingsServerChanged.
  ///
  /// In en, this message translates to:
  /// **'Server updated'**
  String get settingsServerChanged;

  /// No description provided for @settingsServerNote.
  ///
  /// In en, this message translates to:
  /// **'The address is the only thing to configure; everything else is discovered from it.'**
  String get settingsServerNote;

  /// No description provided for @settingsServerOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get settingsServerOnline;

  /// No description provided for @settingsServerConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get settingsServerConnecting;

  /// No description provided for @settingsServerOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get settingsServerOffline;

  /// No description provided for @settingsServerError.
  ///
  /// In en, this message translates to:
  /// **'Connection problem'**
  String get settingsServerError;

  /// No description provided for @settingsTheme.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get settingsTheme;

  /// No description provided for @settingsThemeHint.
  ///
  /// In en, this message translates to:
  /// **'Follow the system setting or keep a fixed look.'**
  String get settingsThemeHint;

  /// No description provided for @settingsThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsThemeSystem;

  /// No description provided for @settingsThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// No description provided for @settingsThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

  /// No description provided for @settingsLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguage;

  /// No description provided for @settingsLanguageHint.
  ///
  /// In en, this message translates to:
  /// **'Applies immediately.'**
  String get settingsLanguageHint;

  /// No description provided for @settingsLanguageSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsLanguageSystem;

  /// No description provided for @settingsLanguageZh.
  ///
  /// In en, this message translates to:
  /// **'中文'**
  String get settingsLanguageZh;

  /// No description provided for @settingsLanguageEn.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get settingsLanguageEn;

  /// No description provided for @settingsQuality.
  ///
  /// In en, this message translates to:
  /// **'Default quality'**
  String get settingsQuality;

  /// No description provided for @settingsQualityAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get settingsQualityAuto;

  /// No description provided for @settingsQualitySpeed.
  ///
  /// In en, this message translates to:
  /// **'Speed'**
  String get settingsQualitySpeed;

  /// No description provided for @settingsQualityBalanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get settingsQualityBalanced;

  /// No description provided for @settingsQualityQuality.
  ///
  /// In en, this message translates to:
  /// **'Quality'**
  String get settingsQualityQuality;

  /// No description provided for @settingsKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Keyboard mode'**
  String get settingsKeyboard;

  /// No description provided for @settingsKeyboardHint.
  ///
  /// In en, this message translates to:
  /// **'Mapped sends the physical keys; translate sends the characters you type.'**
  String get settingsKeyboardHint;

  /// No description provided for @settingsKeyboardMapped.
  ///
  /// In en, this message translates to:
  /// **'Mapped'**
  String get settingsKeyboardMapped;

  /// No description provided for @settingsKeyboardTranslate.
  ///
  /// In en, this message translates to:
  /// **'Translate'**
  String get settingsKeyboardTranslate;

  /// No description provided for @settingsOtpLength.
  ///
  /// In en, this message translates to:
  /// **'One-time password length'**
  String get settingsOtpLength;

  /// No description provided for @settingsOtpLengthHint.
  ///
  /// In en, this message translates to:
  /// **'Applies to newly generated passwords.'**
  String get settingsOtpLengthHint;

  /// No description provided for @settingsFixedPassword.
  ///
  /// In en, this message translates to:
  /// **'Fixed password'**
  String get settingsFixedPassword;

  /// No description provided for @settingsFixedPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Stays valid until you change or clear it.'**
  String get settingsFixedPasswordHint;

  /// No description provided for @settingsFixedPasswordIsSet.
  ///
  /// In en, this message translates to:
  /// **'Set'**
  String get settingsFixedPasswordIsSet;

  /// No description provided for @settingsFixedPasswordNotSet.
  ///
  /// In en, this message translates to:
  /// **'Not set'**
  String get settingsFixedPasswordNotSet;

  /// No description provided for @settingsFixedPasswordClearAction.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get settingsFixedPasswordClearAction;

  /// No description provided for @settingsFixedPasswordClearTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear the fixed password?'**
  String get settingsFixedPasswordClearTitle;

  /// No description provided for @settingsFixedPasswordClearBody.
  ///
  /// In en, this message translates to:
  /// **'The old password stops working. Connections that are already open are not affected.'**
  String get settingsFixedPasswordClearBody;

  /// No description provided for @settingsFixedPasswordCleared.
  ///
  /// In en, this message translates to:
  /// **'Fixed password cleared'**
  String get settingsFixedPasswordCleared;

  /// No description provided for @settingsFixedPasswordSaved.
  ///
  /// In en, this message translates to:
  /// **'Fixed password saved'**
  String get settingsFixedPasswordSaved;

  /// No description provided for @settingsFixedPasswordDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Fixed password'**
  String get settingsFixedPasswordDialogTitle;

  /// No description provided for @settingsFixedPasswordNew.
  ///
  /// In en, this message translates to:
  /// **'New password'**
  String get settingsFixedPasswordNew;

  /// No description provided for @settingsFixedPasswordConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm password'**
  String get settingsFixedPasswordConfirm;

  /// No description provided for @settingsFixedPasswordTooShort.
  ///
  /// In en, this message translates to:
  /// **'Use at least {min} characters'**
  String settingsFixedPasswordTooShort(int min);

  /// No description provided for @settingsFixedPasswordMismatch.
  ///
  /// In en, this message translates to:
  /// **'The passwords do not match'**
  String get settingsFixedPasswordMismatch;

  /// No description provided for @settingsFixedPasswordRequirement.
  ///
  /// In en, this message translates to:
  /// **'At least {min} characters. The current password is never shown.'**
  String settingsFixedPasswordRequirement(int min);

  /// No description provided for @settingsFixedPasswordRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove fixed password'**
  String get settingsFixedPasswordRemove;

  /// No description provided for @settingsFixedPasswordKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep it'**
  String get settingsFixedPasswordKeep;

  /// No description provided for @settingsAboutProduct.
  ///
  /// In en, this message translates to:
  /// **'Product'**
  String get settingsAboutProduct;

  /// No description provided for @settingsAboutVersion.
  ///
  /// In en, this message translates to:
  /// **'Version'**
  String get settingsAboutVersion;

  /// No description provided for @settingsAboutDeviceName.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get settingsAboutDeviceName;

  /// No description provided for @settingsAboutDeviceId.
  ///
  /// In en, this message translates to:
  /// **'Device ID'**
  String get settingsAboutDeviceId;

  /// No description provided for @settingsAboutNotRegistered.
  ///
  /// In en, this message translates to:
  /// **'Not registered'**
  String get settingsAboutNotRegistered;

  /// No description provided for @settingsAboutPlatform.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsAboutPlatform;

  /// No description provided for @settingsAboutFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Device fingerprint'**
  String get settingsAboutFingerprint;

  /// No description provided for @settingsAboutFingerprintHint.
  ///
  /// In en, this message translates to:
  /// **'Others can compare it to be sure they reach this device.'**
  String get settingsAboutFingerprintHint;

  /// No description provided for @settingsAboutDescription.
  ///
  /// In en, this message translates to:
  /// **'Remote desktop for your own devices and your team.'**
  String get settingsAboutDescription;

  /// No description provided for @settingsQualityHint.
  ///
  /// In en, this message translates to:
  /// **'Used by new sessions; you can change it during a session.'**
  String get settingsQualityHint;

  /// No description provided for @settingsSectionTouch.
  ///
  /// In en, this message translates to:
  /// **'Touch control'**
  String get settingsSectionTouch;

  /// No description provided for @settingsTouchMode.
  ///
  /// In en, this message translates to:
  /// **'Default touch mode'**
  String get settingsTouchMode;

  /// No description provided for @settingsPointerSpeed.
  ///
  /// In en, this message translates to:
  /// **'Cursor speed'**
  String get settingsPointerSpeed;

  /// No description provided for @settingsPointerSpeedHint.
  ///
  /// In en, this message translates to:
  /// **'How far the cursor travels for a finger movement in touchpad mode.'**
  String get settingsPointerSpeedHint;

  /// No description provided for @settingsPointerSpeedValue.
  ///
  /// In en, this message translates to:
  /// **'{value}×'**
  String settingsPointerSpeedValue(String value);

  /// No description provided for @settingsPointerSpeedReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get settingsPointerSpeedReset;

  /// No description provided for @settingsNaturalScroll.
  ///
  /// In en, this message translates to:
  /// **'Natural scrolling'**
  String get settingsNaturalScroll;

  /// No description provided for @settingsNaturalScrollHint.
  ///
  /// In en, this message translates to:
  /// **'In direct tap mode, scrolling with two fingers moves the content with them, like on a phone. Turn it off for the classic mouse-wheel direction.'**
  String get settingsNaturalScrollHint;

  /// No description provided for @settingsHaptics.
  ///
  /// In en, this message translates to:
  /// **'Vibration feedback'**
  String get settingsHaptics;

  /// No description provided for @settingsHapticsHint.
  ///
  /// In en, this message translates to:
  /// **'A short vibration on a long press and a right click.'**
  String get settingsHapticsHint;

  /// No description provided for @settingsQualityCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get settingsQualityCustom;

  /// No description provided for @settingsSectionHost.
  ///
  /// In en, this message translates to:
  /// **'Share this phone'**
  String get settingsSectionHost;

  /// No description provided for @settingsExperimental.
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get settingsExperimental;

  /// No description provided for @settingsHostEntry.
  ///
  /// In en, this message translates to:
  /// **'Let others control this phone'**
  String get settingsHostEntry;

  /// No description provided for @settingsHostEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Permissions, connection code and status.'**
  String get settingsHostEntryHint;

  /// No description provided for @settingsAboutLicenses.
  ///
  /// In en, this message translates to:
  /// **'Open-source licences'**
  String get settingsAboutLicenses;

  /// No description provided for @settingsLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings lock'**
  String get settingsLockTitle;

  /// No description provided for @settingsLockHint.
  ///
  /// In en, this message translates to:
  /// **'A PIN is asked for before the server, proxy, connection rules and device name are changed. It stops someone who picks up your phone from changing them; it is not strong protection.'**
  String get settingsLockHint;

  /// No description provided for @settingsLockStatusNone.
  ///
  /// In en, this message translates to:
  /// **'No PIN set'**
  String get settingsLockStatusNone;

  /// No description provided for @settingsLockStatusLocked.
  ///
  /// In en, this message translates to:
  /// **'Locked'**
  String get settingsLockStatusLocked;

  /// No description provided for @settingsLockStatusUnlocked.
  ///
  /// In en, this message translates to:
  /// **'Unlocked'**
  String get settingsLockStatusUnlocked;

  /// No description provided for @settingsLockStatusUnlockedLeft.
  ///
  /// In en, this message translates to:
  /// **'Unlocked, {time} left'**
  String settingsLockStatusUnlockedLeft(String time);

  /// No description provided for @settingsLockSet.
  ///
  /// In en, this message translates to:
  /// **'Set a PIN…'**
  String get settingsLockSet;

  /// No description provided for @settingsLockChange.
  ///
  /// In en, this message translates to:
  /// **'Change PIN…'**
  String get settingsLockChange;

  /// No description provided for @settingsLockRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove PIN…'**
  String get settingsLockRemove;

  /// No description provided for @settingsLockNow.
  ///
  /// In en, this message translates to:
  /// **'Lock now'**
  String get settingsLockNow;

  /// No description provided for @settingsLockUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get settingsLockUnlock;

  /// No description provided for @settingsLockBannerTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings are locked'**
  String get settingsLockBannerTitle;

  /// No description provided for @settingsLockBannerBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the PIN to change protected settings.'**
  String get settingsLockBannerBody;

  /// No description provided for @settingsLockedBadge.
  ///
  /// In en, this message translates to:
  /// **'Locked'**
  String get settingsLockedBadge;

  /// No description provided for @settingsLockUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the PIN'**
  String get settingsLockUnlockTitle;

  /// No description provided for @settingsLockUnlockBody.
  ///
  /// In en, this message translates to:
  /// **'Protected settings stay open for 5 minutes after you unlock.'**
  String get settingsLockUnlockBody;

  /// No description provided for @settingsLockPinLabel.
  ///
  /// In en, this message translates to:
  /// **'PIN'**
  String get settingsLockPinLabel;

  /// No description provided for @settingsLockPinHelp.
  ///
  /// In en, this message translates to:
  /// **'4 to 12 digits'**
  String get settingsLockPinHelp;

  /// No description provided for @settingsLockWrong.
  ///
  /// In en, this message translates to:
  /// **'That PIN is not right.'**
  String get settingsLockWrong;

  /// No description provided for @settingsLockRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many wrong attempts. Try again in about a minute.'**
  String get settingsLockRateLimited;

  /// No description provided for @settingsLockUnlockedToast.
  ///
  /// In en, this message translates to:
  /// **'Settings unlocked'**
  String get settingsLockUnlockedToast;

  /// No description provided for @settingsLockLockedToast.
  ///
  /// In en, this message translates to:
  /// **'Settings locked'**
  String get settingsLockLockedToast;

  /// No description provided for @settingsLockSetTitle.
  ///
  /// In en, this message translates to:
  /// **'Set a PIN'**
  String get settingsLockSetTitle;

  /// No description provided for @settingsLockChangeTitle.
  ///
  /// In en, this message translates to:
  /// **'Change the PIN'**
  String get settingsLockChangeTitle;

  /// No description provided for @settingsLockNewPin.
  ///
  /// In en, this message translates to:
  /// **'New PIN'**
  String get settingsLockNewPin;

  /// No description provided for @settingsLockConfirmPin.
  ///
  /// In en, this message translates to:
  /// **'Enter it again'**
  String get settingsLockConfirmPin;

  /// No description provided for @settingsLockPinInvalid.
  ///
  /// In en, this message translates to:
  /// **'Use 4 to 12 digits.'**
  String get settingsLockPinInvalid;

  /// No description provided for @settingsLockPinMismatch.
  ///
  /// In en, this message translates to:
  /// **'The two PINs do not match.'**
  String get settingsLockPinMismatch;

  /// No description provided for @settingsLockPinSaved.
  ///
  /// In en, this message translates to:
  /// **'PIN saved'**
  String get settingsLockPinSaved;

  /// No description provided for @settingsLockPinRemoved.
  ///
  /// In en, this message translates to:
  /// **'PIN removed'**
  String get settingsLockPinRemoved;

  /// No description provided for @settingsLockRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove the PIN?'**
  String get settingsLockRemoveTitle;

  /// No description provided for @settingsLockRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'Anyone who can open the app will be able to change these settings.'**
  String get settingsLockRemoveBody;

  /// No description provided for @settingsLockRemoveAction.
  ///
  /// In en, this message translates to:
  /// **'Remove PIN'**
  String get settingsLockRemoveAction;

  /// No description provided for @settingsErrLocked.
  ///
  /// In en, this message translates to:
  /// **'The settings are locked. Enter the PIN first.'**
  String get settingsErrLocked;

  /// No description provided for @settingsErrManaged.
  ///
  /// In en, this message translates to:
  /// **'Your administrator controls this setting.'**
  String get settingsErrManaged;

  /// No description provided for @settingsErrInvalid.
  ///
  /// In en, this message translates to:
  /// **'That value is not valid. Check it and try again.'**
  String get settingsErrInvalid;

  /// No description provided for @settingsErrNetwork.
  ///
  /// In en, this message translates to:
  /// **'The server cannot be reached right now.'**
  String get settingsErrNetwork;

  /// No description provided for @settingsErrOffline.
  ///
  /// In en, this message translates to:
  /// **'Not connected to the server.'**
  String get settingsErrOffline;

  /// No description provided for @settingsErrGeneric.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Please try again.'**
  String get settingsErrGeneric;

  /// No description provided for @settingsAcceptTitle.
  ///
  /// In en, this message translates to:
  /// **'Accepting connections'**
  String get settingsAcceptTitle;

  /// No description provided for @settingsAcceptFixedTitle.
  ///
  /// In en, this message translates to:
  /// **'Fixed password connects directly; one-time passwords need confirmation'**
  String get settingsAcceptFixedTitle;

  /// No description provided for @settingsAcceptFixedHint.
  ///
  /// In en, this message translates to:
  /// **'A connection that uses the fixed password goes straight in, which suits unattended access. Anyone using a one-time password, or no password, needs you to tap Allow on this phone.'**
  String get settingsAcceptFixedHint;

  /// No description provided for @settingsAcceptRecommended.
  ///
  /// In en, this message translates to:
  /// **'Recommended'**
  String get settingsAcceptRecommended;

  /// No description provided for @settingsAcceptPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect directly when the password is correct'**
  String get settingsAcceptPasswordTitle;

  /// No description provided for @settingsAcceptPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Neither the fixed nor the one-time password needs a confirmation. Use this only if one-time passwords go to people you trust.'**
  String get settingsAcceptPasswordHint;

  /// No description provided for @settingsAcceptAlwaysTitle.
  ///
  /// In en, this message translates to:
  /// **'Always ask me to confirm'**
  String get settingsAcceptAlwaysTitle;

  /// No description provided for @settingsAcceptAlwaysHint.
  ///
  /// In en, this message translates to:
  /// **'Every connection needs a tap on this phone, even with the right password.'**
  String get settingsAcceptAlwaysHint;

  /// No description provided for @settingsAcceptManaged.
  ///
  /// In en, this message translates to:
  /// **'Required by your administrator'**
  String get settingsAcceptManaged;

  /// No description provided for @settingsHostSecTitle.
  ///
  /// In en, this message translates to:
  /// **'Host security'**
  String get settingsHostSecTitle;

  /// No description provided for @settingsFraudTitle.
  ///
  /// In en, this message translates to:
  /// **'Scam warnings'**
  String get settingsFraudTitle;

  /// No description provided for @settingsFraudHint.
  ///
  /// In en, this message translates to:
  /// **'When a device that has never connected to this phone asks to connect, you are shown a scam warning and Allow stays locked for 5 seconds. A fixed password set or changed in the last 24 hours also needs your confirmation when a new device uses it.'**
  String get settingsFraudHint;

  /// No description provided for @settingsFraudNoteTitle.
  ///
  /// In en, this message translates to:
  /// **'Scam warning'**
  String get settingsFraudNoteTitle;

  /// No description provided for @settingsFraudNoteFixed.
  ///
  /// In en, this message translates to:
  /// **'Never give your ID and this password to someone you don\'t know. People claiming to be support staff, police, a bank or a platform who ask you to set a password and read it out are almost certainly scammers.'**
  String get settingsFraudNoteFixed;

  /// No description provided for @settingsFraudNoteAccept.
  ///
  /// In en, this message translates to:
  /// **'With this option, anyone who has the password gets in without your confirmation. Never read the password out to someone you don\'t know: people claiming to be support staff, police or a bank who ask for it are almost certainly scammers.'**
  String get settingsFraudNoteAccept;

  /// No description provided for @settingsManagedBadge.
  ///
  /// In en, this message translates to:
  /// **'Set by your administrator'**
  String get settingsManagedBadge;

  /// No description provided for @settingsIdleTitle.
  ///
  /// In en, this message translates to:
  /// **'Disconnect when idle'**
  String get settingsIdleTitle;

  /// No description provided for @settingsIdleOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsIdleOff;

  /// No description provided for @settingsIdleMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String settingsIdleMinutes(String minutes);

  /// No description provided for @settingsIdleHint.
  ///
  /// In en, this message translates to:
  /// **'End a session when the other side sends no input, clipboard, files or chat for this long. Only watching the screen counts as idle.'**
  String get settingsIdleHint;

  /// No description provided for @settingsIdleField.
  ///
  /// In en, this message translates to:
  /// **'Minutes (0 turns it off)'**
  String get settingsIdleField;

  /// No description provided for @settingsIdleInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a whole number from 0 to 1440.'**
  String get settingsIdleInvalid;

  /// No description provided for @settingsIdleServer.
  ///
  /// In en, this message translates to:
  /// **'Server policy: {value}'**
  String settingsIdleServer(String value);

  /// No description provided for @settingsIdleEffective.
  ///
  /// In en, this message translates to:
  /// **'In effect: {value}'**
  String settingsIdleEffective(String value);

  /// No description provided for @settingsIdleEffectiveNote.
  ///
  /// In en, this message translates to:
  /// **'When both are set, the shorter time applies.'**
  String get settingsIdleEffectiveNote;

  /// No description provided for @settingsIdleNone.
  ///
  /// In en, this message translates to:
  /// **'none'**
  String get settingsIdleNone;

  /// No description provided for @settingsAllowTitle.
  ///
  /// In en, this message translates to:
  /// **'IP allowlist'**
  String get settingsAllowTitle;

  /// No description provided for @settingsAllowOff.
  ///
  /// In en, this message translates to:
  /// **'No limit'**
  String get settingsAllowOff;

  /// No description provided for @settingsAllowCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 entry} other{{count} entries}}'**
  String settingsAllowCount(int count);

  /// No description provided for @settingsAllowHint.
  ///
  /// In en, this message translates to:
  /// **'Only controllers whose address is on the list can connect. Leave it empty for no limit.'**
  String get settingsAllowHint;

  /// No description provided for @settingsAllowWarnTitle.
  ///
  /// In en, this message translates to:
  /// **'Check this before you turn it on'**
  String get settingsAllowWarnTitle;

  /// No description provided for @settingsAllowWarn.
  ///
  /// In en, this message translates to:
  /// **'Through a server behind a reverse proxy the real source address may be unavailable, and then every connection is refused.'**
  String get settingsAllowWarn;

  /// No description provided for @settingsAllowField.
  ///
  /// In en, this message translates to:
  /// **'IP address or range'**
  String get settingsAllowField;

  /// No description provided for @settingsAllowAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get settingsAllowAdd;

  /// No description provided for @settingsAllowInvalid.
  ///
  /// In en, this message translates to:
  /// **'Not a valid IP address or range, for example 192.0.2.10 or 192.0.2.0/24.'**
  String get settingsAllowInvalid;

  /// No description provided for @settingsAllowDuplicate.
  ///
  /// In en, this message translates to:
  /// **'Already on the list.'**
  String get settingsAllowDuplicate;

  /// No description provided for @settingsAllowFull.
  ///
  /// In en, this message translates to:
  /// **'The list is full (256 entries).'**
  String get settingsAllowFull;

  /// No description provided for @settingsAllowEmpty.
  ///
  /// In en, this message translates to:
  /// **'The list is empty, so connections from any address are accepted.'**
  String get settingsAllowEmpty;

  /// No description provided for @settingsAllowRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove {entry}'**
  String settingsAllowRemove(String entry);

  /// No description provided for @settingsAllowOnly.
  ///
  /// In en, this message translates to:
  /// **'Only these addresses can connect:'**
  String get settingsAllowOnly;

  /// No description provided for @settingsProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Network proxy'**
  String get settingsProxyTitle;

  /// No description provided for @settingsProxyOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsProxyOff;

  /// No description provided for @settingsProxyKindNone.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsProxyKindNone;

  /// No description provided for @settingsProxyKindSocks.
  ///
  /// In en, this message translates to:
  /// **'SOCKS5'**
  String get settingsProxyKindSocks;

  /// No description provided for @settingsProxyKindHttp.
  ///
  /// In en, this message translates to:
  /// **'HTTP'**
  String get settingsProxyKindHttp;

  /// No description provided for @settingsProxyNote.
  ///
  /// In en, this message translates to:
  /// **'When on, connections go only through the server relay, never directly, so speed depends on the server.'**
  String get settingsProxyNote;

  /// No description provided for @settingsProxyHost.
  ///
  /// In en, this message translates to:
  /// **'Proxy address'**
  String get settingsProxyHost;

  /// No description provided for @settingsProxyPort.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get settingsProxyPort;

  /// No description provided for @settingsProxyUser.
  ///
  /// In en, this message translates to:
  /// **'Username (optional)'**
  String get settingsProxyUser;

  /// No description provided for @settingsProxyPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get settingsProxyPassword;

  /// No description provided for @settingsProxyHostRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter the proxy address.'**
  String get settingsProxyHostRequired;

  /// No description provided for @settingsProxyHostInvalid.
  ///
  /// In en, this message translates to:
  /// **'That address does not look right.'**
  String get settingsProxyHostInvalid;

  /// No description provided for @settingsProxyPortInvalid.
  ///
  /// In en, this message translates to:
  /// **'Use a port from 1 to 65535.'**
  String get settingsProxyPortInvalid;

  /// No description provided for @settingsProxyLoginInvalid.
  ///
  /// In en, this message translates to:
  /// **'Login not accepted: a password needs a username, an HTTP username cannot contain a colon, and a SOCKS5 login needs both parts.'**
  String get settingsProxyLoginInvalid;

  /// No description provided for @settingsProxySaved.
  ///
  /// In en, this message translates to:
  /// **'Proxy saved'**
  String get settingsProxySaved;

  /// No description provided for @settingsProxySavedNetwork.
  ///
  /// In en, this message translates to:
  /// **'Proxy saved, but the server cannot be reached through it yet. Check the address, port and login.'**
  String get settingsProxySavedNetwork;

  /// No description provided for @settingsProxyInvalidArg.
  ///
  /// In en, this message translates to:
  /// **'The proxy settings are not valid. Check them and try again.'**
  String get settingsProxyInvalidArg;

  /// No description provided for @settingsScale.
  ///
  /// In en, this message translates to:
  /// **'Default view of a session'**
  String get settingsScale;

  /// No description provided for @settingsScaleFit.
  ///
  /// In en, this message translates to:
  /// **'Fit'**
  String get settingsScaleFit;

  /// No description provided for @settingsScaleOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original'**
  String get settingsScaleOriginal;

  /// No description provided for @settingsScaleStretch.
  ///
  /// In en, this message translates to:
  /// **'Stretch'**
  String get settingsScaleStretch;

  /// No description provided for @settingsScaleHint.
  ///
  /// In en, this message translates to:
  /// **'Fit keeps the proportions, Original shows real pixels, Stretch fills the screen. Applies to sessions you open from now on; you can still change it during a session.'**
  String get settingsScaleHint;

  /// No description provided for @settingsShowCursor.
  ///
  /// In en, this message translates to:
  /// **'Show cursor'**
  String get settingsShowCursor;

  /// No description provided for @settingsShowCursorHint.
  ///
  /// In en, this message translates to:
  /// **'Draw the cursor on the picture.'**
  String get settingsShowCursorHint;

  /// No description provided for @settingsSwapButtons.
  ///
  /// In en, this message translates to:
  /// **'Swap left and right mouse buttons'**
  String get settingsSwapButtons;

  /// No description provided for @settingsSwapButtonsHint.
  ///
  /// In en, this message translates to:
  /// **'Left-button actions are sent as right-button actions and the other way round.'**
  String get settingsSwapButtonsHint;

  /// No description provided for @settingsDeviceNameEdit.
  ///
  /// In en, this message translates to:
  /// **'Rename device'**
  String get settingsDeviceNameEdit;

  /// No description provided for @settingsDeviceNameSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename this device'**
  String get settingsDeviceNameSheetTitle;

  /// No description provided for @settingsDeviceNameHint.
  ///
  /// In en, this message translates to:
  /// **'Other people see this name in their lists. It does not change the device ID.'**
  String get settingsDeviceNameHint;

  /// No description provided for @settingsDeviceNameInvalid.
  ///
  /// In en, this message translates to:
  /// **'The name cannot be empty and can be at most 128 bytes (about 40 Chinese characters).'**
  String get settingsDeviceNameInvalid;

  /// No description provided for @settingsDeviceNameSaved.
  ///
  /// In en, this message translates to:
  /// **'Device name changed'**
  String get settingsDeviceNameSaved;

  /// No description provided for @settingsThisPhone.
  ///
  /// In en, this message translates to:
  /// **'This phone'**
  String get settingsThisPhone;

  /// Shown beside the scam-warning switch when an administrator policy has turned the warnings off.
  ///
  /// In en, this message translates to:
  /// **'Turned off by your administrator'**
  String get settingsFraudManaged;

  /// Note shown when somebody else wipes all annotations from the computer.
  ///
  /// In en, this message translates to:
  /// **'{name} cleared all ink'**
  String inkClearedAll(String name);

  /// No description provided for @voiceGroupActive.
  ///
  /// In en, this message translates to:
  /// **'Voice in progress'**
  String get voiceGroupActive;

  /// No description provided for @voiceGroupCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupCount(int count);

  /// No description provided for @voiceGroupJoinHint.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person is} other{{count} people are}} in the voice call. Tap to join'**
  String voiceGroupJoinHint(int count);

  /// No description provided for @voiceGroupJoin.
  ///
  /// In en, this message translates to:
  /// **'Join voice'**
  String get voiceGroupJoin;

  /// No description provided for @voiceGroupLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave voice'**
  String get voiceGroupLeave;

  /// No description provided for @voiceGroupPanelActive.
  ///
  /// In en, this message translates to:
  /// **'Voice call in progress, {count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupPanelActive(int count);

  /// No description provided for @voiceGroupPanelMine.
  ///
  /// In en, this message translates to:
  /// **'You are in the voice call, {count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupPanelMine(int count);

  /// No description provided for @voiceGroupPanelJoining.
  ///
  /// In en, this message translates to:
  /// **'Joining the voice call…'**
  String get voiceGroupPanelJoining;

  /// No description provided for @voiceGroupLocalOut.
  ///
  /// In en, this message translates to:
  /// **'This computer has not joined the voice call'**
  String get voiceGroupLocalOut;

  /// No description provided for @voiceGroupTalking.
  ///
  /// In en, this message translates to:
  /// **'Talking'**
  String get voiceGroupTalking;

  /// No description provided for @voiceGroupInCall.
  ///
  /// In en, this message translates to:
  /// **'In the call'**
  String get voiceGroupInCall;

  /// No description provided for @voiceGroupMuted.
  ///
  /// In en, this message translates to:
  /// **'Muted'**
  String get voiceGroupMuted;

  /// No description provided for @voiceGroupMutedByHost.
  ///
  /// In en, this message translates to:
  /// **'This computer muted your microphone'**
  String get voiceGroupMutedByHost;

  /// No description provided for @voiceGroupUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get voiceGroupUnmute;

  /// No description provided for @voiceGroupMute.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get voiceGroupMute;

  /// Options row and picker tile that start the mode in which the phone shows one window of the other computer at a time
  ///
  /// In en, this message translates to:
  /// **'Window workspace'**
  String get wsEntryTitle;

  /// No description provided for @wsEntryHint.
  ///
  /// In en, this message translates to:
  /// **'One window at a time, resized for your phone'**
  String get wsEntryHint;

  /// No description provided for @wsExitTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave window workspace'**
  String get wsExitTitle;

  /// No description provided for @wsExitHint.
  ///
  /// In en, this message translates to:
  /// **'Back to the whole screen'**
  String get wsExitHint;

  /// No description provided for @wsModeLocked.
  ///
  /// In en, this message translates to:
  /// **'The window workspace always uses touchpad gestures'**
  String get wsModeLocked;

  /// No description provided for @wsEnterFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t start the window workspace. Try again.'**
  String get wsEnterFailed;

  /// No description provided for @wsToolbarWindows.
  ///
  /// In en, this message translates to:
  /// **'Apps and windows'**
  String get wsToolbarWindows;

  /// No description provided for @wsBarPick.
  ///
  /// In en, this message translates to:
  /// **'Choose a window'**
  String get wsBarPick;

  /// No description provided for @wsBarOriginal.
  ///
  /// In en, this message translates to:
  /// **'Shown at original size'**
  String get wsBarOriginal;

  /// No description provided for @wsBarSwitch.
  ///
  /// In en, this message translates to:
  /// **'Switch window. Now showing {title}'**
  String wsBarSwitch(String title);

  /// No description provided for @wsBarShot.
  ///
  /// In en, this message translates to:
  /// **'Screenshot'**
  String get wsBarShot;

  /// No description provided for @wsBarLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave workspace'**
  String get wsBarLeave;

  /// No description provided for @wsTargetGone.
  ///
  /// In en, this message translates to:
  /// **'That window was closed. Choose another one.'**
  String get wsTargetGone;

  /// No description provided for @wsResizeFailed.
  ///
  /// In en, this message translates to:
  /// **'Can’t resize this window, so it’s shown at its original size.'**
  String get wsResizeFailed;

  /// No description provided for @wsResizeNoInput.
  ///
  /// In en, this message translates to:
  /// **'No keyboard and mouse permission, so the window can’t be resized and is shown at its original size.'**
  String get wsResizeNoInput;

  /// No description provided for @wsFocusFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t bring the window to the front on the computer, but you can still see it.'**
  String get wsFocusFailed;

  /// Title of the native page that lists the running apps with their windows and every app that can be opened
  ///
  /// In en, this message translates to:
  /// **'Apps and windows'**
  String get wsSwitcherTitle;

  /// No description provided for @wsSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search windows and apps'**
  String get wsSearchHint;

  /// No description provided for @wsSearchClear.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get wsSearchClear;

  /// No description provided for @wsTabRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get wsTabRunning;

  /// No description provided for @wsTabAll.
  ///
  /// In en, this message translates to:
  /// **'All apps'**
  String get wsTabAll;

  /// No description provided for @wsSectionWindows.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get wsSectionWindows;

  /// No description provided for @wsSectionApps.
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get wsSectionApps;

  /// No description provided for @wsWindowCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 window} other{{count} windows}}'**
  String wsWindowCount(int count);

  /// No description provided for @wsNoWindows.
  ///
  /// In en, this message translates to:
  /// **'No open windows'**
  String get wsNoWindows;

  /// No description provided for @wsMinimized.
  ///
  /// In en, this message translates to:
  /// **'Minimized'**
  String get wsMinimized;

  /// No description provided for @wsCurrent.
  ///
  /// In en, this message translates to:
  /// **'Current'**
  String get wsCurrent;

  /// No description provided for @wsRunningTag.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get wsRunningTag;

  /// No description provided for @wsUntitled.
  ///
  /// In en, this message translates to:
  /// **'Untitled window'**
  String get wsUntitled;

  /// No description provided for @wsOtherApp.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get wsOtherApp;

  /// No description provided for @wsEmptyRunningTitle.
  ///
  /// In en, this message translates to:
  /// **'No apps are running'**
  String get wsEmptyRunningTitle;

  /// No description provided for @wsEmptyRunningHint.
  ///
  /// In en, this message translates to:
  /// **'Open one from All apps.'**
  String get wsEmptyRunningHint;

  /// No description provided for @wsEmptyAllTitle.
  ///
  /// In en, this message translates to:
  /// **'No apps to open'**
  String get wsEmptyAllTitle;

  /// No description provided for @wsEmptyAllHint.
  ///
  /// In en, this message translates to:
  /// **'The computer didn’t list any apps.'**
  String get wsEmptyAllHint;

  /// No description provided for @wsEmptySearchTitle.
  ///
  /// In en, this message translates to:
  /// **'Nothing matches “{query}”'**
  String wsEmptySearchTitle(String query);

  /// No description provided for @wsEmptySearchHint.
  ///
  /// In en, this message translates to:
  /// **'Try the name, its pinyin or the first letters of the pinyin.'**
  String get wsEmptySearchHint;

  /// No description provided for @wsLoadFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load the apps and windows'**
  String get wsLoadFailedTitle;

  /// No description provided for @wsLoadFailedStale.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t refresh. Showing the last list.'**
  String get wsLoadFailedStale;

  /// No description provided for @wsViewOnlyNote.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse aren’t allowed right now. You can switch windows, but not open, create, close or quit.'**
  String get wsViewOnlyNote;

  /// No description provided for @wsActionOpen.
  ///
  /// In en, this message translates to:
  /// **'Open {name}'**
  String wsActionOpen(String name);

  /// No description provided for @wsActionNewWindow.
  ///
  /// In en, this message translates to:
  /// **'New window'**
  String get wsActionNewWindow;

  /// No description provided for @wsActionNewWindowHint.
  ///
  /// In en, this message translates to:
  /// **'Not every app supports this'**
  String get wsActionNewWindowHint;

  /// No description provided for @wsActionCloseWindow.
  ///
  /// In en, this message translates to:
  /// **'Close window'**
  String get wsActionCloseWindow;

  /// No description provided for @wsActionQuitApp.
  ///
  /// In en, this message translates to:
  /// **'Quit {app}'**
  String wsActionQuitApp(String app);

  /// No description provided for @wsActionMore.
  ///
  /// In en, this message translates to:
  /// **'More for {name}'**
  String wsActionMore(String name);

  /// No description provided for @wsQuitTitle.
  ///
  /// In en, this message translates to:
  /// **'Quit {app}?'**
  String wsQuitTitle(String app);

  /// No description provided for @wsQuitBody.
  ///
  /// In en, this message translates to:
  /// **'The app may ask whether to save changes. You’ll need to answer on the screen.'**
  String get wsQuitBody;

  /// No description provided for @wsQuitConfirm.
  ///
  /// In en, this message translates to:
  /// **'Quit app'**
  String get wsQuitConfirm;

  /// No description provided for @wsFailUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The computer doesn’t support this.'**
  String get wsFailUnsupported;

  /// No description provided for @wsFailNewWindow.
  ///
  /// In en, this message translates to:
  /// **'This app doesn’t support new windows. Not every app does.'**
  String get wsFailNewWindow;

  /// No description provided for @wsFailPermission.
  ///
  /// In en, this message translates to:
  /// **'Not allowed: the computer hasn’t granted keyboard and mouse.'**
  String get wsFailPermission;

  /// No description provided for @wsFailWindowGone.
  ///
  /// In en, this message translates to:
  /// **'That window no longer exists.'**
  String get wsFailWindowGone;

  /// No description provided for @wsFailAppGone.
  ///
  /// In en, this message translates to:
  /// **'That app can’t be found any more.'**
  String get wsFailAppGone;

  /// No description provided for @wsFailSystem.
  ///
  /// In en, this message translates to:
  /// **'The computer’s system refused this. You may need to allow it on the computer first.'**
  String get wsFailSystem;

  /// No description provided for @wsFailInvalid.
  ///
  /// In en, this message translates to:
  /// **'The request wasn’t accepted. Refresh the list and try again.'**
  String get wsFailInvalid;

  /// No description provided for @wsFailBusy.
  ///
  /// In en, this message translates to:
  /// **'The computer is busy. Try again in a moment.'**
  String get wsFailBusy;

  /// No description provided for @wsFailConfirm.
  ///
  /// In en, this message translates to:
  /// **'This needs your confirmation first.'**
  String get wsFailConfirm;

  /// No description provided for @wsFailUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The workspace isn’t available right now. Check the connection.'**
  String get wsFailUnavailable;

  /// No description provided for @wsFailTimeout.
  ///
  /// In en, this message translates to:
  /// **'The computer didn’t answer in time. Try again.'**
  String get wsFailTimeout;

  /// No description provided for @wsFailClipboard.
  ///
  /// In en, this message translates to:
  /// **'The computer hasn’t allowed writing to its clipboard.'**
  String get wsFailClipboard;

  /// No description provided for @wsFailZoom.
  ///
  /// In en, this message translates to:
  /// **'This app can’t be zoomed from here.'**
  String get wsFailZoom;

  /// No description provided for @wsShotTitle.
  ///
  /// In en, this message translates to:
  /// **'Screenshot'**
  String get wsShotTitle;

  /// No description provided for @wsShotToPhone.
  ///
  /// In en, this message translates to:
  /// **'Save to Photos'**
  String get wsShotToPhone;

  /// No description provided for @wsShotToPhoneHint.
  ///
  /// In en, this message translates to:
  /// **'A full-size PNG of this window'**
  String get wsShotToPhoneHint;

  /// No description provided for @wsShotToClipboard.
  ///
  /// In en, this message translates to:
  /// **'Put on the computer’s clipboard'**
  String get wsShotToClipboard;

  /// No description provided for @wsShotToClipboardHint.
  ///
  /// In en, this message translates to:
  /// **'Paste it into any app on the computer'**
  String get wsShotToClipboardHint;

  /// No description provided for @wsShotWorking.
  ///
  /// In en, this message translates to:
  /// **'Taking a screenshot…'**
  String get wsShotWorking;

  /// No description provided for @wsShotSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved to Photos'**
  String get wsShotSaved;

  /// No description provided for @wsShotCopied.
  ///
  /// In en, this message translates to:
  /// **'Put on the computer’s clipboard'**
  String get wsShotCopied;

  /// No description provided for @wsShotNoWindow.
  ///
  /// In en, this message translates to:
  /// **'Choose a window first.'**
  String get wsShotNoWindow;

  /// No description provided for @wsShotFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t take the screenshot.'**
  String get wsShotFailed;

  /// No description provided for @wsShotSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save the screenshot.'**
  String get wsShotSaveFailed;

  /// No description provided for @wsShotNoSpace.
  ///
  /// In en, this message translates to:
  /// **'Not enough storage on this phone.'**
  String get wsShotNoSpace;

  /// No description provided for @wsShotDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Can’t save to Photos'**
  String get wsShotDeniedTitle;

  /// No description provided for @wsShotDeniedIos.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk isn’t allowed to add photos. Open Settings, choose KubeDesk, then Photos, allow adding photos, and try again.'**
  String get wsShotDeniedIos;

  /// No description provided for @wsShotDeniedAndroid.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk isn’t allowed to save to your gallery. Open Settings, choose Apps, then KubeDesk, then Permissions, allow access to photos or storage, and try again.'**
  String get wsShotDeniedAndroid;

  /// Button on the window picture that zooms the app in the window one step (terminals and editors)
  ///
  /// In en, this message translates to:
  /// **'Bigger text'**
  String get wsZoomIn;

  /// Button that zooms the app in the window out one step
  ///
  /// In en, this message translates to:
  /// **'Smaller text'**
  String get wsZoomOut;

  /// Spoken name of the number between the zoom buttons; the level reads like +2, −1 or 0
  ///
  /// In en, this message translates to:
  /// **'Zoom level {level}'**
  String wsZoomLevel(String level);

  /// Menu item of the zoom control: undo every zoom step of this app
  ///
  /// In en, this message translates to:
  /// **'Restore original size'**
  String get wsZoomRestore;

  /// Said once per session when the other computer could not use its virtual display for the workspace and fell back to resizing the window itself
  ///
  /// In en, this message translates to:
  /// **'This computer’s virtual display isn’t available, so windows are resized directly instead.'**
  String get wsVirtualFallback;
}

class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) => <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
