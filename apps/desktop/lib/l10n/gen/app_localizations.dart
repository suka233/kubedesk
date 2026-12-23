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

  /// No description provided for @signInServerNote.
  ///
  /// In en, this message translates to:
  /// **'This is the server from Settings. Change it there if it is not yours.'**
  String get signInServerNote;

  /// Note under the sign-in form: signing in is optional and there is no self-service sign-up.
  ///
  /// In en, this message translates to:
  /// **'Don\'t have an account? KubeDesk servers don\'t offer self-service sign-up. Accounts are created by the server administrator. You can still connect with an ID and password without signing in.'**
  String get signInNoAccountNote;

  /// No description provided for @signInNoServerTitle.
  ///
  /// In en, this message translates to:
  /// **'Set up a server first'**
  String get signInNoServerTitle;

  /// No description provided for @signInNoServerBody.
  ///
  /// In en, this message translates to:
  /// **'Signing in needs the address of your server.'**
  String get signInNoServerBody;

  /// No description provided for @signInOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get signInOpenSettings;

  /// No description provided for @signInHttpTitle.
  ///
  /// In en, this message translates to:
  /// **'This connection does not use https'**
  String get signInHttpTitle;

  /// No description provided for @signInHttpBody.
  ///
  /// In en, this message translates to:
  /// **'Use it only on a local or private network.'**
  String get signInHttpBody;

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
  /// **'Enter the verification code'**
  String get signInCodeTitle;

  /// No description provided for @signInCodeBody.
  ///
  /// In en, this message translates to:
  /// **'{user} uses two-step verification. Open your authenticator app and enter the 6-digit code.'**
  String signInCodeBody(String user);

  /// No description provided for @signInCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Verification code'**
  String get signInCodeLabel;

  /// No description provided for @signInCodeVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify'**
  String get signInCodeVerify;

  /// No description provided for @signInCodeBusy.
  ///
  /// In en, this message translates to:
  /// **'Verifying…'**
  String get signInCodeBusy;

  /// No description provided for @signInErrorCredentialsTitle.
  ///
  /// In en, this message translates to:
  /// **'Wrong user name or password'**
  String get signInErrorCredentialsTitle;

  /// No description provided for @signInErrorCredentialsBody.
  ///
  /// In en, this message translates to:
  /// **'Check them and try again.'**
  String get signInErrorCredentialsBody;

  /// No description provided for @signInErrorCodeTitle.
  ///
  /// In en, this message translates to:
  /// **'The code is wrong or has expired'**
  String get signInErrorCodeTitle;

  /// No description provided for @signInErrorCodeBody.
  ///
  /// In en, this message translates to:
  /// **'Enter the current 6-digit code from your authenticator app.'**
  String get signInErrorCodeBody;

  /// No description provided for @signInErrorNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server'**
  String get signInErrorNetworkTitle;

  /// No description provided for @signInErrorNetworkBody.
  ///
  /// In en, this message translates to:
  /// **'Check your network connection and the server address in Settings.'**
  String get signInErrorNetworkBody;

  /// No description provided for @signInErrorInsecureTitle.
  ///
  /// In en, this message translates to:
  /// **'Signing in over plain http is refused'**
  String get signInErrorInsecureTitle;

  /// No description provided for @signInErrorInsecureBody.
  ///
  /// In en, this message translates to:
  /// **'This server is outside a local or private network. Use an https address instead.'**
  String get signInErrorInsecureBody;

  /// No description provided for @signInChangeServer.
  ///
  /// In en, this message translates to:
  /// **'Change server in Settings'**
  String get signInChangeServer;

  /// No description provided for @signInErrorForbiddenTitle.
  ///
  /// In en, this message translates to:
  /// **'This account can\'t sign in here'**
  String get signInErrorForbiddenTitle;

  /// No description provided for @signInErrorForbiddenBody.
  ///
  /// In en, this message translates to:
  /// **'Ask the administrator of the server for access.'**
  String get signInErrorForbiddenBody;

  /// No description provided for @signInErrorUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign in'**
  String get signInErrorUnknownTitle;

  /// No description provided for @signInErrorUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong ({code}). Try again.'**
  String signInErrorUnknownBody(String code);

  /// No description provided for @accountSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get accountSectionTitle;

  /// No description provided for @accountRestoring.
  ///
  /// In en, this message translates to:
  /// **'Restoring your account…'**
  String get accountRestoring;

  /// No description provided for @accountSignedOutTitle.
  ///
  /// In en, this message translates to:
  /// **'Not signed in'**
  String get accountSignedOutTitle;

  /// No description provided for @accountSignedOutHint.
  ///
  /// In en, this message translates to:
  /// **'Accounts are created by the server administrator. Sign in to see your devices and address books on the home page, and to create guest links.'**
  String get accountSignedOutHint;

  /// No description provided for @accountAdminPill.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get accountAdminPill;

  /// No description provided for @accountTotpPill.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification on'**
  String get accountTotpPill;

  /// No description provided for @accountSignOutAction.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get accountSignOutAction;

  /// No description provided for @accountSigningOut.
  ///
  /// In en, this message translates to:
  /// **'Signing out…'**
  String get accountSigningOut;

  /// No description provided for @accountSignedInToast.
  ///
  /// In en, this message translates to:
  /// **'Signed in as {name}'**
  String accountSignedInToast(String name);

  /// No description provided for @accountSignedOutToast.
  ///
  /// In en, this message translates to:
  /// **'Signed out'**
  String get accountSignedOutToast;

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

  /// No description provided for @accountMenuTooltip.
  ///
  /// In en, this message translates to:
  /// **'Account: {name}'**
  String accountMenuTooltip(String name);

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

  /// No description provided for @twoStepScanBody.
  ///
  /// In en, this message translates to:
  /// **'Scan the QR code with an authenticator app, such as Google Authenticator, Microsoft Authenticator or 1Password.'**
  String get twoStepScanBody;

  /// No description provided for @twoStepManualHint.
  ///
  /// In en, this message translates to:
  /// **'Can\'t scan? In your authenticator app choose “Enter a setup key” and type this key.'**
  String get twoStepManualHint;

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

  /// No description provided for @myDevicesTab.
  ///
  /// In en, this message translates to:
  /// **'My devices'**
  String get myDevicesTab;

  /// No description provided for @addressBookTab.
  ///
  /// In en, this message translates to:
  /// **'Address books'**
  String get addressBookTab;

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

  /// No description provided for @myDevicesRefreshing.
  ///
  /// In en, this message translates to:
  /// **'Refreshing…'**
  String get myDevicesRefreshing;

  /// No description provided for @myDevicesLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading your devices…'**
  String get myDevicesLoading;

  /// No description provided for @myDevicesErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your devices'**
  String get myDevicesErrorTitle;

  /// No description provided for @myDevicesErrorBody.
  ///
  /// In en, this message translates to:
  /// **'Check the connection to the server, then try again.'**
  String get myDevicesErrorBody;

  /// No description provided for @myDevicesEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No devices yet'**
  String get myDevicesEmptyTitle;

  /// No description provided for @myDevicesEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Devices linked to this account appear here.'**
  String get myDevicesEmptyBody;

  /// No description provided for @myDevicesThisComputer.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get myDevicesThisComputer;

  /// No description provided for @myDevicesThisComputerTip.
  ///
  /// In en, this message translates to:
  /// **'This is the computer you are using.'**
  String get myDevicesThisComputerTip;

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

  /// No description provided for @myDevicesOfflineTip.
  ///
  /// In en, this message translates to:
  /// **'Device is offline'**
  String get myDevicesOfflineTip;

  /// No description provided for @myDevicesLastSeen.
  ///
  /// In en, this message translates to:
  /// **'Last seen {time}'**
  String myDevicesLastSeen(String time);

  /// No description provided for @myDevicesConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get myDevicesConnect;

  /// No description provided for @myDevicesShowAll.
  ///
  /// In en, this message translates to:
  /// **'Show all {count}'**
  String myDevicesShowAll(int count);

  /// No description provided for @myDevicesShowLess.
  ///
  /// In en, this message translates to:
  /// **'Show less'**
  String get myDevicesShowLess;

  /// No description provided for @addressBookSelect.
  ///
  /// In en, this message translates to:
  /// **'Choose address book'**
  String get addressBookSelect;

  /// No description provided for @addressBookNew.
  ///
  /// In en, this message translates to:
  /// **'New address book'**
  String get addressBookNew;

  /// No description provided for @addressBookNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get addressBookNameLabel;

  /// No description provided for @addressBookNameHint.
  ///
  /// In en, this message translates to:
  /// **'For example, Office'**
  String get addressBookNameHint;

  /// No description provided for @addressBookNameRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter a name.'**
  String get addressBookNameRequired;

  /// No description provided for @addressBookCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get addressBookCreate;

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
  /// **'The address book and its entries are removed from your account. The devices themselves are not affected.'**
  String get addressBookDeleteBody;

  /// No description provided for @addressBookNoBooksTitle.
  ///
  /// In en, this message translates to:
  /// **'No address books yet'**
  String get addressBookNoBooksTitle;

  /// No description provided for @addressBookNoBooksBody.
  ///
  /// In en, this message translates to:
  /// **'Group the devices you use often, then connect with one click.'**
  String get addressBookNoBooksBody;

  /// No description provided for @addressBookCreateFirst.
  ///
  /// In en, this message translates to:
  /// **'Create address book'**
  String get addressBookCreateFirst;

  /// No description provided for @addressBookEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'This address book has no devices yet'**
  String get addressBookEmptyTitle;

  /// No description provided for @addressBookEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Add a device ID to keep it at hand.'**
  String get addressBookEmptyBody;

  /// No description provided for @addressBookLoadErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the address books'**
  String get addressBookLoadErrorTitle;

  /// No description provided for @addressBookAddDevice.
  ///
  /// In en, this message translates to:
  /// **'Add device'**
  String get addressBookAddDevice;

  /// No description provided for @addressBookAddAction.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get addressBookAddAction;

  /// No description provided for @addressBookEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit device'**
  String get addressBookEditTitle;

  /// No description provided for @addressBookEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get addressBookEdit;

  /// No description provided for @addressBookRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get addressBookRemove;

  /// No description provided for @addressBookRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove “{name}”?'**
  String addressBookRemoveTitle(String name);

  /// No description provided for @addressBookRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'It is removed from this address book only. The device itself is not affected.'**
  String get addressBookRemoveBody;

  /// No description provided for @addressBookMore.
  ///
  /// In en, this message translates to:
  /// **'More actions'**
  String get addressBookMore;

  /// No description provided for @addressBookConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get addressBookConnect;

  /// No description provided for @addressBookDeviceIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Device ID'**
  String get addressBookDeviceIdLabel;

  /// No description provided for @addressBookDeviceIdRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter the device ID.'**
  String get addressBookDeviceIdRequired;

  /// No description provided for @addressBookAliasLabel.
  ///
  /// In en, this message translates to:
  /// **'Alias (optional)'**
  String get addressBookAliasLabel;

  /// No description provided for @addressBookTagsLabel.
  ///
  /// In en, this message translates to:
  /// **'Tags (optional)'**
  String get addressBookTagsLabel;

  /// No description provided for @addressBookTagsHint.
  ///
  /// In en, this message translates to:
  /// **'Separate with commas, e.g. work, windows'**
  String get addressBookTagsHint;

  /// No description provided for @addressBookNoteLabel.
  ///
  /// In en, this message translates to:
  /// **'Note (optional)'**
  String get addressBookNoteLabel;

  /// No description provided for @addressBookNoPasswords.
  ///
  /// In en, this message translates to:
  /// **'Passwords are never saved in address books.'**
  String get addressBookNoPasswords;

  /// No description provided for @addressBookExists.
  ///
  /// In en, this message translates to:
  /// **'This device is already in the address book.'**
  String get addressBookExists;

  /// No description provided for @addressBookInvalid.
  ///
  /// In en, this message translates to:
  /// **'Check the details and try again.'**
  String get addressBookInvalid;

  /// No description provided for @addressBookFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t update the address book. Try again.'**
  String get addressBookFailed;

  /// No description provided for @annotateEntry.
  ///
  /// In en, this message translates to:
  /// **'Annotate'**
  String get annotateEntry;

  /// No description provided for @annotateEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Draw on the other screen to show what you mean'**
  String get annotateEntryHint;

  /// No description provided for @annotateExit.
  ///
  /// In en, this message translates to:
  /// **'Close annotation'**
  String get annotateExit;

  /// No description provided for @annotateExitHint.
  ///
  /// In en, this message translates to:
  /// **'Your marks go away and the mouse controls the other computer again'**
  String get annotateExitHint;

  /// No description provided for @annotateUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The other side cannot take annotations right now. Try again in a moment.'**
  String get annotateUnavailable;

  /// No description provided for @annotateBarLabel.
  ///
  /// In en, this message translates to:
  /// **'Annotation tools'**
  String get annotateBarLabel;

  /// No description provided for @annotateToolPen.
  ///
  /// In en, this message translates to:
  /// **'Pen'**
  String get annotateToolPen;

  /// No description provided for @annotateToolHighlighter.
  ///
  /// In en, this message translates to:
  /// **'Highlighter'**
  String get annotateToolHighlighter;

  /// No description provided for @annotateToolArrow.
  ///
  /// In en, this message translates to:
  /// **'Arrow'**
  String get annotateToolArrow;

  /// No description provided for @annotateToolRectangle.
  ///
  /// In en, this message translates to:
  /// **'Rectangle'**
  String get annotateToolRectangle;

  /// No description provided for @annotateToolEraser.
  ///
  /// In en, this message translates to:
  /// **'Eraser'**
  String get annotateToolEraser;

  /// No description provided for @annotateToolEraserHint.
  ///
  /// In en, this message translates to:
  /// **'Removes the whole stroke it touches'**
  String get annotateToolEraserHint;

  /// No description provided for @annotateClear.
  ///
  /// In en, this message translates to:
  /// **'Clear whiteboard'**
  String get annotateClear;

  /// No description provided for @annotateClearHint.
  ///
  /// In en, this message translates to:
  /// **'Removes every mark on the other screen, including other people\'s'**
  String get annotateClearHint;

  /// No description provided for @annotateClearMenu.
  ///
  /// In en, this message translates to:
  /// **'Clear ink'**
  String get annotateClearMenu;

  /// No description provided for @annotateClearMenuHint.
  ///
  /// In en, this message translates to:
  /// **'Clear your own ink or everyone\'s'**
  String get annotateClearMenuHint;

  /// No description provided for @annotateClearMine.
  ///
  /// In en, this message translates to:
  /// **'Clear my ink'**
  String get annotateClearMine;

  /// No description provided for @annotateClearMineHint.
  ///
  /// In en, this message translates to:
  /// **'Removes only what you drew'**
  String get annotateClearMineHint;

  /// No description provided for @annotateClearAll.
  ///
  /// In en, this message translates to:
  /// **'Clear all ink'**
  String get annotateClearAll;

  /// No description provided for @annotateClearAllHint.
  ///
  /// In en, this message translates to:
  /// **'Removes everyone\'s ink, including other people\'s'**
  String get annotateClearAllHint;

  /// No description provided for @annotateClearAllOther.
  ///
  /// In en, this message translates to:
  /// **'Only {name}, who is operating, and this computer can clear all ink'**
  String annotateClearAllOther(String name);

  /// No description provided for @annotateClearAllLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer is in use. Only it can clear all ink'**
  String get annotateClearAllLocal;

  /// No description provided for @annotateClearAllIdle.
  ///
  /// In en, this message translates to:
  /// **'Nobody is operating. Take control to clear all ink'**
  String get annotateClearAllIdle;

  /// No description provided for @annotateColorMine.
  ///
  /// In en, this message translates to:
  /// **'My color'**
  String get annotateColorMine;

  /// No description provided for @annotateColorRed.
  ///
  /// In en, this message translates to:
  /// **'Red'**
  String get annotateColorRed;

  /// No description provided for @annotateColorYellow.
  ///
  /// In en, this message translates to:
  /// **'Yellow'**
  String get annotateColorYellow;

  /// No description provided for @annotateColorGreen.
  ///
  /// In en, this message translates to:
  /// **'Green'**
  String get annotateColorGreen;

  /// No description provided for @annotateColorBlue.
  ///
  /// In en, this message translates to:
  /// **'Blue'**
  String get annotateColorBlue;

  /// No description provided for @annotateColorWhite.
  ///
  /// In en, this message translates to:
  /// **'White'**
  String get annotateColorWhite;

  /// No description provided for @annotateWidthThin.
  ///
  /// In en, this message translates to:
  /// **'Thin'**
  String get annotateWidthThin;

  /// No description provided for @annotateWidthMedium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get annotateWidthMedium;

  /// No description provided for @annotateWidthThick.
  ///
  /// In en, this message translates to:
  /// **'Thick'**
  String get annotateWidthThick;

  /// No description provided for @annotateFade.
  ///
  /// In en, this message translates to:
  /// **'Fade after {seconds} s'**
  String annotateFade(int seconds);

  /// No description provided for @annotateFadeHint.
  ///
  /// In en, this message translates to:
  /// **'A mark disappears by itself {seconds} seconds after you finish it'**
  String annotateFadeHint(int seconds);

  /// No description provided for @annotateCloseLabel.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get annotateCloseLabel;

  /// No description provided for @annotateCloseTip.
  ///
  /// In en, this message translates to:
  /// **'Close annotation and remove your marks (Esc)'**
  String get annotateCloseTip;

  /// No description provided for @annotateNoticeCleared.
  ///
  /// In en, this message translates to:
  /// **'The other side cleared the whiteboard. Annotation is closed.'**
  String get annotateNoticeCleared;

  /// No description provided for @annotateNoticeClosed.
  ///
  /// In en, this message translates to:
  /// **'The other side closed annotation, so it is closed here too.'**
  String get annotateNoticeClosed;

  /// No description provided for @annotateNoticeRevoked.
  ///
  /// In en, this message translates to:
  /// **'You are no longer allowed to annotate. Annotation is closed.'**
  String get annotateNoticeRevoked;

  /// No description provided for @annotateNoticeFailed.
  ///
  /// In en, this message translates to:
  /// **'Your marks could not be sent, so the other side may not see them.'**
  String get annotateNoticeFailed;

  /// No description provided for @annotateNoticeClearDenied.
  ///
  /// In en, this message translates to:
  /// **'Only whoever is operating, and this computer, can clear all ink.'**
  String get annotateNoticeClearDenied;

  /// No description provided for @annotateNoticeDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get annotateNoticeDismiss;

  /// No description provided for @inkClearedAll.
  ///
  /// In en, this message translates to:
  /// **'{name} cleared all ink'**
  String inkClearedAll(String name);

  /// No description provided for @hostAnnotationTitle.
  ///
  /// In en, this message translates to:
  /// **'{name} is annotating'**
  String hostAnnotationTitle(String name);

  /// No description provided for @hostAnnotationTitleMany.
  ///
  /// In en, this message translates to:
  /// **'{name} and {others} more are annotating'**
  String hostAnnotationTitleMany(String name, int others);

  /// No description provided for @hostAnnotationHint.
  ///
  /// In en, this message translates to:
  /// **'Their marks show on this screen. Clicks go through them.'**
  String get hostAnnotationHint;

  /// No description provided for @hostAnnotationClear.
  ///
  /// In en, this message translates to:
  /// **'Clear everyone\'s ink'**
  String get hostAnnotationClear;

  /// No description provided for @hostAnnotationClearHint.
  ///
  /// In en, this message translates to:
  /// **'Removes everyone\'s ink from this screen. They can keep drawing.'**
  String get hostAnnotationClearHint;

  /// No description provided for @hostAnnotationClearShort.
  ///
  /// In en, this message translates to:
  /// **'Clear all'**
  String get hostAnnotationClearShort;

  /// No description provided for @hostAnnotationClose.
  ///
  /// In en, this message translates to:
  /// **'Close annotation'**
  String get hostAnnotationClose;

  /// No description provided for @hostAnnotationCloseShort.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get hostAnnotationCloseShort;

  /// No description provided for @hostAnnotationCloseHint.
  ///
  /// In en, this message translates to:
  /// **'Removes everyone\'s ink and stops annotation in the connections running now. A new connection asks again.'**
  String get hostAnnotationCloseHint;

  /// No description provided for @hostAnnotationFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Try again.'**
  String get hostAnnotationFailed;

  /// File count while dragging files onto a remote application
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Drop 1 item} other{Drop {count} items}}'**
  String appFilesDropCount(int count);

  /// Why a remote app window cannot accept this file drop
  ///
  /// In en, this message translates to:
  /// **'File drop needs remote input, file and clipboard access.'**
  String get appFilesDropDenied;

  /// Why a remote app window cannot accept this file drop, naming the permissions the other computer has not granted (joined by the next entry)
  ///
  /// In en, this message translates to:
  /// **'The other computer has not allowed {missing}, so files cannot be dropped here.'**
  String appFilesDropMissing(String missing);

  /// Goes between the names of the permissions in the sentence that says what is missing for a file drop
  ///
  /// In en, this message translates to:
  /// **', '**
  String get appFilesDropJoin;

  /// Progress hint after dropping files in a remote application
  ///
  /// In en, this message translates to:
  /// **'Sending files…'**
  String get appFilesUploading;

  /// Result after the remote host injected the paste shortcut
  ///
  /// In en, this message translates to:
  /// **'Files pasted into the remote app.'**
  String get appFilesPasted;

  /// Error after attempting to paste a file selection
  ///
  /// In en, this message translates to:
  /// **'Could not paste the dropped files.'**
  String get appFilesDropFailed;

  /// Small label next to the title of the window of a remote app that is in front on the other computer, in the list of windows to open and in the menu of the capsule
  ///
  /// In en, this message translates to:
  /// **'In front'**
  String get appWindowFrontmost;

  /// Stands in the place of the title of a window of a remote app that has none
  ///
  /// In en, this message translates to:
  /// **'Untitled window'**
  String get appWindowUntitled;

  /// Title of the dialog that asks which windows of a remote app to open on this computer. It comes up where the app has more than one window
  ///
  /// In en, this message translates to:
  /// **'Choose windows to open'**
  String get windowPickerTitle;

  /// First line of the dialog that asks which windows of a remote app to open. {app} is the name of the app
  ///
  /// In en, this message translates to:
  /// **'Choose which {app} windows to open here. The ones you leave out stay where they are on the other computer.'**
  String windowPickerIntro(String app);

  /// First entry of the list of windows to open: the app is asked for a new window on the other computer, instead of one of those it has
  ///
  /// In en, this message translates to:
  /// **'Open a new window'**
  String get windowPickerNewWindow;

  /// Second line of the entry that opens a new window: it says that the windows the app already has on the other computer are not moved
  ///
  /// In en, this message translates to:
  /// **'Created on the other computer. The windows it already has stay where they are.'**
  String get windowPickerNewWindowHint;

  /// Heading above the windows the app already has, in the dialog that asks which windows of a remote app to open. Choosing a new window instead takes the choice off all of them
  ///
  /// In en, this message translates to:
  /// **'Windows on the other computer (any number)'**
  String get windowPickerExisting;

  /// Check box of the dialog that asks which windows of a remote app to open: the next time this app is opened from this device, the dialog does not come up
  ///
  /// In en, this message translates to:
  /// **'Remember my choice'**
  String get windowPickerRemember;

  /// Button of the dialog that asks which windows of a remote app to open: opens the chosen ones
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get windowPickerOpen;

  /// Shown in the list of windows to open where the app has none and cannot make one
  ///
  /// In en, this message translates to:
  /// **'No windows to open'**
  String get windowPickerEmptyTitle;

  /// Second line of the empty state of the list of windows to open
  ///
  /// In en, this message translates to:
  /// **'The app has no window open on the other computer.'**
  String get windowPickerEmptyBody;

  /// Accessible name of what stands in the place of the picture of a window of a remote app while it has not come yet. {app} is the name of the app
  ///
  /// In en, this message translates to:
  /// **'Opening a window of {app}'**
  String appWindowOpeningLabel(String app);

  /// Extra line shown under the progress bar of a window of a remote app that has had no picture for a few seconds
  ///
  /// In en, this message translates to:
  /// **'The other computer is slow to respond. Waiting for the picture…'**
  String get appWindowOpeningSlow;

  /// Heading shown in the place of the picture of a window of a remote app that could not be opened. The reason is shown under it, with a button to try again
  ///
  /// In en, this message translates to:
  /// **'This window could not be opened'**
  String get appWindowOpeningFailed;

  /// Menu entry of the capsule: the app is asked for a new window on the other computer
  ///
  /// In en, this message translates to:
  /// **'Open a new window'**
  String get appIslandNewWindow;

  /// Tooltip of the menu entry that opens a new window of the app
  ///
  /// In en, this message translates to:
  /// **'Creates a window on the other computer and brings it here. The windows it already has stay where they are.'**
  String get appIslandNewWindowHint;

  /// Menu entry of the capsule that opens a list of the windows the app has on the other computer and that are not open here. {count} is how many
  ///
  /// In en, this message translates to:
  /// **'Other windows ({count})'**
  String appIslandOtherWindows(int count);

  /// Short note at the bottom of a remote app's window when asking for one more window of the app (from the menu of the capsule) did not work. {reason} says why
  ///
  /// In en, this message translates to:
  /// **'Could not open the window: {reason}'**
  String appWindowOpenFailed(String reason);

  /// Short note at the bottom of a remote app's window while the other computer is asked for one more window of the app and has not answered yet
  ///
  /// In en, this message translates to:
  /// **'Opening the window…'**
  String get appWindowOpeningMore;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed: the other computer no longer has the window's stream
  ///
  /// In en, this message translates to:
  /// **'This window could not be found'**
  String get appWindowFailNotFound;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed: the other computer could not capture the window
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot capture this window'**
  String get appWindowFailCapture;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed: the other computer could not encode the window's picture
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot encode this window'**
  String get appWindowFailEncode;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed: this computer could not decode it
  ///
  /// In en, this message translates to:
  /// **'The picture of this window cannot be decoded here'**
  String get appWindowFailDecode;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed: this computer has no texture to draw it on
  ///
  /// In en, this message translates to:
  /// **'The picture of this window cannot be shown'**
  String get appWindowFailTexture;

  /// Reason shown in the place of the picture of a remote app's window whose picture failed, for a failure that has no words of its own
  ///
  /// In en, this message translates to:
  /// **'The picture of this window is not available right now'**
  String get appWindowFailUnavailable;

  /// Accessible name of the small black capsule at the top of a remote app's window: it says how the picture is coming in, and holds the buttons to minimize, maximize, close the window and open its menu
  ///
  /// In en, this message translates to:
  /// **'Window controls'**
  String get appIslandLabel;

  /// Status in the capsule while the window has the keyboard and its picture comes in at the full rate. {fps} is the number of pictures a second
  ///
  /// In en, this message translates to:
  /// **'{fps} fps · Sharp'**
  String appIslandStatusSharp(int fps);

  /// Status in the capsule while another window has the keyboard, so the picture of this one comes in at a lower rate to leave the bandwidth to that one
  ///
  /// In en, this message translates to:
  /// **'{fps} fps · Background'**
  String appIslandStatusBackground(int fps);

  /// Status in the capsule while the window is minimized or covered all over, so that hardly any picture comes in
  ///
  /// In en, this message translates to:
  /// **'{fps} fps · Hidden'**
  String appIslandStatusHidden(int fps);

  /// Status in the capsule of a remote app's window that has not had its first picture yet: it says so instead of the rate the pictures come in at
  ///
  /// In en, this message translates to:
  /// **'Waiting for picture'**
  String get appIslandStatusWaiting;

  /// Status in the capsule of a remote app's window whose picture failed on the way and has not come back
  ///
  /// In en, this message translates to:
  /// **'No picture'**
  String get appIslandStatusNoPicture;

  /// Status in the capsule of the window in front while the connection is slow to answer, instead of the rate the pictures come in at
  ///
  /// In en, this message translates to:
  /// **'Poor connection'**
  String get appIslandStatusPoor;

  /// Status in the capsule while the connection was lost and is being restored
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get appIslandStatusReconnecting;

  /// Status in the capsule after the session has ended
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get appIslandStatusLost;

  /// Tooltip of the capsule, or of the thin bar, while it is collapsed. In the bar style the status is on the line above it
  ///
  /// In en, this message translates to:
  /// **'Hold to move the window, click to expand'**
  String get appIslandHintMove;

  /// The same in full screen, where the window cannot be moved
  ///
  /// In en, this message translates to:
  /// **'Click to expand'**
  String get appIslandHintClick;

  /// Tooltip of the capsule beside its buttons, once it is expanded
  ///
  /// In en, this message translates to:
  /// **'Hold to move the window, double-click to maximize'**
  String get appIslandHintMaximize;

  /// The same where the window is maximized
  ///
  /// In en, this message translates to:
  /// **'Hold to move the window, double-click to restore'**
  String get appIslandHintRestore;

  /// Name of the button of the capsule that opens its menu
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get appIslandMore;

  /// Second line of the tooltip of the button that opens the menu of the capsule
  ///
  /// In en, this message translates to:
  /// **'Press Ctrl+Alt+Shift+T to open this menu from the keyboard.'**
  String get appIslandMoreHint;

  /// Second line of the tooltip of the close button of a remote app's window, below "Close window": it says that the app is not quit
  ///
  /// In en, this message translates to:
  /// **'Only closes this window. The app keeps running on the other computer.'**
  String get appIslandCloseHint;

  /// Menu entry of the capsule: asks the other computer to send the whole picture of the window again
  ///
  /// In en, this message translates to:
  /// **'Refresh picture'**
  String get appIslandRefresh;

  /// No description provided for @appIslandRefreshHint.
  ///
  /// In en, this message translates to:
  /// **'Ask the other computer to send the whole picture again.'**
  String get appIslandRefreshHint;

  /// Menu entry of the capsule, and title of the setting: how the control at the top of a remote app's window looks while it is collapsed
  ///
  /// In en, this message translates to:
  /// **'Island style'**
  String get appIslandStyle;

  /// A black capsule with the status in words
  ///
  /// In en, this message translates to:
  /// **'Capsule'**
  String get appIslandStyleCapsule;

  /// A thin translucent bar without words, which tells the status by its colour and shape
  ///
  /// In en, this message translates to:
  /// **'Thin bar'**
  String get appIslandStyleBar;

  /// Menu entry of the capsule that opens the choice of the side of the window it sits on
  ///
  /// In en, this message translates to:
  /// **'Island position'**
  String get appIslandPosition;

  /// No description provided for @appIslandDockLeft.
  ///
  /// In en, this message translates to:
  /// **'Left'**
  String get appIslandDockLeft;

  /// No description provided for @appIslandDockCenter.
  ///
  /// In en, this message translates to:
  /// **'Center'**
  String get appIslandDockCenter;

  /// No description provided for @appIslandDockRight.
  ///
  /// In en, this message translates to:
  /// **'Right'**
  String get appIslandDockRight;

  /// Menu entry of the capsule: closes every window of this remote app on this computer. The app is not quit
  ///
  /// In en, this message translates to:
  /// **'Close all {app} windows'**
  String appIslandCloseAll(String app);

  /// No description provided for @appIslandCloseAllHint.
  ///
  /// In en, this message translates to:
  /// **'Closes every window of this app here. The app keeps running on the other computer, and its windows go back to its screen.'**
  String get appIslandCloseAllHint;

  /// Menu entry of the capsule, in red: quits the app on the other computer for real
  ///
  /// In en, this message translates to:
  /// **'Quit {app}'**
  String appIslandQuit(String app);

  /// No description provided for @appIslandQuitHint.
  ///
  /// In en, this message translates to:
  /// **'Quits the app on the other computer, as Cmd+Q does there. If there is unsaved work, the app asks about it itself.'**
  String get appIslandQuitHint;

  /// In the menu of the capsule, next to the path and the delay of the connection: how many pictures a second of this window really come in. A window whose content does not move is sent a picture only when it changes, so this can be small while the picture is fine
  ///
  /// In en, this message translates to:
  /// **'Actual {fps} fps'**
  String appIslandMeasuredFps(int fps);

  /// No description provided for @sessionPermView.
  ///
  /// In en, this message translates to:
  /// **'View screen'**
  String get sessionPermView;

  /// No description provided for @sessionPermInput.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse'**
  String get sessionPermInput;

  /// No description provided for @sessionPermClipboardRead.
  ///
  /// In en, this message translates to:
  /// **'Read clipboard'**
  String get sessionPermClipboardRead;

  /// No description provided for @sessionPermClipboardWrite.
  ///
  /// In en, this message translates to:
  /// **'Write clipboard'**
  String get sessionPermClipboardWrite;

  /// No description provided for @sessionPermFileRead.
  ///
  /// In en, this message translates to:
  /// **'Read files'**
  String get sessionPermFileRead;

  /// No description provided for @sessionPermFileWrite.
  ///
  /// In en, this message translates to:
  /// **'Write files'**
  String get sessionPermFileWrite;

  /// No description provided for @sessionPermAnnotation.
  ///
  /// In en, this message translates to:
  /// **'Annotations'**
  String get sessionPermAnnotation;

  /// No description provided for @sessionPermAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get sessionPermAudio;

  /// No description provided for @sessionPermRestart.
  ///
  /// In en, this message translates to:
  /// **'Lock, sign out, restart'**
  String get sessionPermRestart;

  /// No description provided for @sessionPermPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode'**
  String get sessionPermPrivacy;

  /// No description provided for @sessionPermChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get sessionPermChat;

  /// No description provided for @sessionPermTerminal.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get sessionPermTerminal;

  /// No description provided for @sessionPermTunnel.
  ///
  /// In en, this message translates to:
  /// **'Port forwarding'**
  String get sessionPermTunnel;

  /// No description provided for @cameraMenuEntry.
  ///
  /// In en, this message translates to:
  /// **'View camera'**
  String get cameraMenuEntry;

  /// No description provided for @cameraMenuEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Look at a camera of the other computer in a tab of its own.'**
  String get cameraMenuEntryHint;

  /// No description provided for @cameraMenuEntryOpen.
  ///
  /// In en, this message translates to:
  /// **'The camera is open in its own tab. Press to go there.'**
  String get cameraMenuEntryOpen;

  /// No description provided for @cameraTabTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera · {name}'**
  String cameraTabTitle(String name);

  /// No description provided for @cameraDeviceFallback.
  ///
  /// In en, this message translates to:
  /// **'Camera {number}'**
  String cameraDeviceFallback(int number);

  /// No description provided for @cameraPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera of {name}'**
  String cameraPickerTitle(String name);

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

  /// No description provided for @cameraPageEndedTitle.
  ///
  /// In en, this message translates to:
  /// **'The connection ended'**
  String get cameraPageEndedTitle;

  /// No description provided for @cameraPageEndedBody.
  ///
  /// In en, this message translates to:
  /// **'The camera cannot be seen any more. You can close this tab.'**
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

  /// No description provided for @chatComposerShortcut.
  ///
  /// In en, this message translates to:
  /// **'Enter to send, Shift+Enter for a new line'**
  String get chatComposerShortcut;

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

  /// No description provided for @chatIncomingPreview.
  ///
  /// In en, this message translates to:
  /// **'{name}: {text}'**
  String chatIncomingPreview(String name, String text);

  /// No description provided for @chatIncomingOpen.
  ///
  /// In en, this message translates to:
  /// **'Open chat'**
  String get chatIncomingOpen;

  /// No description provided for @chatGroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Group chat'**
  String get chatGroupTitle;

  /// No description provided for @chatGroupLabel.
  ///
  /// In en, this message translates to:
  /// **'Group chat, {count, plural, =1{1 person} other{{count} people}}'**
  String chatGroupLabel(int count);

  /// No description provided for @chatGroupEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Messages here go to everyone connected to this computer.'**
  String get chatGroupEmptyBody;

  /// No description provided for @chatBeforeJoin.
  ///
  /// In en, this message translates to:
  /// **'Messages from before you joined are not shown'**
  String get chatBeforeJoin;

  /// No description provided for @chatRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Sending too fast. Try again in a moment.'**
  String get chatRateLimited;

  /// No description provided for @collabButtonLabel.
  ///
  /// In en, this message translates to:
  /// **'Participants'**
  String get collabButtonLabel;

  /// No description provided for @collabButtonTip.
  ///
  /// In en, this message translates to:
  /// **'Participants: {count}\nYou are the first avatar'**
  String collabButtonTip(int count);

  /// No description provided for @collabPanelTitle.
  ///
  /// In en, this message translates to:
  /// **'Collaboration · {count, plural, =1{1 person} other{{count} people}}'**
  String collabPanelTitle(int count);

  /// No description provided for @collabYouTag.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get collabYouTag;

  /// No description provided for @collabRoleOperating.
  ///
  /// In en, this message translates to:
  /// **'Operating'**
  String get collabRoleOperating;

  /// No description provided for @collabRoleLocked.
  ///
  /// In en, this message translates to:
  /// **'Locked control'**
  String get collabRoleLocked;

  /// No description provided for @collabRoleViewing.
  ///
  /// In en, this message translates to:
  /// **'Viewing'**
  String get collabRoleViewing;

  /// No description provided for @collabRoleLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get collabRoleLocal;

  /// No description provided for @collabRoleLocalOperating.
  ///
  /// In en, this message translates to:
  /// **'This computer · operating'**
  String get collabRoleLocalOperating;

  /// No description provided for @collabRoleAgent.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get collabRoleAgent;

  /// No description provided for @collabRoleAgentOperating.
  ///
  /// In en, this message translates to:
  /// **'Agent · operating'**
  String get collabRoleAgentOperating;

  /// No description provided for @collabRoleRequesting.
  ///
  /// In en, this message translates to:
  /// **'Asking for control'**
  String get collabRoleRequesting;

  /// No description provided for @collabAvatarLabel.
  ///
  /// In en, this message translates to:
  /// **'{name}, {role}'**
  String collabAvatarLabel(String name, String role);

  /// No description provided for @collabStackLabel.
  ///
  /// In en, this message translates to:
  /// **'Participants: {names}'**
  String collabStackLabel(String names);

  /// No description provided for @collabStackMore.
  ///
  /// In en, this message translates to:
  /// **'and {count} more'**
  String collabStackMore(int count);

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
  /// **'This computer is in use'**
  String get collabStatusLocal;

  /// No description provided for @collabMineLocked.
  ///
  /// In en, this message translates to:
  /// **'You locked your control'**
  String get collabMineLocked;

  /// No description provided for @collabLockMine.
  ///
  /// In en, this message translates to:
  /// **'Lock my control'**
  String get collabLockMine;

  /// No description provided for @collabUnlockMine.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get collabUnlockMine;

  /// No description provided for @collabGiveBack.
  ///
  /// In en, this message translates to:
  /// **'Give control back'**
  String get collabGiveBack;

  /// No description provided for @collabRequest.
  ///
  /// In en, this message translates to:
  /// **'Request control'**
  String get collabRequest;

  /// No description provided for @collabTakeControl.
  ///
  /// In en, this message translates to:
  /// **'Take control'**
  String get collabTakeControl;

  /// No description provided for @collabCancelRequest.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get collabCancelRequest;

  /// No description provided for @collabWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to agree…'**
  String collabWaiting(String name);

  /// No description provided for @collabHintMineAuto.
  ///
  /// In en, this message translates to:
  /// **'You are operating. Others can take over once you pause.'**
  String get collabHintMineAuto;

  /// No description provided for @collabHintMineLocked.
  ///
  /// In en, this message translates to:
  /// **'Your control is locked. Others can only ask you for it.'**
  String get collabHintMineLocked;

  /// No description provided for @collabHintOperatorAuto.
  ///
  /// In en, this message translates to:
  /// **'Once they pause, click the picture to take over.'**
  String get collabHintOperatorAuto;

  /// No description provided for @collabHintLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control. They have to agree before you can operate.'**
  String collabHintLocked(String name);

  /// No description provided for @collabHintLocal.
  ///
  /// In en, this message translates to:
  /// **'The person at this computer is using it. Remote control is paused and resumes once they stop.'**
  String get collabHintLocal;

  /// No description provided for @collabHintIdle.
  ///
  /// In en, this message translates to:
  /// **'Nobody is operating right now.'**
  String get collabHintIdle;

  /// No description provided for @collabHintNoInput.
  ///
  /// In en, this message translates to:
  /// **'You can watch and point, but not operate.'**
  String get collabHintNoInput;

  /// No description provided for @collabActionFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Try again.'**
  String get collabActionFailed;

  /// No description provided for @collabRequestCard.
  ///
  /// In en, this message translates to:
  /// **'{name} requests control'**
  String collabRequestCard(String name);

  /// No description provided for @collabRequestCardHint.
  ///
  /// In en, this message translates to:
  /// **'If you allow it, you stop operating.'**
  String get collabRequestCardHint;

  /// No description provided for @collabAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get collabAllow;

  /// No description provided for @collabDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get collabDecline;

  /// No description provided for @collabRequestRejected.
  ///
  /// In en, this message translates to:
  /// **'{name} declined your request'**
  String collabRequestRejected(String name);

  /// No description provided for @collabYouAreOperating.
  ///
  /// In en, this message translates to:
  /// **'You are operating now'**
  String get collabYouAreOperating;

  /// No description provided for @collabJoinedOne.
  ///
  /// In en, this message translates to:
  /// **'{name} joined'**
  String collabJoinedOne(String name);

  /// No description provided for @collabJoinedTwo.
  ///
  /// In en, this message translates to:
  /// **'{first} and {second} joined'**
  String collabJoinedTwo(String first, String second);

  /// No description provided for @collabJoinedMany.
  ///
  /// In en, this message translates to:
  /// **'{first}, {second} and {rest, plural, =1{1 other} other{{rest} others}} joined'**
  String collabJoinedMany(String first, String second, int rest);

  /// No description provided for @collabLeftOne.
  ///
  /// In en, this message translates to:
  /// **'{name} left'**
  String collabLeftOne(String name);

  /// No description provided for @collabLeftTwo.
  ///
  /// In en, this message translates to:
  /// **'{first} and {second} left'**
  String collabLeftTwo(String first, String second);

  /// No description provided for @collabLeftMany.
  ///
  /// In en, this message translates to:
  /// **'{first}, {second} and {rest, plural, =1{1 other} other{{rest} others}} left'**
  String collabLeftMany(String first, String second, int rest);

  /// No description provided for @collabBlockedOperating.
  ///
  /// In en, this message translates to:
  /// **'{name} is operating · click after they pause to take over'**
  String collabBlockedOperating(String name);

  /// No description provided for @collabBlockedLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer is in use · click after they pause to take over'**
  String get collabBlockedLocal;

  /// No description provided for @collabBlockedLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control'**
  String collabBlockedLocked(String name);

  /// No description provided for @collabBlockedWaiting.
  ///
  /// In en, this message translates to:
  /// **'Request sent'**
  String get collabBlockedWaiting;

  /// No description provided for @collabPointerOnDisplay.
  ///
  /// In en, this message translates to:
  /// **'{name} on display {number}'**
  String collabPointerOnDisplay(String name, int number);

  /// No description provided for @collabCursorOwnerLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get collabCursorOwnerLocal;

  /// No description provided for @collabRestrictedWhy.
  ///
  /// In en, this message translates to:
  /// **'While several people are connected, whoever is operating uses this.'**
  String get collabRestrictedWhy;

  /// No description provided for @collabPowerOthers.
  ///
  /// In en, this message translates to:
  /// **'This disconnects {count, plural, =1{1 other person} other{{count} other people}}.'**
  String collabPowerOthers(int count);

  /// No description provided for @collabActionMatchWindow.
  ///
  /// In en, this message translates to:
  /// **'{name} changed window matching'**
  String collabActionMatchWindow(String name);

  /// No description provided for @collabActionVirtualDisplay.
  ///
  /// In en, this message translates to:
  /// **'{name} changed the virtual displays'**
  String collabActionVirtualDisplay(String name);

  /// No description provided for @collabActionSwitchDirection.
  ///
  /// In en, this message translates to:
  /// **'{name} swapped the control direction'**
  String collabActionSwitchDirection(String name);

  /// No description provided for @collabActionLockScreen.
  ///
  /// In en, this message translates to:
  /// **'{name} locked the screen'**
  String collabActionLockScreen(String name);

  /// No description provided for @collabActionLogout.
  ///
  /// In en, this message translates to:
  /// **'{name} signed the computer out'**
  String collabActionLogout(String name);

  /// No description provided for @collabActionRestart.
  ///
  /// In en, this message translates to:
  /// **'{name} restarted the computer'**
  String collabActionRestart(String name);

  /// No description provided for @hostCollabReclaim.
  ///
  /// In en, this message translates to:
  /// **'Take back'**
  String get hostCollabReclaim;

  /// No description provided for @hostCollabReclaimTip.
  ///
  /// In en, this message translates to:
  /// **'Take control back to this computer'**
  String get hostCollabReclaimTip;

  /// No description provided for @hostCollabUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get hostCollabUnlock;

  /// No description provided for @hostCollabUnlockTip.
  ///
  /// In en, this message translates to:
  /// **'Let others take over once they pause'**
  String get hostCollabUnlockTip;

  /// No description provided for @hostCollabTransfer.
  ///
  /// In en, this message translates to:
  /// **'Hand over'**
  String get hostCollabTransfer;

  /// No description provided for @hostCollabTransferTip.
  ///
  /// In en, this message translates to:
  /// **'Hand control to {name}'**
  String hostCollabTransferTip(String name);

  /// No description provided for @hostCollabTransferNoInput.
  ///
  /// In en, this message translates to:
  /// **'This person is not allowed to operate'**
  String get hostCollabTransferNoInput;

  /// No description provided for @hostCollabActionFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Try again.'**
  String get hostCollabActionFailed;

  /// No description provided for @hostCollabOnlineOne.
  ///
  /// In en, this message translates to:
  /// **'{name} is already controlling this computer'**
  String hostCollabOnlineOne(String name);

  /// No description provided for @hostCollabOnlineTwo.
  ///
  /// In en, this message translates to:
  /// **'{first} and {second} are already controlling this computer'**
  String hostCollabOnlineTwo(String first, String second);

  /// No description provided for @hostCollabOnlineMany.
  ///
  /// In en, this message translates to:
  /// **'{first}, {second} and {rest, plural, =1{1 other} other{{rest} others}} are already controlling this computer'**
  String hostCollabOnlineMany(String first, String second, int rest);

  /// No description provided for @hostCollabOnlineHint.
  ///
  /// In en, this message translates to:
  /// **'The new person starts by watching, and can take over once whoever is operating pauses. You can take control back in the control window at any time.'**
  String get hostCollabOnlineHint;

  /// No description provided for @collabPlatformCli.
  ///
  /// In en, this message translates to:
  /// **'Command line'**
  String get collabPlatformCli;

  /// No description provided for @collabYouFirst.
  ///
  /// In en, this message translates to:
  /// **'You are the first avatar'**
  String get collabYouFirst;

  /// No description provided for @collabPanelTitleName.
  ///
  /// In en, this message translates to:
  /// **'Collaboration'**
  String get collabPanelTitleName;

  /// No description provided for @collabPanelCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person} other{{count} people}}'**
  String collabPanelCount(int count);

  /// No description provided for @hostCollabStatusOperating.
  ///
  /// In en, this message translates to:
  /// **'{name} is operating'**
  String hostCollabStatusOperating(String name);

  /// No description provided for @hostCollabStatusLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} locked control'**
  String hostCollabStatusLocked(String name);

  /// No description provided for @hostCollabStatusLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer is in use'**
  String get hostCollabStatusLocal;

  /// No description provided for @hostCollabStatusIdle.
  ///
  /// In en, this message translates to:
  /// **'Nobody is operating'**
  String get hostCollabStatusIdle;

  /// No description provided for @hostCollabCount.
  ///
  /// In en, this message translates to:
  /// **'{count} connected'**
  String hostCollabCount(int count);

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
  /// **'The app didn\'t finish starting. Try again; if it keeps failing, quit and reopen the app.'**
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
  /// **'Ask the person at that computer to click Allow.'**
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

  /// Why a password is asked for, on the password card of a tab that is connecting
  ///
  /// In en, this message translates to:
  /// **'{peer} uses a password to check that you are allowed in. It is only used for that check and is never sent as plain text.'**
  String connectTabPasswordWhy(String peer);

  /// Body of the password card after a password was refused
  ///
  /// In en, this message translates to:
  /// **'Check for typos and try again. One-time passwords can change, so ask for the current one if you are unsure.'**
  String get connectTabPasswordRetry;

  /// Explains what a changed device key is, on the identity card of a tab that is connecting
  ///
  /// In en, this message translates to:
  /// **'{product} keeps the security key of every device you connect to, much like an ID card. This time {peer} showed a different one.'**
  String connectTabKeyWhat(String product, String peer);

  /// No description provided for @connectTabKeyReasonsTitle.
  ///
  /// In en, this message translates to:
  /// **'Possible reasons'**
  String get connectTabKeyReasonsTitle;

  /// No description provided for @connectTabKeyReasonCommon.
  ///
  /// In en, this message translates to:
  /// **'Most often: the device was reinstalled, or {product} was reset on it.'**
  String connectTabKeyReasonCommon(String product);

  /// No description provided for @connectTabKeyReasonDanger.
  ///
  /// In en, this message translates to:
  /// **'Rarely, but serious: someone is posing as the device to watch what you do.'**
  String get connectTabKeyReasonDanger;

  /// No description provided for @connectTabKeyHowTitle.
  ///
  /// In en, this message translates to:
  /// **'How to tell'**
  String get connectTabKeyHowTitle;

  /// No description provided for @connectTabKeyHow.
  ///
  /// In en, this message translates to:
  /// **'Reach the owner by phone or in person, not through this connection, and ask whether the device was reinstalled or reset. If they cannot say for sure, do not connect.'**
  String get connectTabKeyHow;

  /// Gives up on a connection that failed and closes the tab it was in
  ///
  /// In en, this message translates to:
  /// **'Close tab'**
  String get connectTabCloseTab;

  /// No description provided for @connectTabDetails.
  ///
  /// In en, this message translates to:
  /// **'Technical details'**
  String get connectTabDetails;

  /// No description provided for @connectTabDetailsHint.
  ///
  /// In en, this message translates to:
  /// **'Useful if you ask for help.'**
  String get connectTabDetailsHint;

  /// No description provided for @connectTabDetailCode.
  ///
  /// In en, this message translates to:
  /// **'Error code'**
  String get connectTabDetailCode;

  /// No description provided for @connectTabDetailReason.
  ///
  /// In en, this message translates to:
  /// **'Reason'**
  String get connectTabDetailReason;

  /// No description provided for @connectTabDetailMessage.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get connectTabDetailMessage;

  /// No description provided for @connectTabDetailCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy details'**
  String get connectTabDetailCopy;

  /// Heading of the code to compare with the other computer while waiting for it to accept
  ///
  /// In en, this message translates to:
  /// **'Check the security code'**
  String get connectTabSasTitle;

  /// No description provided for @connectTabSasHint.
  ///
  /// In en, this message translates to:
  /// **'{peer} shows a security code in its approval window too. The two codes must match exactly. If they do not, someone may be listening in: cancel the connection.'**
  String connectTabSasHint(String peer);

  /// No description provided for @connectBoxListLabel.
  ///
  /// In en, this message translates to:
  /// **'Matching devices'**
  String get connectBoxListLabel;

  /// No description provided for @connectBoxSourceId.
  ///
  /// In en, this message translates to:
  /// **'ID'**
  String get connectBoxSourceId;

  /// No description provided for @connectBoxSourceAlias.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get connectBoxSourceAlias;

  /// No description provided for @connectBoxSourceBook.
  ///
  /// In en, this message translates to:
  /// **'Address book'**
  String get connectBoxSourceBook;

  /// No description provided for @connectBoxSourceMine.
  ///
  /// In en, this message translates to:
  /// **'My device'**
  String get connectBoxSourceMine;

  /// No description provided for @connectBoxSourceRecent.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get connectBoxSourceRecent;

  /// No description provided for @connectBoxCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 matching device} other{{count} matching devices}}'**
  String connectBoxCount(int count);

  /// No description provided for @connectBoxKeys.
  ///
  /// In en, this message translates to:
  /// **'↑↓ choose · ↵ connect'**
  String get connectBoxKeys;

  /// No description provided for @connectBoxChooseOne.
  ///
  /// In en, this message translates to:
  /// **'Several devices match. Choose one.'**
  String get connectBoxChooseOne;

  /// No description provided for @connectBoxPickOne.
  ///
  /// In en, this message translates to:
  /// **'Not an exact match. Pick the device you mean.'**
  String get connectBoxPickOne;

  /// No description provided for @connectBoxNoMatchId.
  ///
  /// In en, this message translates to:
  /// **'No matching device. Enter connects with the ID you typed.'**
  String get connectBoxNoMatchId;

  /// No description provided for @connectBoxNoMatchName.
  ///
  /// In en, this message translates to:
  /// **'No matching device.'**
  String get connectBoxNoMatchName;

  /// No description provided for @connectBoxNotFound.
  ///
  /// In en, this message translates to:
  /// **'No device named “{name}”. Check the name, or type the device ID.'**
  String connectBoxNotFound(String name);

  /// No description provided for @recentSetAlias.
  ///
  /// In en, this message translates to:
  /// **'Set alias…'**
  String get recentSetAlias;

  /// No description provided for @recentEditAlias.
  ///
  /// In en, this message translates to:
  /// **'Edit alias…'**
  String get recentEditAlias;

  /// No description provided for @recentAliasTitle.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get recentAliasTitle;

  /// No description provided for @recentAliasLabel.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get recentAliasLabel;

  /// No description provided for @recentAliasHelper.
  ///
  /// In en, this message translates to:
  /// **'Only kept on this computer. Leave empty to remove. Device: {name} · {id}'**
  String recentAliasHelper(String name, String id);

  /// No description provided for @recentAliasSaved.
  ///
  /// In en, this message translates to:
  /// **'Alias saved'**
  String get recentAliasSaved;

  /// No description provided for @recentAliasCleared.
  ///
  /// In en, this message translates to:
  /// **'Alias removed'**
  String get recentAliasCleared;

  /// No description provided for @recentAliasFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save the alias. Try again.'**
  String get recentAliasFailed;

  /// No description provided for @recentAliasInvalid.
  ///
  /// In en, this message translates to:
  /// **'This alias can\'t be used.'**
  String get recentAliasInvalid;

  /// No description provided for @recentPinAction.
  ///
  /// In en, this message translates to:
  /// **'Pin to top'**
  String get recentPinAction;

  /// No description provided for @recentUnpinAction.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get recentUnpinAction;

  /// No description provided for @recentPinned.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get recentPinned;

  /// No description provided for @recentPinFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change the pin. Try again.'**
  String get recentPinFailed;

  /// No description provided for @recentGone.
  ///
  /// In en, this message translates to:
  /// **'This entry is no longer in the list.'**
  String get recentGone;

  /// No description provided for @recentAddToBook.
  ///
  /// In en, this message translates to:
  /// **'Add to address book…'**
  String get recentAddToBook;

  /// No description provided for @addToBookTitle.
  ///
  /// In en, this message translates to:
  /// **'Add to address book'**
  String get addToBookTitle;

  /// No description provided for @addToBookChoose.
  ///
  /// In en, this message translates to:
  /// **'Which address book?'**
  String get addToBookChoose;

  /// No description provided for @addToBookNew.
  ///
  /// In en, this message translates to:
  /// **'New address book'**
  String get addToBookNew;

  /// No description provided for @addToBookNewName.
  ///
  /// In en, this message translates to:
  /// **'Name of the new address book'**
  String get addToBookNewName;

  /// No description provided for @addToBookAlready.
  ///
  /// In en, this message translates to:
  /// **'Already in this book'**
  String get addToBookAlready;

  /// No description provided for @addToBookCreateAndAdd.
  ///
  /// In en, this message translates to:
  /// **'Create and add'**
  String get addToBookCreateAndAdd;

  /// No description provided for @addToBookDone.
  ///
  /// In en, this message translates to:
  /// **'Added to “{book}”. Find it under Address books on the home page.'**
  String addToBookDone(String book);

  /// No description provided for @addToBookLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your address books.'**
  String get addToBookLoadFailed;

  /// No description provided for @addToBookSignInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to use address books'**
  String get addToBookSignInTitle;

  /// No description provided for @addToBookSignInBody.
  ///
  /// In en, this message translates to:
  /// **'Address books are kept in your account, so they follow you to every device.'**
  String get addToBookSignInBody;

  /// No description provided for @addToBookSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in…'**
  String get addToBookSignIn;

  /// No description provided for @addToBookSignedOut.
  ///
  /// In en, this message translates to:
  /// **'You were signed out. Sign in again to use address books.'**
  String get addToBookSignedOut;

  /// No description provided for @bookFromRecent.
  ///
  /// In en, this message translates to:
  /// **'Add from recent connections…'**
  String get bookFromRecent;

  /// No description provided for @bookPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Add from recent connections'**
  String get bookPickerTitle;

  /// No description provided for @bookPickerSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adding to “{book}”'**
  String bookPickerSubtitle(String book);

  /// No description provided for @bookPickerEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'Nothing to add'**
  String get bookPickerEmptyTitle;

  /// No description provided for @bookPickerEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Every device you connected to recently is already in this address book.'**
  String get bookPickerEmptyBody;

  /// No description provided for @bookPickerNoRecentBody.
  ///
  /// In en, this message translates to:
  /// **'Devices you connect to show up here, ready to add.'**
  String get bookPickerNoRecentBody;

  /// No description provided for @bookPickerSelectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get bookPickerSelectAll;

  /// No description provided for @bookPickerSelected.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String bookPickerSelected(int count);

  /// No description provided for @bookPickerAdd.
  ///
  /// In en, this message translates to:
  /// **'Add {count}'**
  String bookPickerAdd(int count);

  /// No description provided for @bookPickerAlready.
  ///
  /// In en, this message translates to:
  /// **'Already in the book'**
  String get bookPickerAlready;

  /// No description provided for @bookPickerAdded.
  ///
  /// In en, this message translates to:
  /// **'Added'**
  String get bookPickerAdded;

  /// No description provided for @bookPickerFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get bookPickerFailed;

  /// No description provided for @bookPickerDone.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Added 1 device} other{Added {count} devices}}'**
  String bookPickerDone(int count);

  /// No description provided for @bookPickerPartial.
  ///
  /// In en, this message translates to:
  /// **'Added {added}, {failed} failed. Select the failed ones to try again.'**
  String bookPickerPartial(int added, int failed);

  /// No description provided for @controlSwitchEntry.
  ///
  /// In en, this message translates to:
  /// **'Swap control direction'**
  String get controlSwitchEntry;

  /// No description provided for @controlSwitchEntryHint.
  ///
  /// In en, this message translates to:
  /// **'Let the other side control this computer instead.'**
  String get controlSwitchEntryHint;

  /// No description provided for @controlSwitchChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get controlSwitchChecking;

  /// No description provided for @controlSwitchWhyPeerUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other side does not support swapping.'**
  String get controlSwitchWhyPeerUnsupported;

  /// No description provided for @controlSwitchWhyHostUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Hosting is not running on this computer, so the other side cannot control it. Turn it on first.'**
  String get controlSwitchWhyHostUnavailable;

  /// No description provided for @controlSwitchWhyUnsupportedPlatform.
  ///
  /// In en, this message translates to:
  /// **'Swapping works only in the desktop app on macOS and Windows.'**
  String get controlSwitchWhyUnsupportedPlatform;

  /// No description provided for @controlSwitchWhyBusy.
  ///
  /// In en, this message translates to:
  /// **'A swap request is already in progress.'**
  String get controlSwitchWhyBusy;

  /// No description provided for @controlSwitchWhyUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Swapping is not available right now.'**
  String get controlSwitchWhyUnavailable;

  /// No description provided for @controlSwitchWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to agree to swap. You can keep working meanwhile.'**
  String controlSwitchWaiting(String name);

  /// No description provided for @controlSwitchConnecting.
  ///
  /// In en, this message translates to:
  /// **'{name} agreed. Setting up the new connection…'**
  String controlSwitchConnecting(String name);

  /// No description provided for @controlSwitchDeclined.
  ///
  /// In en, this message translates to:
  /// **'{name} declined. This connection is unchanged.'**
  String controlSwitchDeclined(String name);

  /// No description provided for @controlSwitchTimedOut.
  ///
  /// In en, this message translates to:
  /// **'{name} did not answer in time. This connection is unchanged.'**
  String controlSwitchTimedOut(String name);

  /// No description provided for @controlSwitchFailed.
  ///
  /// In en, this message translates to:
  /// **'The new connection could not be set up. This connection is unchanged. Try again later.'**
  String get controlSwitchFailed;

  /// No description provided for @controlSwitchRequestFailed.
  ///
  /// In en, this message translates to:
  /// **'The request could not be sent. This connection is unchanged.'**
  String get controlSwitchRequestFailed;

  /// No description provided for @controlSwitchDone.
  ///
  /// In en, this message translates to:
  /// **'Swapped: {name} now controls this computer. This window closes by itself.'**
  String controlSwitchDone(String name);

  /// No description provided for @controlSwitchNowController.
  ///
  /// In en, this message translates to:
  /// **'You are now controlling {name}\'s computer.'**
  String controlSwitchNowController(String name);

  /// No description provided for @controlSwitchWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Swap control direction'**
  String get controlSwitchWindowTitle;

  /// No description provided for @controlSwitchHeadline.
  ///
  /// In en, this message translates to:
  /// **'The other side wants you to control their computer'**
  String get controlSwitchHeadline;

  /// No description provided for @controlSwitchFieldName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get controlSwitchFieldName;

  /// No description provided for @controlSwitchIntro.
  ///
  /// In en, this message translates to:
  /// **'They are asking to swap: now they control this computer, after agreeing you control theirs.'**
  String get controlSwitchIntro;

  /// No description provided for @controlSwitchStepSee.
  ///
  /// In en, this message translates to:
  /// **'You will see and operate their computer: screen, keyboard, mouse and clipboard.'**
  String get controlSwitchStepSee;

  /// No description provided for @controlSwitchStepEnd.
  ///
  /// In en, this message translates to:
  /// **'Their control of this computer ends. The current connection closes once the new one is up.'**
  String get controlSwitchStepEnd;

  /// No description provided for @controlSwitchStepMore.
  ///
  /// In en, this message translates to:
  /// **'Files, audio and other permissions can be asked for in the new session as usual.'**
  String get controlSwitchStepMore;

  /// No description provided for @controlSwitchAgree.
  ///
  /// In en, this message translates to:
  /// **'Agree and take control'**
  String get controlSwitchAgree;

  /// No description provided for @controlSwitchConnectingTitle.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {name}…'**
  String controlSwitchConnectingTitle(String name);

  /// No description provided for @controlSwitchConnectingBody.
  ///
  /// In en, this message translates to:
  /// **'The new session opens by itself. Until then this computer stays as it is.'**
  String get controlSwitchConnectingBody;

  /// No description provided for @controlSwitchFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not take control'**
  String get controlSwitchFailedTitle;

  /// No description provided for @controlSwitchFailedBody.
  ///
  /// In en, this message translates to:
  /// **'This computer is still connected as before.'**
  String get controlSwitchFailedBody;

  /// No description provided for @controlSwitchFailedReasonTimeout.
  ///
  /// In en, this message translates to:
  /// **'The request ran out of time.'**
  String get controlSwitchFailedReasonTimeout;

  /// No description provided for @controlSwitchFailedReasonCredential.
  ///
  /// In en, this message translates to:
  /// **'The one-time pass for the new connection expired or was refused.'**
  String get controlSwitchFailedReasonCredential;

  /// No description provided for @controlSwitchFailedReasonConnection.
  ///
  /// In en, this message translates to:
  /// **'The connection to their computer could not be set up.'**
  String get controlSwitchFailedReasonConnection;

  /// No description provided for @controlSwitchFailedReasonOther.
  ///
  /// In en, this message translates to:
  /// **'Swapping is not available right now.'**
  String get controlSwitchFailedReasonOther;

  /// No description provided for @deviceClaimAction.
  ///
  /// In en, this message translates to:
  /// **'Add this computer to My devices'**
  String get deviceClaimAction;

  /// No description provided for @deviceClaimAdded.
  ///
  /// In en, this message translates to:
  /// **'This computer is now in My devices.'**
  String get deviceClaimAdded;

  /// No description provided for @deviceClaimOwnedByAnother.
  ///
  /// In en, this message translates to:
  /// **'This computer belongs to another account. Ask an administrator.'**
  String get deviceClaimOwnedByAnother;

  /// No description provided for @deviceClaimPending.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server. It will be added when the connection is back.'**
  String get deviceClaimPending;

  /// No description provided for @deviceClaimServiceUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This computer is hosted by the background service. Sign in at the computer to add it.'**
  String get deviceClaimServiceUnavailable;

  /// No description provided for @deviceClaimUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The background service on this computer is too old to add it. Update it, then retry.'**
  String get deviceClaimUnsupported;

  /// No description provided for @deviceClaimDifferentServer.
  ///
  /// In en, this message translates to:
  /// **'The background service is set up for a different server than this account.'**
  String get deviceClaimDifferentServer;

  /// No description provided for @deviceClaimFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add this computer to My devices.'**
  String get deviceClaimFailed;

  /// No description provided for @myDevicesRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from My devices'**
  String get myDevicesRemove;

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

  /// Title of the local file pane.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get filesPaneLocal;

  /// Title of the remote file pane; name is the remote device name.
  ///
  /// In en, this message translates to:
  /// **'Remote · {name}'**
  String filesPaneRemote(String name);

  /// Segment label for the local pane in the narrow layout.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get filesPaneLocalShort;

  /// Segment label for the remote pane in the narrow layout.
  ///
  /// In en, this message translates to:
  /// **'Remote'**
  String get filesPaneRemoteShort;

  /// No description provided for @filesColName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get filesColName;

  /// No description provided for @filesColSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get filesColSize;

  /// No description provided for @filesColModified.
  ///
  /// In en, this message translates to:
  /// **'Modified'**
  String get filesColModified;

  /// No description provided for @filesUp.
  ///
  /// In en, this message translates to:
  /// **'Up one level'**
  String get filesUp;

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

  /// No description provided for @filesOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get filesOpen;

  /// No description provided for @filesEditPath.
  ///
  /// In en, this message translates to:
  /// **'Edit path'**
  String get filesEditPath;

  /// No description provided for @filesPathField.
  ///
  /// In en, this message translates to:
  /// **'Folder path'**
  String get filesPathField;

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

  /// No description provided for @filesUpload.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get filesUpload;

  /// No description provided for @filesUploadTooltip.
  ///
  /// In en, this message translates to:
  /// **'Upload the selected items to the remote folder'**
  String get filesUploadTooltip;

  /// No description provided for @filesDownload.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get filesDownload;

  /// No description provided for @filesDownloadTooltip.
  ///
  /// In en, this message translates to:
  /// **'Download the selected items to the local folder'**
  String get filesDownloadTooltip;

  /// No description provided for @filesDropToUpload.
  ///
  /// In en, this message translates to:
  /// **'Drop to upload to this folder'**
  String get filesDropToUpload;

  /// No description provided for @filesDropToDownload.
  ///
  /// In en, this message translates to:
  /// **'Drop to download to this folder'**
  String get filesDropToDownload;

  /// No description provided for @filesDragItems.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 item} other{{count} items}}'**
  String filesDragItems(int count);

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

  /// No description provided for @filesOpDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get filesOpDismiss;

  /// No description provided for @filesTransfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get filesTransfers;

  /// No description provided for @filesTransfersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No transfers yet'**
  String get filesTransfersEmpty;

  /// No description provided for @filesTransfersEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Select items and press Upload or Download, or drag them to the other pane.'**
  String get filesTransfersEmptyHint;

  /// No description provided for @filesClearFinished.
  ///
  /// In en, this message translates to:
  /// **'Clear finished'**
  String get filesClearFinished;

  /// No description provided for @filesExpandTransfers.
  ///
  /// In en, this message translates to:
  /// **'Show transfers'**
  String get filesExpandTransfers;

  /// No description provided for @filesCollapseTransfers.
  ///
  /// In en, this message translates to:
  /// **'Hide transfers'**
  String get filesCollapseTransfers;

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

  /// No description provided for @followStatusFollowing.
  ///
  /// In en, this message translates to:
  /// **'Following {name}'**
  String followStatusFollowing(String name);

  /// No description provided for @followStatusLocal.
  ///
  /// In en, this message translates to:
  /// **'Following this computer'**
  String get followStatusLocal;

  /// No description provided for @followStatusIdle.
  ///
  /// In en, this message translates to:
  /// **'The view stays put while no one is operating'**
  String get followStatusIdle;

  /// No description provided for @followStatusMine.
  ///
  /// In en, this message translates to:
  /// **'You are operating, so you are not following anyone'**
  String get followStatusMine;

  /// No description provided for @followStatusPaused.
  ///
  /// In en, this message translates to:
  /// **'Paused because you moved the view yourself'**
  String get followStatusPaused;

  /// No description provided for @followStatusOff.
  ///
  /// In en, this message translates to:
  /// **'With this off, the view never switches by itself'**
  String get followStatusOff;

  /// No description provided for @followResumeShort.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get followResumeShort;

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

  /// No description provided for @followResume.
  ///
  /// In en, this message translates to:
  /// **'Resume following'**
  String get followResume;

  /// No description provided for @homeThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get homeThisDevice;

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

  /// No description provided for @homeIdMissingHint.
  ///
  /// In en, this message translates to:
  /// **'Connect to a server to get an ID for this device.'**
  String get homeIdMissingHint;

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

  /// No description provided for @homeOtpHelp.
  ///
  /// In en, this message translates to:
  /// **'Give it to the person who connects to this device. Refresh it to invalidate the old one.'**
  String get homeOtpHelp;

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

  /// No description provided for @homeFixedPassword.
  ///
  /// In en, this message translates to:
  /// **'Fixed password'**
  String get homeFixedPassword;

  /// No description provided for @homeFixedPasswordSet.
  ///
  /// In en, this message translates to:
  /// **'Set'**
  String get homeFixedPasswordSet;

  /// No description provided for @homeFixedPasswordNotSet.
  ///
  /// In en, this message translates to:
  /// **'Not set'**
  String get homeFixedPasswordNotSet;

  /// No description provided for @homeFixedPasswordSetUp.
  ///
  /// In en, this message translates to:
  /// **'Set up'**
  String get homeFixedPasswordSetUp;

  /// No description provided for @homeFixedPasswordChange.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get homeFixedPasswordChange;

  /// No description provided for @homeFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Device fingerprint'**
  String get homeFingerprint;

  /// No description provided for @homeFingerprintCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy fingerprint'**
  String get homeFingerprintCopy;

  /// No description provided for @homePermissionTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions needed'**
  String get homePermissionTitle;

  /// No description provided for @homePermissionBody.
  ///
  /// In en, this message translates to:
  /// **'Allow screen recording and accessibility access so this computer can be viewed and controlled.'**
  String get homePermissionBody;

  /// No description provided for @homePermissionAction.
  ///
  /// In en, this message translates to:
  /// **'Grant permissions'**
  String get homePermissionAction;

  /// No description provided for @homeConnectTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect to a remote device'**
  String get homeConnectTitle;

  /// No description provided for @homeConnectSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the ID shown on the other computer, or a name you saved it under.'**
  String get homeConnectSubtitle;

  /// No description provided for @homeConnectHint.
  ///
  /// In en, this message translates to:
  /// **'Remote ID or device name'**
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

  /// No description provided for @homeOptionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection options'**
  String get homeOptionsTitle;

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

  /// No description provided for @homeEnterHint.
  ///
  /// In en, this message translates to:
  /// **'Press Enter to connect'**
  String get homeEnterHint;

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

  /// Title of the one-time notice on the home page of builds that ship a default server.
  ///
  /// In en, this message translates to:
  /// **'Default server and privacy'**
  String get privacyNoticeTitle;

  /// No description provided for @privacyNoticeBody.
  ///
  /// In en, this message translates to:
  /// **'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. In Settings you can switch to your own server and turn off automatic update checks.'**
  String get privacyNoticeBody;

  /// No description provided for @privacyNoticeDismiss.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get privacyNoticeDismiss;

  /// No description provided for @homeLanTitle.
  ///
  /// In en, this message translates to:
  /// **'Devices on this network'**
  String get homeLanTitle;

  /// No description provided for @homeLanScan.
  ///
  /// In en, this message translates to:
  /// **'Scan'**
  String get homeLanScan;

  /// No description provided for @homeLanScanAgain.
  ///
  /// In en, this message translates to:
  /// **'Scan again'**
  String get homeLanScanAgain;

  /// No description provided for @homeLanScanning.
  ///
  /// In en, this message translates to:
  /// **'Scanning…'**
  String get homeLanScanning;

  /// No description provided for @homeLanScanningHint.
  ///
  /// In en, this message translates to:
  /// **'Looking for computers on this network…'**
  String get homeLanScanningHint;

  /// No description provided for @homeLanIdleHint.
  ///
  /// In en, this message translates to:
  /// **'Scan to find computers on this network that you can connect to.'**
  String get homeLanIdleHint;

  /// No description provided for @homeLanEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No devices found'**
  String get homeLanEmptyTitle;

  /// No description provided for @homeLanEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Other computers need “Visible on the local network” switched on in Settings.'**
  String get homeLanEmptyBody;

  /// No description provided for @homeLanErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t scan the network'**
  String get homeLanErrorTitle;

  /// No description provided for @homeLanErrorBody.
  ///
  /// In en, this message translates to:
  /// **'Check that this computer is connected to a local network, then try again.'**
  String get homeLanErrorBody;

  /// No description provided for @homeLanUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'This computer cannot scan for devices on the local network.'**
  String get homeLanUnsupportedBody;

  /// No description provided for @homeLanConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get homeLanConnect;

  /// No description provided for @homeLanMoreAddresses.
  ///
  /// In en, this message translates to:
  /// **'+{count} more'**
  String homeLanMoreAddresses(int count);

  /// No description provided for @homeLanFingerprintTip.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint hint. It is verified when you connect.'**
  String get homeLanFingerprintTip;

  /// No description provided for @homeWakeAction.
  ///
  /// In en, this message translates to:
  /// **'Wake up (Wake-on-LAN)'**
  String get homeWakeAction;

  /// No description provided for @homeWakeSending.
  ///
  /// In en, this message translates to:
  /// **'Sending wake-up signal…'**
  String get homeWakeSending;

  /// No description provided for @homeWakeSent.
  ///
  /// In en, this message translates to:
  /// **'Wake-up signal sent to {name}. It may take a minute to come online.'**
  String homeWakeSent(String name);

  /// No description provided for @homeWakeNotFoundTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t wake {name}'**
  String homeWakeNotFoundTitle(String name);

  /// No description provided for @homeWakeNotFoundBody.
  ///
  /// In en, this message translates to:
  /// **'Its network address isn\'t known yet. Connect to it successfully once, then wake-up will work.'**
  String get homeWakeNotFoundBody;

  /// No description provided for @homeWakeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send the wake-up signal to {name}. Check the network and try again.'**
  String homeWakeFailed(String name);

  /// No description provided for @homeGuestLinkHint.
  ///
  /// In en, this message translates to:
  /// **'Guest link: you join as a guest and the other side still has to confirm.'**
  String get homeGuestLinkHint;

  /// No description provided for @homeGuestOptionsIgnored.
  ///
  /// In en, this message translates to:
  /// **'Connection options do not apply to guest links.'**
  String get homeGuestOptionsIgnored;

  /// No description provided for @connectGuestRejectedExtra.
  ///
  /// In en, this message translates to:
  /// **'The link may have expired or was already used.'**
  String get connectGuestRejectedExtra;

  /// No description provided for @connectGuestFallbackLabel.
  ///
  /// In en, this message translates to:
  /// **'guest link'**
  String get connectGuestFallbackLabel;

  /// No description provided for @hostWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming connection'**
  String get hostWindowTitle;

  /// No description provided for @hostRequestHeadline.
  ///
  /// In en, this message translates to:
  /// **'{name} wants to control this computer'**
  String hostRequestHeadline(String name);

  /// No description provided for @hostFieldName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get hostFieldName;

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

  /// No description provided for @hostPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get hostPermissionsTitle;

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
  /// **'This device has never connected to your computer before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Reject.'**
  String get hostScamBody;

  /// No description provided for @hostBannerOne.
  ///
  /// In en, this message translates to:
  /// **'{name} is controlling this computer'**
  String hostBannerOne(String name);

  /// No description provided for @hostBannerMany.
  ///
  /// In en, this message translates to:
  /// **'{name} and {count, plural, =1{1 other} other{{count} others}} are controlling this computer'**
  String hostBannerMany(String name, int count);

  /// No description provided for @hostPillLabel.
  ///
  /// In en, this message translates to:
  /// **'Being controlled'**
  String get hostPillLabel;

  /// No description provided for @hostPillLabelMany.
  ///
  /// In en, this message translates to:
  /// **'Being controlled · {count}'**
  String hostPillLabelMany(int count);

  /// No description provided for @hostConnectedFor.
  ///
  /// In en, this message translates to:
  /// **'Connected for {duration}'**
  String hostConnectedFor(String duration);

  /// No description provided for @hostBannerDisconnectName.
  ///
  /// In en, this message translates to:
  /// **'Disconnect {name}'**
  String hostBannerDisconnectName(String name);

  /// No description provided for @hostBannerSessions.
  ///
  /// In en, this message translates to:
  /// **'Show sessions'**
  String get hostBannerSessions;

  /// No description provided for @hostAgentCountdown.
  ///
  /// In en, this message translates to:
  /// **'Refused automatically in {seconds} s'**
  String hostAgentCountdown(int seconds);

  /// No description provided for @hostAgentCountdownExpired.
  ///
  /// In en, this message translates to:
  /// **'Time is up. The request was refused.'**
  String get hostAgentCountdownExpired;

  /// No description provided for @hostSessionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Controlling this computer'**
  String get hostSessionsTitle;

  /// No description provided for @hostSessionsSince.
  ///
  /// In en, this message translates to:
  /// **'Since {time} · {elapsed}'**
  String hostSessionsSince(String time, String elapsed);

  /// No description provided for @hostSessionsSummary.
  ///
  /// In en, this message translates to:
  /// **'{allowed} of {total} permissions on'**
  String hostSessionsSummary(int allowed, int total);

  /// No description provided for @hostSessionsShowPermissions.
  ///
  /// In en, this message translates to:
  /// **'Show permissions'**
  String get hostSessionsShowPermissions;

  /// No description provided for @hostSessionsHidePermissions.
  ///
  /// In en, this message translates to:
  /// **'Hide permissions'**
  String get hostSessionsHidePermissions;

  /// No description provided for @hostSessionsPermissionsHint.
  ///
  /// In en, this message translates to:
  /// **'Switch an item off to narrow access right away. You can switch back on only what you approved at the start.'**
  String get hostSessionsPermissionsHint;

  /// No description provided for @hostSessionsOutsideApproved.
  ///
  /// In en, this message translates to:
  /// **'Not part of what you approved'**
  String get hostSessionsOutsideApproved;

  /// No description provided for @hostSessionsChangeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change this permission. Try again.'**
  String get hostSessionsChangeFailed;

  /// No description provided for @settingsAssistSection.
  ///
  /// In en, this message translates to:
  /// **'Discovery and agents'**
  String get settingsAssistSection;

  /// No description provided for @settingsAssistLan.
  ///
  /// In en, this message translates to:
  /// **'Visible on the local network'**
  String get settingsAssistLan;

  /// No description provided for @settingsAssistLanHint.
  ///
  /// In en, this message translates to:
  /// **'Other KubeDesk devices on this network can find this computer. Connecting still needs your password or approval.'**
  String get settingsAssistLanHint;

  /// No description provided for @settingsAssistLanFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change visibility on the local network.'**
  String get settingsAssistLanFailed;

  /// No description provided for @settingsAssistAgent.
  ///
  /// In en, this message translates to:
  /// **'Allow AI agents to use this computer'**
  String get settingsAssistAgent;

  /// No description provided for @settingsAssistAgentHint.
  ///
  /// In en, this message translates to:
  /// **'Off by default. Agents connect through a verified session, and you confirm sensitive actions one by one.'**
  String get settingsAssistAgentHint;

  /// No description provided for @settingsAssistAgentOff.
  ///
  /// In en, this message translates to:
  /// **'Agent access is off; agent sessions were disconnected.'**
  String get settingsAssistAgentOff;

  /// No description provided for @settingsAssistAgentFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change agent access. Try again.'**
  String get settingsAssistAgentFailed;

  /// No description provided for @settingsAssistActivityTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent agent activity'**
  String get settingsAssistActivityTitle;

  /// No description provided for @settingsAssistActivityEmpty.
  ///
  /// In en, this message translates to:
  /// **'No agent activity yet'**
  String get settingsAssistActivityEmpty;

  /// No description provided for @settingsAssistActivityAllowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed'**
  String get settingsAssistActivityAllowed;

  /// No description provided for @settingsAssistActivityDenied.
  ///
  /// In en, this message translates to:
  /// **'Denied'**
  String get settingsAssistActivityDenied;

  /// No description provided for @hostAgentPaused.
  ///
  /// In en, this message translates to:
  /// **'Someone is using this computer. The agent\'s mouse and keyboard are paused.'**
  String get hostAgentPaused;

  /// No description provided for @hostAgentRiskTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow AI agents to use this computer?'**
  String get hostAgentRiskTitle;

  /// No description provided for @hostAgentRiskIntro.
  ///
  /// In en, this message translates to:
  /// **'An agent is a program, often driven by an AI model, that works on this computer on someone else\'s behalf. Before you allow it, know that:'**
  String get hostAgentRiskIntro;

  /// No description provided for @hostAgentRiskSee.
  ///
  /// In en, this message translates to:
  /// **'It can see your screen and everything on it.'**
  String get hostAgentRiskSee;

  /// No description provided for @hostAgentRiskAct.
  ///
  /// In en, this message translates to:
  /// **'It can move the mouse, type, run commands and move files, within what you allow.'**
  String get hostAgentRiskAct;

  /// No description provided for @hostAgentRiskConfirm.
  ///
  /// In en, this message translates to:
  /// **'Every sensitive action asks for your confirmation, one by one.'**
  String get hostAgentRiskConfirm;

  /// No description provided for @hostAgentRiskPause.
  ///
  /// In en, this message translates to:
  /// **'When you use the computer yourself, the agent\'s mouse and keyboard pause automatically.'**
  String get hostAgentRiskPause;

  /// No description provided for @hostAgentRiskOff.
  ///
  /// In en, this message translates to:
  /// **'You can switch this off at any time. All agent sessions then disconnect.'**
  String get hostAgentRiskOff;

  /// No description provided for @hostAgentRiskAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow agent access'**
  String get hostAgentRiskAllow;

  /// No description provided for @hostAgentWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Agent confirmation'**
  String get hostAgentWindowTitle;

  /// No description provided for @hostAgentHeadline.
  ///
  /// In en, this message translates to:
  /// **'{agent} asks for your confirmation'**
  String hostAgentHeadline(String agent);

  /// No description provided for @hostAgentFieldAction.
  ///
  /// In en, this message translates to:
  /// **'Action'**
  String get hostAgentFieldAction;

  /// No description provided for @hostAgentFieldDetails.
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get hostAgentFieldDetails;

  /// No description provided for @hostAgentFieldRequested.
  ///
  /// In en, this message translates to:
  /// **'Requested'**
  String get hostAgentFieldRequested;

  /// No description provided for @hostAgentNoDetails.
  ///
  /// In en, this message translates to:
  /// **'No details were given.'**
  String get hostAgentNoDetails;

  /// No description provided for @hostAgentWarning.
  ///
  /// In en, this message translates to:
  /// **'Only allow what you recognise. The agent waits for your answer; if time runs out, the request is refused.'**
  String get hostAgentWarning;

  /// No description provided for @hostAgentDeny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get hostAgentDeny;

  /// No description provided for @hostAgentAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get hostAgentAllow;

  /// No description provided for @hostShareRowTitle.
  ///
  /// In en, this message translates to:
  /// **'Invite a guest'**
  String get hostShareRowTitle;

  /// No description provided for @hostShareRowHint.
  ///
  /// In en, this message translates to:
  /// **'Create a one-time link with limited access'**
  String get hostShareRowHint;

  /// No description provided for @hostShareRowButton.
  ///
  /// In en, this message translates to:
  /// **'Create link'**
  String get hostShareRowButton;

  /// No description provided for @hostShareTitle.
  ///
  /// In en, this message translates to:
  /// **'Invite a guest'**
  String get hostShareTitle;

  /// No description provided for @hostShareIntro.
  ///
  /// In en, this message translates to:
  /// **'The guest opens the link in KubeDesk. You still approve the connection on this computer.'**
  String get hostShareIntro;

  /// No description provided for @hostShareAccess.
  ///
  /// In en, this message translates to:
  /// **'What the guest can do'**
  String get hostShareAccess;

  /// No description provided for @hostShareValidity.
  ///
  /// In en, this message translates to:
  /// **'Link valid for'**
  String get hostShareValidity;

  /// No description provided for @hostShareFiveMinutes.
  ///
  /// In en, this message translates to:
  /// **'5 min'**
  String get hostShareFiveMinutes;

  /// No description provided for @hostShareFifteenMinutes.
  ///
  /// In en, this message translates to:
  /// **'15 min'**
  String get hostShareFifteenMinutes;

  /// No description provided for @hostShareOneHour.
  ///
  /// In en, this message translates to:
  /// **'1 hour'**
  String get hostShareOneHour;

  /// No description provided for @hostShareCreate.
  ///
  /// In en, this message translates to:
  /// **'Create link'**
  String get hostShareCreate;

  /// No description provided for @hostShareCreating.
  ///
  /// In en, this message translates to:
  /// **'Creating…'**
  String get hostShareCreating;

  /// No description provided for @hostShareLink.
  ///
  /// In en, this message translates to:
  /// **'Guest link'**
  String get hostShareLink;

  /// No description provided for @hostShareCopyLink.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get hostShareCopyLink;

  /// No description provided for @hostShareQrLabel.
  ///
  /// In en, this message translates to:
  /// **'QR code of the guest link'**
  String get hostShareQrLabel;

  /// No description provided for @hostShareExpiresAt.
  ///
  /// In en, this message translates to:
  /// **'Expires at {time}'**
  String hostShareExpiresAt(String time);

  /// No description provided for @hostShareRemaining.
  ///
  /// In en, this message translates to:
  /// **'{remaining} left'**
  String hostShareRemaining(String remaining);

  /// No description provided for @hostShareExpired.
  ///
  /// In en, this message translates to:
  /// **'This link has expired'**
  String get hostShareExpired;

  /// No description provided for @hostShareOnce.
  ///
  /// In en, this message translates to:
  /// **'The link works once and you still have to confirm the connection.'**
  String get hostShareOnce;

  /// No description provided for @hostShareAnother.
  ///
  /// In en, this message translates to:
  /// **'Create another'**
  String get hostShareAnother;

  /// No description provided for @hostShareGrants.
  ///
  /// In en, this message translates to:
  /// **'Access given'**
  String get hostShareGrants;

  /// No description provided for @hostShareSignInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign-in required'**
  String get hostShareSignInTitle;

  /// No description provided for @hostShareSignInBody.
  ///
  /// In en, this message translates to:
  /// **'Creating guest links needs a signed-in account on your server.'**
  String get hostShareSignInBody;

  /// No description provided for @hostShareSignInAction.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get hostShareSignInAction;

  /// No description provided for @hostShareFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not create the link'**
  String get hostShareFailedTitle;

  /// No description provided for @hostShareFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Check the connection to your server, then try again.'**
  String get hostShareFailedBody;

  /// No description provided for @hostAppViewTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote app in use: {app}'**
  String hostAppViewTitle(String app);

  /// No description provided for @hostAppViewBody.
  ///
  /// In en, this message translates to:
  /// **'{name} is using this app in a window of their own ({width}×{height}). Its windows were moved to a virtual screen and are put back when it ends.'**
  String hostAppViewBody(String name, int width, int height);

  /// No description provided for @hostAppViewSlim.
  ///
  /// In en, this message translates to:
  /// **'Remote app in use: {app} ({width}×{height}) · {name}'**
  String hostAppViewSlim(String app, int width, int height, String name);

  /// No description provided for @hostAppViewEnd.
  ///
  /// In en, this message translates to:
  /// **'End'**
  String get hostAppViewEnd;

  /// No description provided for @hostAppViewEndFailed.
  ///
  /// In en, this message translates to:
  /// **'The remote app could not be ended. Try again.'**
  String get hostAppViewEndFailed;

  /// No description provided for @hostCameraWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera request'**
  String get hostCameraWindowTitle;

  /// No description provided for @hostCameraHeadline.
  ///
  /// In en, this message translates to:
  /// **'The other side will see your camera'**
  String get hostCameraHeadline;

  /// No description provided for @hostCameraFieldName.
  ///
  /// In en, this message translates to:
  /// **'Asked by'**
  String get hostCameraFieldName;

  /// No description provided for @hostCameraFieldCamera.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get hostCameraFieldCamera;

  /// No description provided for @hostCameraIntro.
  ///
  /// In en, this message translates to:
  /// **'If you allow it, they see what this camera sees until you or they close it.'**
  String get hostCameraIntro;

  /// No description provided for @hostCameraStepPicture.
  ///
  /// In en, this message translates to:
  /// **'They get the picture only, no sound. Talking takes a separate voice call.'**
  String get hostCameraStepPicture;

  /// No description provided for @hostCameraStepVisible.
  ///
  /// In en, this message translates to:
  /// **'While it is on, the control window shows a notice that you can close with one press, and the camera light turns on.'**
  String get hostCameraStepVisible;

  /// No description provided for @hostCameraStepAsk.
  ///
  /// In en, this message translates to:
  /// **'They have to ask every time. Allowing now does not allow the next time.'**
  String get hostCameraStepAsk;

  /// No description provided for @hostCameraAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow viewing'**
  String get hostCameraAllow;

  /// No description provided for @hostCameraStartingTitle.
  ///
  /// In en, this message translates to:
  /// **'Opening the camera…'**
  String get hostCameraStartingTitle;

  /// No description provided for @hostCameraStartingBody.
  ///
  /// In en, this message translates to:
  /// **'If the system asks whether KubeDesk may use the camera, choose Allow.'**
  String get hostCameraStartingBody;

  /// No description provided for @hostCameraFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The camera could not be opened'**
  String get hostCameraFailedTitle;

  /// No description provided for @hostCameraFailedPermission.
  ///
  /// In en, this message translates to:
  /// **'The system has not allowed KubeDesk to use the camera. Allow it in the system settings first.'**
  String get hostCameraFailedPermission;

  /// No description provided for @hostCameraFailedBusy.
  ///
  /// In en, this message translates to:
  /// **'Another program is using the camera. Close it, then ask them to try again.'**
  String get hostCameraFailedBusy;

  /// No description provided for @hostCameraFailedNotFound.
  ///
  /// In en, this message translates to:
  /// **'This camera is not there any more.'**
  String get hostCameraFailedNotFound;

  /// No description provided for @hostCameraFailedOther.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong while opening the camera.'**
  String get hostCameraFailedOther;

  /// No description provided for @hostCameraFailedNote.
  ///
  /// In en, this message translates to:
  /// **'They have seen nothing.'**
  String get hostCameraFailedNote;

  /// No description provided for @hostCameraOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open camera settings'**
  String get hostCameraOpenSettings;

  /// No description provided for @hostCameraNoteTitle.
  ///
  /// In en, this message translates to:
  /// **'Your camera is on'**
  String get hostCameraNoteTitle;

  /// No description provided for @hostCameraNoteViewedBy.
  ///
  /// In en, this message translates to:
  /// **'{name} can see what it sees right now.'**
  String hostCameraNoteViewedBy(String name);

  /// No description provided for @hostCameraNoteStarting.
  ///
  /// In en, this message translates to:
  /// **'Opening your camera for {name}…'**
  String hostCameraNoteStarting(String name);

  /// No description provided for @hostCameraNoteSlim.
  ///
  /// In en, this message translates to:
  /// **'{name} sees your camera'**
  String hostCameraNoteSlim(String name);

  /// No description provided for @hostCameraNoteWhich.
  ///
  /// In en, this message translates to:
  /// **'Camera: {camera}'**
  String hostCameraNoteWhich(String camera);

  /// No description provided for @hostCameraClose.
  ///
  /// In en, this message translates to:
  /// **'Turn off camera'**
  String get hostCameraClose;

  /// No description provided for @hostCameraCloseFailed.
  ///
  /// In en, this message translates to:
  /// **'The camera could not be turned off. Disconnect the session to stop it.'**
  String get hostCameraCloseFailed;

  /// No description provided for @settingsHostSecCameraTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow viewing the camera when nobody is here'**
  String get settingsHostSecCameraTitle;

  /// No description provided for @settingsHostSecCameraHint.
  ///
  /// In en, this message translates to:
  /// **'On: someone who connects without anybody here to approve (a saved password, a trusted device) can turn on this computer\'s camera and see the room, with no question asked. Off (the default): every camera request needs somebody here to agree. Either way the control window shows while the camera is on and turns it off with one press.'**
  String get settingsHostSecCameraHint;

  /// No description provided for @hostElevateWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Administrator access request'**
  String get hostElevateWindowTitle;

  /// No description provided for @hostElevateHeadline.
  ///
  /// In en, this message translates to:
  /// **'{name} is asking for administrator access'**
  String hostElevateHeadline(String name);

  /// No description provided for @hostElevateIntro.
  ///
  /// In en, this message translates to:
  /// **'They want to use this computer with administrator rights.'**
  String get hostElevateIntro;

  /// No description provided for @hostElevateStepUac.
  ///
  /// In en, this message translates to:
  /// **'If you allow it, Windows asks you to confirm (UAC). A standard account also needs an administrator\'s password, which only you can enter.'**
  String get hostElevateStepUac;

  /// No description provided for @hostElevateStepScope.
  ///
  /// In en, this message translates to:
  /// **'They will be able to operate administrator windows, UAC prompts and the lock screen.'**
  String get hostElevateStepScope;

  /// No description provided for @hostElevateStepRestore.
  ///
  /// In en, this message translates to:
  /// **'When you press End administrator mode or quit the app, this computer goes back to normal automatically.'**
  String get hostElevateStepRestore;

  /// No description provided for @hostAdminModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Administrator mode'**
  String get hostAdminModeTitle;

  /// No description provided for @hostAdminModeHint.
  ///
  /// In en, this message translates to:
  /// **'They can operate administrator windows, UAC prompts and the lock screen.'**
  String get hostAdminModeHint;

  /// No description provided for @hostAdminModeEnd.
  ///
  /// In en, this message translates to:
  /// **'End administrator mode'**
  String get hostAdminModeEnd;

  /// No description provided for @hostAdminModeEndFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not end administrator mode. Try again.'**
  String get hostAdminModeEndFailed;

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
  /// **'{name} was disconnected because KubeDesk quit.'**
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

  /// No description provided for @hostPanelWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote control active'**
  String get hostPanelWindowTitle;

  /// No description provided for @hostPanelExpand.
  ///
  /// In en, this message translates to:
  /// **'Show what they can do'**
  String get hostPanelExpand;

  /// No description provided for @hostPanelCollapse.
  ///
  /// In en, this message translates to:
  /// **'Collapse'**
  String get hostPanelCollapse;

  /// No description provided for @hostPanelAllowedTitle.
  ///
  /// In en, this message translates to:
  /// **'They can currently'**
  String get hostPanelAllowedTitle;

  /// No description provided for @hostPanelShow.
  ///
  /// In en, this message translates to:
  /// **'Show control window'**
  String get hostPanelShow;

  /// No description provided for @hostPanelPermissionShort.
  ///
  /// In en, this message translates to:
  /// **'System permission missing. Open for details.'**
  String get hostPanelPermissionShort;

  /// No description provided for @hostPanelNeedsScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'Screen recording is not allowed on this computer, so they cannot see anything.'**
  String get hostPanelNeedsScreenRecording;

  /// No description provided for @hostPanelNeedsAccessibility.
  ///
  /// In en, this message translates to:
  /// **'Accessibility is not allowed on this computer, so they can watch but cannot use the keyboard or mouse.'**
  String get hostPanelNeedsAccessibility;

  /// No description provided for @hostPanelOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get hostPanelOpenSettings;

  /// No description provided for @hostPanelSourceUser.
  ///
  /// In en, this message translates to:
  /// **'You allowed it'**
  String get hostPanelSourceUser;

  /// No description provided for @hostPanelSourceAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto-allowed: unattended access'**
  String get hostPanelSourceAuto;

  /// No description provided for @hostPanelSourceAutoTip.
  ///
  /// In en, this message translates to:
  /// **'Nobody here approved this connection. It used the unattended-access password, or an administrator policy let it in.'**
  String get hostPanelSourceAutoTip;

  /// No description provided for @hostPathDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get hostPathDirect;

  /// No description provided for @hostPathRelay.
  ///
  /// In en, this message translates to:
  /// **'Via relay'**
  String get hostPathRelay;

  /// Bytes this computer sent (up arrow) and received (down arrow) in the session, each already formatted with its unit
  ///
  /// In en, this message translates to:
  /// **'Traffic (approx.): ↑ {sent}  ↓ {received}'**
  String hostTrafficLine(String sent, String received);

  /// No description provided for @hostTrafficHint.
  ///
  /// In en, this message translates to:
  /// **'Data this computer sent (↑) and received (↓) in this session. Counted after encryption, without the overhead of the connection itself, so the figure is approximate.'**
  String get hostTrafficHint;

  /// No description provided for @hostActivityInput.
  ///
  /// In en, this message translates to:
  /// **'Using keyboard and mouse'**
  String get hostActivityInput;

  /// No description provided for @hostActivityClipboard.
  ///
  /// In en, this message translates to:
  /// **'Using the clipboard'**
  String get hostActivityClipboard;

  /// No description provided for @hostActivityFile.
  ///
  /// In en, this message translates to:
  /// **'Transferring files'**
  String get hostActivityFile;

  /// No description provided for @hostActivityTerminal.
  ///
  /// In en, this message translates to:
  /// **'Using a terminal'**
  String get hostActivityTerminal;

  /// No description provided for @hostPanelTabPermissions.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get hostPanelTabPermissions;

  /// No description provided for @hostPanelTabChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get hostPanelTabChat;

  /// Shown while a controller on a phone has one window of this computer resized to fit its screen
  ///
  /// In en, this message translates to:
  /// **'“{title}” was resized to a phone layout. It will be restored when the controller disconnects.'**
  String hostWorkspaceAdjusted(String title);

  /// The same note on the slim bar, where there is room for one line
  ///
  /// In en, this message translates to:
  /// **'“{title}” resized for a phone. Restored on disconnect.'**
  String hostWorkspaceAdjustedShort(String title);

  /// Shown instead of the resize note while the window of a phone controller lives on a virtual display
  ///
  /// In en, this message translates to:
  /// **'Using a virtual display for the phone workspace. “{title}” will be restored when the controller disconnects.'**
  String hostWorkspaceVirtual(String title);

  /// The same note on the slim bar, where there is room for one line
  ///
  /// In en, this message translates to:
  /// **'Virtual display for the phone. Restored on disconnect.'**
  String get hostWorkspaceVirtualShort;

  /// Stands for a window whose title and app name are both empty
  ///
  /// In en, this message translates to:
  /// **'A window'**
  String get hostWorkspaceAnyWindow;

  /// No description provided for @hostPanelOutsideNote.
  ///
  /// In en, this message translates to:
  /// **'Greyed-out items are outside what you approved. They need to reconnect and ask again.'**
  String get hostPanelOutsideNote;

  /// No description provided for @hostSessionsSummaryMax.
  ///
  /// In en, this message translates to:
  /// **'{allowed} on · up to {max} approved'**
  String hostSessionsSummaryMax(int allowed, int max);

  /// No description provided for @hostSessionsSummaryPlain.
  ///
  /// In en, this message translates to:
  /// **'{allowed} on'**
  String hostSessionsSummaryPlain(int allowed);

  /// No description provided for @hostChatOpen.
  ///
  /// In en, this message translates to:
  /// **'Chat with {name}'**
  String hostChatOpen(String name);

  /// No description provided for @hostChatClose.
  ///
  /// In en, this message translates to:
  /// **'Close chat'**
  String get hostChatClose;

  /// No description provided for @hostChatUnread.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 new message} other{{count} new messages}}'**
  String hostChatUnread(int count);

  /// No description provided for @hostChatEmpty.
  ///
  /// In en, this message translates to:
  /// **'No messages yet. Say hello to the person controlling this computer.'**
  String get hostChatEmpty;

  /// No description provided for @hostBackendService.
  ///
  /// In en, this message translates to:
  /// **'Hosted by the background service (sign-in screen, administrator windows and unattended access all work)'**
  String get hostBackendService;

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

  /// No description provided for @hostChatGroupEmpty.
  ///
  /// In en, this message translates to:
  /// **'No messages yet. Say hello to everyone controlling this computer.'**
  String get hostChatGroupEmpty;

  /// No description provided for @hostChatGroupHint.
  ///
  /// In en, this message translates to:
  /// **'Chat with everyone controlling this computer'**
  String get hostChatGroupHint;

  /// No description provided for @hostChatGroupOpen.
  ///
  /// In en, this message translates to:
  /// **'Open the group chat'**
  String get hostChatGroupOpen;

  /// Shown on the home card, in place of the passwords, to a Remote Desktop sign-in that is not the account signed in at the computer itself
  ///
  /// In en, this message translates to:
  /// **'Passwords are only shown to the account signed in at this computer'**
  String get hostServiceReadOnlyDifferentUser;

  /// Shown on the home card, in place of the passwords, when nobody is signed in at the computer itself and this sign-in is not an administrator
  ///
  /// In en, this message translates to:
  /// **'While nobody is signed in at the computer, only a local administrator can see the password'**
  String get hostServiceReadOnlyVacantConsole;

  /// Shown on the home card, in place of the passwords, when the background service gives no reason
  ///
  /// In en, this message translates to:
  /// **'The control panel isn\'t available right now'**
  String get hostServiceReadOnlyUnavailable;

  /// No description provided for @hostServiceSessionSelectable.
  ///
  /// In en, this message translates to:
  /// **'When someone connects, they can choose to enter your Remote Desktop session'**
  String get hostServiceSessionSelectable;

  /// No description provided for @hostServiceInfoTitle.
  ///
  /// In en, this message translates to:
  /// **'Background service and Remote Desktop'**
  String get hostServiceInfoTitle;

  /// No description provided for @hostServiceInfoServiceHeading.
  ///
  /// In en, this message translates to:
  /// **'The background service'**
  String get hostServiceInfoServiceHeading;

  /// No description provided for @hostServiceInfoService.
  ///
  /// In en, this message translates to:
  /// **'This computer is hosted by the background service. Its ID and name are the same in every sign-in, and they aren\'t secret.'**
  String get hostServiceInfoService;

  /// No description provided for @hostServiceInfoPasswordHeading.
  ///
  /// In en, this message translates to:
  /// **'Who can see the passwords'**
  String get hostServiceInfoPasswordHeading;

  /// No description provided for @hostServiceInfoPassword.
  ///
  /// In en, this message translates to:
  /// **'The one-time and fixed passwords are shown only to the account signed in at the computer itself (the console). While nobody is signed in there, only a local administrator can see them.'**
  String get hostServiceInfoPassword;

  /// No description provided for @hostServiceInfoSessionHeading.
  ///
  /// In en, this message translates to:
  /// **'How others choose a session'**
  String get hostServiceInfoSessionHeading;

  /// No description provided for @hostServiceInfoSession.
  ///
  /// In en, this message translates to:
  /// **'After someone connects and is verified, they can choose which signed-in session to enter: the one at the computer, or a Remote Desktop session.'**
  String get hostServiceInfoSession;

  /// Small tag on the home card of a Linux desktop, where this computer can be controlled with limits (X11, or Wayland through the desktop portal).
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get hostSupportExperimentalTag;

  /// Note under the tag when no background service hosts this Linux computer (the AppImage, or the service is not installed).
  ///
  /// In en, this message translates to:
  /// **'Others can connect only while this app is open. Unattended access, the lock screen and the login screen are not supported.'**
  String get hostSupportExperimentalBody;

  /// Note under the tag when the Linux background service (a systemd service from the deb package) hosts this computer.
  ///
  /// In en, this message translates to:
  /// **'The background service starts with this computer, so others can connect even when this app is closed. Turn on unattended access in Settings.'**
  String get hostSupportServiceBody;

  /// Note under the tag when the Linux background service is installed but stopped, so the app hosts the computer itself.
  ///
  /// In en, this message translates to:
  /// **'The background service is installed but not running. For now, others can connect only while this app is open.'**
  String get hostSupportServiceStoppedBody;

  /// Line under the note on a Wayland desktop whose portal remembers the permission.
  ///
  /// In en, this message translates to:
  /// **'The first time someone connects, the system asks you to choose the screen to share and to allow control. It won’t ask again.'**
  String get hostSupportConsentOnce;

  /// Line under the note on a Wayland desktop whose portal asks again for every new sharing session (for example Ubuntu 22.04).
  ///
  /// In en, this message translates to:
  /// **'Every new connection makes the system ask you to confirm sharing, so someone has to be at this computer to allow it.'**
  String get hostSupportConsentEachTime;

  /// Line under the note on a Wayland desktop whose portal offers no remote input.
  ///
  /// In en, this message translates to:
  /// **'This computer’s desktop portal can only share the screen. Others can see it but can’t control it.'**
  String get hostSupportViewOnly;

  /// No description provided for @hostSupportUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'This computer can’t be controlled for now'**
  String get hostSupportUnavailableTitle;

  /// No description provided for @hostSupportWaylandBody.
  ///
  /// In en, this message translates to:
  /// **'This is a Wayland session. Sharing its screen needs the desktop portal, which isn’t supported yet. You can still control other devices.'**
  String get hostSupportWaylandBody;

  /// No description provided for @hostSupportWaylandHow.
  ///
  /// In en, this message translates to:
  /// **'To be controlled: sign out, then choose the X11 (Xorg) session on the login screen.'**
  String get hostSupportWaylandHow;

  /// No description provided for @hostSupportNoDisplayBody.
  ///
  /// In en, this message translates to:
  /// **'No display was found. You can still control other devices.'**
  String get hostSupportNoDisplayBody;

  /// Reason shown when a Wayland session has no desktop portal with screen sharing.
  ///
  /// In en, this message translates to:
  /// **'This is a Wayland session, and the desktop portal that shares the screen is missing. You can still control other devices.'**
  String get hostSupportPortalBody;

  /// First way out when the desktop portal is missing; the package names stay as they are.
  ///
  /// In en, this message translates to:
  /// **'To be controlled: install xdg-desktop-portal-gnome (GNOME) or xdg-desktop-portal-kde (KDE), then restart this app.'**
  String get hostSupportPortalInstall;

  /// Second way out when the desktop portal is missing.
  ///
  /// In en, this message translates to:
  /// **'Or sign out and choose the X11 (Xorg) session on the login screen.'**
  String get hostSupportPortalOrX11;

  /// No description provided for @hostSupportSettingsNote.
  ///
  /// In en, this message translates to:
  /// **'Settings for being controlled, such as passwords and approval, appear here once this computer can be controlled.'**
  String get hostSupportSettingsNote;

  /// macOS only. Switch that lets a desktop controller or a second screen use virtual displays on this computer: add one, make the screen match its window, or extend this computer's desktop to another device
  ///
  /// In en, this message translates to:
  /// **'Allow controllers and second screens to use virtual displays (experimental)'**
  String get settingsHostSecRemoteVirtualTitle;

  /// Windows only. Same switch as the macOS one, without the experimental note: the virtual display driver is a supported component
  ///
  /// In en, this message translates to:
  /// **'Allow controllers and second screens to use virtual displays'**
  String get settingsHostSecRemoteVirtualTitleWindows;

  /// No description provided for @settingsHostSecRemoteVirtualHintWindows.
  ///
  /// In en, this message translates to:
  /// **'When on, a controller you let control this computer can add virtual displays and have the screen match its window, and another device can be a second screen of this computer. Needs the virtual display driver; it is installed in the row below. Off by default.'**
  String get settingsHostSecRemoteVirtualHintWindows;

  /// No description provided for @settingsHostSecRemoteVirtualHint.
  ///
  /// In en, this message translates to:
  /// **'When on, a desktop controller you let control this computer can use virtual displays here. It can add a virtual display and work on it, or have the screen match its window: this computer then gets a virtual main screen as large as the controller\'s window, the windows on this computer\'s screen are moved onto it, and they are put back when it ends.\nIt can also pick one app of this computer and use it in a window of its own, as a remote app: that app\'s windows are moved to a virtual screen of their own, the menu bar and the Dock stay on this computer\'s screen, and the windows are put back when it ends.\nWhat happens on a virtual screen cannot be seen on this computer\'s screens. While one is in use, the control window says so and lets you end it at any time.\nMatching the window also needs the Accessibility permission, to move the windows. A remote app needs it as well, and Screen Recording too.\nThe same switch lets another device be a second screen of this computer: a virtual screen is added next to the main one and shown on that device.\nIt depends on a private macOS interface that Apple may change, so it can stop working after an update. Off by default.'**
  String get settingsHostSecRemoteVirtualHint;

  /// macOS only. Read-only row below the virtual displays switch: the shortcut shown next to it, and the button on the Mac's real screen, put everything back while a controller has the screen matching its window
  ///
  /// In en, this message translates to:
  /// **'Quick restore during window matching'**
  String get settingsHostSecMatchRestoreTitle;

  /// No description provided for @settingsHostSecMatchRestoreHint.
  ///
  /// In en, this message translates to:
  /// **'While a controller has the screen match its window, press {shortcut}, or click “Restore Now” on this computer\'s real screen, to end it and put the screens and windows back at once.'**
  String settingsHostSecMatchRestoreHint(String shortcut);

  /// No description provided for @hostVirtualDisplayTitle.
  ///
  /// In en, this message translates to:
  /// **'Virtual display in use {width}×{height}'**
  String hostVirtualDisplayTitle(int width, int height);

  /// No description provided for @hostVirtualDisplayBody.
  ///
  /// In en, this message translates to:
  /// **'{name} added it. What happens on it cannot be seen on this computer\'s screens.'**
  String hostVirtualDisplayBody(String name);

  /// No description provided for @hostVirtualDisplaySlim.
  ///
  /// In en, this message translates to:
  /// **'Virtual display in use {width}×{height} · {name}'**
  String hostVirtualDisplaySlim(int width, int height, String name);

  /// No description provided for @hostVirtualDisplayRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get hostVirtualDisplayRemove;

  /// No description provided for @hostVirtualDisplayRemoveFailed.
  ///
  /// In en, this message translates to:
  /// **'The virtual display could not be removed. Try again.'**
  String get hostVirtualDisplayRemoveFailed;

  /// No description provided for @hostMatchWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Window matching in use {width}×{height}'**
  String hostMatchWindowTitle(int width, int height);

  /// No description provided for @hostMatchWindowBody.
  ///
  /// In en, this message translates to:
  /// **'{name} has this screen match their window. Your windows were moved to the virtual screen and are put back when it ends.'**
  String hostMatchWindowBody(String name);

  /// No description provided for @hostMatchWindowSlim.
  ///
  /// In en, this message translates to:
  /// **'Window matching in use {width}×{height} · {name}'**
  String hostMatchWindowSlim(int width, int height, String name);

  /// No description provided for @hostMatchWindowEnd.
  ///
  /// In en, this message translates to:
  /// **'End'**
  String get hostMatchWindowEnd;

  /// No description provided for @hostMatchWindowEndFailed.
  ///
  /// In en, this message translates to:
  /// **'Window matching could not be ended. Try again.'**
  String get hostMatchWindowEndFailed;

  /// Title of the box on the controlled computer that lists who is in the voice call of several controllers
  ///
  /// In en, this message translates to:
  /// **'Voice'**
  String get hostVoiceGroupTitle;

  /// How many people are in the voice call, next to its title
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person} other{{count} people}}'**
  String hostVoiceGroupCount(int count);

  /// Screen reader label of the title row of the voice box. The count is already written out, such as 3 people
  ///
  /// In en, this message translates to:
  /// **'Voice, {count}'**
  String hostVoiceGroupLabel(String count);

  /// Screen reader label of one person in the voice box: the name, then what they are doing in the call
  ///
  /// In en, this message translates to:
  /// **'{name}, {status}'**
  String hostVoiceGroupRowLabel(String name, String status);

  /// No description provided for @hostVoiceGroupTalking.
  ///
  /// In en, this message translates to:
  /// **'Talking'**
  String get hostVoiceGroupTalking;

  /// No description provided for @hostVoiceGroupInCall.
  ///
  /// In en, this message translates to:
  /// **'In the call'**
  String get hostVoiceGroupInCall;

  /// No description provided for @hostVoiceGroupMuted.
  ///
  /// In en, this message translates to:
  /// **'Muted'**
  String get hostVoiceGroupMuted;

  /// Status of the line for this computer in the voice box, while it is neither talking nor muted
  ///
  /// In en, this message translates to:
  /// **'This computer is in the call'**
  String get hostVoiceGroupLocalIn;

  /// Shown in place of the line for this computer while the controllers talk and this computer is not in the call
  ///
  /// In en, this message translates to:
  /// **'Remote participants are on a call. This computer has not joined'**
  String get hostVoiceGroupLocalOut;

  /// No description provided for @hostVoiceGroupJoin.
  ///
  /// In en, this message translates to:
  /// **'Join'**
  String get hostVoiceGroupJoin;

  /// Tooltip and screen reader label of the Join button of this computer
  ///
  /// In en, this message translates to:
  /// **'Join voice'**
  String get hostVoiceGroupJoinLabel;

  /// No description provided for @hostVoiceGroupLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave voice'**
  String get hostVoiceGroupLeave;

  /// Tooltip of the button that turns off the microphone of one controller
  ///
  /// In en, this message translates to:
  /// **'Mute {name}'**
  String hostVoiceGroupMuteSomeone(String name);

  /// Tooltip of the greyed-out mute button of a controller who is muted already
  ///
  /// In en, this message translates to:
  /// **'{name} is muted and can unmute themselves'**
  String hostVoiceGroupAlreadyMuted(String name);

  /// Toast when the button that joins the running voice call is pressed after the call ended
  ///
  /// In en, this message translates to:
  /// **'This call has already ended'**
  String get hostVoiceGroupJoinEnded;

  /// Toast when this computer could not open its microphone or speaker to join the running voice call
  ///
  /// In en, this message translates to:
  /// **'The audio devices of this computer are not available right now'**
  String get hostVoiceGroupJoinUnavailable;

  /// Last line of the voice box in the small window when more people are in the call than it has room for
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 more person} other{{count} more people}}'**
  String hostVoiceGroupMore(int count);

  /// Quiet note on the home device card while the app runs without being installed.
  ///
  /// In en, this message translates to:
  /// **'Running without installing: it can’t be reached after you sign out or restart, and it can’t operate UAC prompts or the sign-in screen.'**
  String get installPortableNote;

  /// Link under the portable note on the home device card; opens the install dialog.
  ///
  /// In en, this message translates to:
  /// **'Install on this computer'**
  String get installAction;

  /// Button that opens the install dialog (settings and setup guide).
  ///
  /// In en, this message translates to:
  /// **'Install…'**
  String get installActionShort;

  /// Button that opens the install dialog when the app is installed without the service.
  ///
  /// In en, this message translates to:
  /// **'Reinstall…'**
  String get installReinstall;

  /// No description provided for @installedNoServiceHint.
  ///
  /// In en, this message translates to:
  /// **'Installed without the unattended service. Install again with the service option on to turn it on.'**
  String get installedNoServiceHint;

  /// No description provided for @installDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Install KubeDesk'**
  String get installDialogTitle;

  /// No description provided for @installIntro.
  ///
  /// In en, this message translates to:
  /// **'Once installed on this computer:'**
  String get installIntro;

  /// No description provided for @installBenefitStartup.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk runs automatically at startup'**
  String get installBenefitStartup;

  /// No description provided for @installBenefitLock.
  ///
  /// In en, this message translates to:
  /// **'The lock screen and sign-in screen can be controlled'**
  String get installBenefitLock;

  /// No description provided for @installBenefitUac.
  ///
  /// In en, this message translates to:
  /// **'UAC administrator prompts can be operated'**
  String get installBenefitUac;

  /// No description provided for @installBenefitShortcut.
  ///
  /// In en, this message translates to:
  /// **'A Start menu shortcut'**
  String get installBenefitShortcut;

  /// No description provided for @installBenefitNeedsService.
  ///
  /// In en, this message translates to:
  /// **'needs the service'**
  String get installBenefitNeedsService;

  /// No description provided for @installOptionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Options'**
  String get installOptionsTitle;

  /// No description provided for @installOptionShortcut.
  ///
  /// In en, this message translates to:
  /// **'Desktop shortcut'**
  String get installOptionShortcut;

  /// No description provided for @installOptionShortcutHint.
  ///
  /// In en, this message translates to:
  /// **'Put a KubeDesk icon on the desktop.'**
  String get installOptionShortcutHint;

  /// No description provided for @installOptionService.
  ///
  /// In en, this message translates to:
  /// **'Unattended service'**
  String get installOptionService;

  /// No description provided for @installOptionServiceHint.
  ///
  /// In en, this message translates to:
  /// **'Runs at startup so this computer can be reached any time, even at the lock screen.'**
  String get installOptionServiceHint;

  /// No description provided for @installNoteUac.
  ///
  /// In en, this message translates to:
  /// **'Windows will ask for administrator confirmation once.'**
  String get installNoteUac;

  /// No description provided for @installNoteId.
  ///
  /// In en, this message translates to:
  /// **'The device ID stays the same. If this computer had the service installed before, that ID is kept.'**
  String get installNoteId;

  /// No description provided for @installNoteFirewall.
  ///
  /// In en, this message translates to:
  /// **'Installing adds the firewall rule, so Windows stops asking about the firewall.'**
  String get installNoteFirewall;

  /// Privacy line at the end of the install options, before the link to the privacy page.
  ///
  /// In en, this message translates to:
  /// **'After installing, the app keeps using the server you chose now. Automatic update checks can be turned off in Settings.'**
  String get installNotePrivacy;

  /// No description provided for @installButton.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get installButton;

  /// No description provided for @installStepElevating.
  ///
  /// In en, this message translates to:
  /// **'Waiting for administrator approval'**
  String get installStepElevating;

  /// No description provided for @installStepElevatingHint.
  ///
  /// In en, this message translates to:
  /// **'The Windows prompt can sit behind other windows. Look for it on the taskbar.'**
  String get installStepElevatingHint;

  /// No description provided for @installStepCopying.
  ///
  /// In en, this message translates to:
  /// **'Copying files'**
  String get installStepCopying;

  /// No description provided for @installStepService.
  ///
  /// In en, this message translates to:
  /// **'Installing the service'**
  String get installStepService;

  /// No description provided for @installStepDone.
  ///
  /// In en, this message translates to:
  /// **'Finished'**
  String get installStepDone;

  /// Spoken description of one install step.
  ///
  /// In en, this message translates to:
  /// **'{step}, {state, select, done{done} active{in progress} other{waiting}}'**
  String installStepState(String step, String state);

  /// No description provided for @installKeepOpen.
  ///
  /// In en, this message translates to:
  /// **'Keep KubeDesk open until this finishes.'**
  String get installKeepOpen;

  /// No description provided for @installDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Installed'**
  String get installDoneTitle;

  /// No description provided for @installDoneBody.
  ///
  /// In en, this message translates to:
  /// **'Reopen KubeDesk from where it was installed. This window closes and the installed copy opens.'**
  String get installDoneBody;

  /// No description provided for @installRelaunch.
  ///
  /// In en, this message translates to:
  /// **'Reopen installed app'**
  String get installRelaunch;

  /// No description provided for @installRelaunching.
  ///
  /// In en, this message translates to:
  /// **'Reopening…'**
  String get installRelaunching;

  /// No description provided for @installLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get installLater;

  /// No description provided for @installFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The installation didn’t finish'**
  String get installFailedTitle;

  /// No description provided for @installRelaunchFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t reopen KubeDesk'**
  String get installRelaunchFailedTitle;

  /// No description provided for @installBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'A remote session is still running'**
  String get installBusyTitle;

  /// No description provided for @installBusyBody.
  ///
  /// In en, this message translates to:
  /// **'End the active sessions first, then try again.'**
  String get installBusyBody;

  /// No description provided for @installLauncherMissingTitle.
  ///
  /// In en, this message translates to:
  /// **'Can’t install from here'**
  String get installLauncherMissingTitle;

  /// No description provided for @installLauncherMissingBody.
  ///
  /// In en, this message translates to:
  /// **'This copy wasn’t started from the single-file launcher (a development build, for example), so it can’t be installed from inside the app.'**
  String get installLauncherMissingBody;

  /// No description provided for @uninstallTileTitle.
  ///
  /// In en, this message translates to:
  /// **'Uninstall KubeDesk'**
  String get uninstallTileTitle;

  /// No description provided for @uninstallTileHint.
  ///
  /// In en, this message translates to:
  /// **'Removes the program and its background service from this computer. Your device identity and settings are kept.'**
  String get uninstallTileHint;

  /// No description provided for @uninstallTileButton.
  ///
  /// In en, this message translates to:
  /// **'Uninstall…'**
  String get uninstallTileButton;

  /// No description provided for @uninstallDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Uninstall KubeDesk?'**
  String get uninstallDialogTitle;

  /// No description provided for @uninstallBodyRemoves.
  ///
  /// In en, this message translates to:
  /// **'The program, its Start menu and desktop shortcuts and the background service will be removed from this computer.'**
  String get uninstallBodyRemoves;

  /// No description provided for @uninstallBodyKeeps.
  ///
  /// In en, this message translates to:
  /// **'Your device identity and settings are kept. If you install again later, this computer keeps the same ID.'**
  String get uninstallBodyKeeps;

  /// No description provided for @uninstallBodyExit.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk quits while it uninstalls, and Windows asks for administrator confirmation once.'**
  String get uninstallBodyExit;

  /// No description provided for @uninstallButton.
  ///
  /// In en, this message translates to:
  /// **'Uninstall'**
  String get uninstallButton;

  /// No description provided for @uninstallWorking.
  ///
  /// In en, this message translates to:
  /// **'Uninstalling…'**
  String get uninstallWorking;

  /// No description provided for @uninstallDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Uninstalled'**
  String get uninstallDoneTitle;

  /// No description provided for @uninstallDoneBody.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk was removed. Your device identity and settings were kept.'**
  String get uninstallDoneBody;

  /// No description provided for @uninstallFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The uninstall didn’t finish'**
  String get uninstallFailedTitle;

  /// No description provided for @installCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel install'**
  String get installCancel;

  /// No description provided for @installCancelling.
  ///
  /// In en, this message translates to:
  /// **'Cancelling…'**
  String get installCancelling;

  /// No description provided for @installCancelTooLate.
  ///
  /// In en, this message translates to:
  /// **'Setup has already started, so it can no longer be cancelled.'**
  String get installCancelTooLate;

  /// No description provided for @installTimeoutElevatingTitle.
  ///
  /// In en, this message translates to:
  /// **'The approval prompt timed out'**
  String get installTimeoutElevatingTitle;

  /// No description provided for @installTimeoutElevatingBody.
  ///
  /// In en, this message translates to:
  /// **'The Windows administrator prompt wasn’t answered in time, so nothing was changed. Try again and look for the prompt on the taskbar.'**
  String get installTimeoutElevatingBody;

  /// No description provided for @installTimeoutSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'This is taking longer than expected'**
  String get installTimeoutSetupTitle;

  /// No description provided for @installTimeoutSetupBody.
  ///
  /// In en, this message translates to:
  /// **'The setup program didn’t report back in time. It may still be working in the background, and this window follows what it does.'**
  String get installTimeoutSetupBody;

  /// No description provided for @installStalledWait.
  ///
  /// In en, this message translates to:
  /// **'You can close this window. Trying again is possible once setup has stopped.'**
  String get installStalledWait;

  /// No description provided for @installDetails.
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get installDetails;

  /// No description provided for @installDetailsHide.
  ///
  /// In en, this message translates to:
  /// **'Hide details'**
  String get installDetailsHide;

  /// No description provided for @installDetailsNote.
  ///
  /// In en, this message translates to:
  /// **'As reported by the installer, in English:'**
  String get installDetailsNote;

  /// No description provided for @installReasonUnsupportedWindows.
  ///
  /// In en, this message translates to:
  /// **'This version of Windows isn’t supported.'**
  String get installReasonUnsupportedWindows;

  /// No description provided for @installReasonInvalidDirectory.
  ///
  /// In en, this message translates to:
  /// **'The folder to install into can’t be used. Check that it exists and that you may write to it.'**
  String get installReasonInvalidDirectory;

  /// No description provided for @installReasonRuntimeMissing.
  ///
  /// In en, this message translates to:
  /// **'A runtime component this app needs is missing from this computer.'**
  String get installReasonRuntimeMissing;

  /// No description provided for @installReasonRegistry.
  ///
  /// In en, this message translates to:
  /// **'Windows didn’t accept the registration of the app.'**
  String get installReasonRegistry;

  /// No description provided for @installReasonFilesInUse.
  ///
  /// In en, this message translates to:
  /// **'Some files couldn’t be written or removed because they are in use. Close other programs that use KubeDesk and try again.'**
  String get installReasonFilesInUse;

  /// No description provided for @installReasonServiceStop.
  ///
  /// In en, this message translates to:
  /// **'The background service couldn’t be stopped.'**
  String get installReasonServiceStop;

  /// No description provided for @installReasonServiceInstall.
  ///
  /// In en, this message translates to:
  /// **'The background service couldn’t be installed.'**
  String get installReasonServiceInstall;

  /// No description provided for @installReasonServiceStart.
  ///
  /// In en, this message translates to:
  /// **'The background service was installed but didn’t start.'**
  String get installReasonServiceStart;

  /// No description provided for @installReasonServiceRemove.
  ///
  /// In en, this message translates to:
  /// **'The background service couldn’t be removed.'**
  String get installReasonServiceRemove;

  /// No description provided for @installReasonFirewall.
  ///
  /// In en, this message translates to:
  /// **'The firewall rule couldn’t be set up.'**
  String get installReasonFirewall;

  /// No description provided for @installReasonShortcuts.
  ///
  /// In en, this message translates to:
  /// **'The shortcuts couldn’t be set up.'**
  String get installReasonShortcuts;

  /// No description provided for @installReasonBusy.
  ///
  /// In en, this message translates to:
  /// **'Another setup step is still running. Try again in a moment.'**
  String get installReasonBusy;

  /// No description provided for @installReasonAppExit.
  ///
  /// In en, this message translates to:
  /// **'The installed KubeDesk didn’t close in time. Close it yourself and try again.'**
  String get installReasonAppExit;

  /// No description provided for @installReasonUnknown.
  ///
  /// In en, this message translates to:
  /// **'The setup program stopped for a reason it didn’t name.'**
  String get installReasonUnknown;

  /// Title of the dialog shown when an installer of a newer version is opened while the app is installed.
  ///
  /// In en, this message translates to:
  /// **'Install {product} {version}?'**
  String installerOfferNewerTitle(String product, String version);

  /// Small label above the installed version number in the installer dialog.
  ///
  /// In en, this message translates to:
  /// **'Installed'**
  String get installerOfferInstalledLabel;

  /// Small label above the version number of the newer installer.
  ///
  /// In en, this message translates to:
  /// **'New version'**
  String get installerOfferNewLabel;

  /// Small label above the version number of an installer that is older than the installed version.
  ///
  /// In en, this message translates to:
  /// **'This installer'**
  String get installerOfferThisInstallerLabel;

  /// Screen reader text of the installed to new version picture.
  ///
  /// In en, this message translates to:
  /// **'Installed {installed}, new version {version}'**
  String installerOfferVersionsNewer(String installed, String version);

  /// Screen reader text of the installed to older version picture.
  ///
  /// In en, this message translates to:
  /// **'Installed {installed}, this installer {version}'**
  String installerOfferVersionsOlder(String installed, String version);

  /// No description provided for @installerOfferStepAdmin.
  ///
  /// In en, this message translates to:
  /// **'Needs administrator approval. Windows will ask you to confirm.'**
  String get installerOfferStepAdmin;

  /// No description provided for @installerOfferStepClose.
  ///
  /// In en, this message translates to:
  /// **'Closes {product} for everyone using this computer, and restarts the background service briefly.'**
  String installerOfferStepClose(String product);

  /// No description provided for @installerOfferStepReopen.
  ///
  /// In en, this message translates to:
  /// **'Opens again by itself when it’s done.'**
  String get installerOfferStepReopen;

  /// No description provided for @installerOfferFile.
  ///
  /// In en, this message translates to:
  /// **'Installer file: {name}'**
  String installerOfferFile(String name);

  /// No description provided for @installerOfferLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get installerOfferLater;

  /// No description provided for @installerOfferInstall.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get installerOfferInstall;

  /// No description provided for @installerOfferRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get installerOfferRetry;

  /// No description provided for @installerOfferPreparing.
  ///
  /// In en, this message translates to:
  /// **'Getting ready to install…'**
  String get installerOfferPreparing;

  /// No description provided for @installerOfferBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'End your remote sessions first'**
  String get installerOfferBusyTitle;

  /// No description provided for @installerOfferBusyBody.
  ///
  /// In en, this message translates to:
  /// **'Installing closes {product} and cuts any session that’s running. End them, then choose Install.'**
  String installerOfferBusyBody(String product);

  /// No description provided for @installerOfferFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t start the install'**
  String get installerOfferFailedTitle;

  /// No description provided for @installerOfferFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Try again. If it keeps failing, open the installer again later.'**
  String get installerOfferFailedBody;

  /// No description provided for @installerOfferFailedWith.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t start the install: {error}'**
  String installerOfferFailedWith(String error);

  /// No description provided for @installerOfferOlderTitle.
  ///
  /// In en, this message translates to:
  /// **'Go back to an older version?'**
  String get installerOfferOlderTitle;

  /// No description provided for @installerOfferOlderLead.
  ///
  /// In en, this message translates to:
  /// **'This installer ({version}) is older than the installed version ({installed}).'**
  String installerOfferOlderLead(String version, String installed);

  /// No description provided for @installerOfferOlderNote.
  ///
  /// In en, this message translates to:
  /// **'An older version may not be able to read settings saved by a newer one. Automatic updates will also offer the newer version again.'**
  String get installerOfferOlderNote;

  /// No description provided for @installerOfferKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep current version'**
  String get installerOfferKeep;

  /// No description provided for @installerOfferInstallOlder.
  ///
  /// In en, this message translates to:
  /// **'Install older version'**
  String get installerOfferInstallOlder;

  /// Quiet notice when the opened installer is the version that is already installed.
  ///
  /// In en, this message translates to:
  /// **'This version ({version}) is already installed'**
  String installerOfferSame(String version);

  /// Action on that notice; repairs a damaged installation.
  ///
  /// In en, this message translates to:
  /// **'Reinstall'**
  String get installerOfferReinstall;

  /// No description provided for @installerOfferReinstallBusy.
  ///
  /// In en, this message translates to:
  /// **'End your remote sessions first, then reinstall.'**
  String get installerOfferReinstallBusy;

  /// Quiet notice when the opened file is not a readable installer of this product.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t recognize this installer'**
  String get installerOfferUnrecognized;

  /// Quiet notice after the app opened again once the installer finished.
  ///
  /// In en, this message translates to:
  /// **'Updated to {product} {version}'**
  String installerOutcomeSucceeded(String product, String version);

  /// No description provided for @installerOutcomeCancelled.
  ///
  /// In en, this message translates to:
  /// **'{version} wasn’t installed: administrator approval was cancelled. Open the installer again whenever you want to install it.'**
  String installerOutcomeCancelled(String version);

  /// No description provided for @installerOutcomeFailed.
  ///
  /// In en, this message translates to:
  /// **'{version} wasn’t installed'**
  String installerOutcomeFailed(String version);

  /// No description provided for @installerOutcomeFailedWith.
  ///
  /// In en, this message translates to:
  /// **'{version} wasn’t installed: {error}'**
  String installerOutcomeFailedWith(String version, String error);

  /// No description provided for @kvmSwitchTitle.
  ///
  /// In en, this message translates to:
  /// **'Share keyboard and mouse'**
  String get kvmSwitchTitle;

  /// No description provided for @kvmSwitchBody.
  ///
  /// In en, this message translates to:
  /// **'When on, several computers share one keyboard and mouse: move the pointer over the edge of the screen and it carries on at the computer next to it.'**
  String get kvmSwitchBody;

  /// No description provided for @kvmOffNote.
  ///
  /// In en, this message translates to:
  /// **'While it is off, this computer does not capture its keyboard and mouse and does not receive anybody\'s input.'**
  String get kvmOffNote;

  /// No description provided for @kvmStatusIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get kvmStatusIdle;

  /// No description provided for @kvmStatusSending.
  ///
  /// In en, this message translates to:
  /// **'Input handed to {name}'**
  String kvmStatusSending(String name);

  /// No description provided for @kvmStatusReceiving.
  ///
  /// In en, this message translates to:
  /// **'Receiving input from {name}'**
  String kvmStatusReceiving(String name);

  /// No description provided for @kvmPeerUnknown.
  ///
  /// In en, this message translates to:
  /// **'another device'**
  String get kvmPeerUnknown;

  /// No description provided for @kvmCaptureOnlyTitle.
  ///
  /// In en, this message translates to:
  /// **'This system can only receive'**
  String get kvmCaptureOnlyTitle;

  /// No description provided for @kvmCaptureOnlyBody.
  ///
  /// In en, this message translates to:
  /// **'This computer can receive the keyboard and mouse of other computers, but it can\'t hand its own keyboard and mouse to them yet.'**
  String get kvmCaptureOnlyBody;

  /// No description provided for @kvmMembersTitle.
  ///
  /// In en, this message translates to:
  /// **'Devices in the group'**
  String get kvmMembersTitle;

  /// No description provided for @kvmMemberThis.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get kvmMemberThis;

  /// No description provided for @kvmMemberOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get kvmMemberOffline;

  /// No description provided for @kvmMemberDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get kvmMemberDirect;

  /// No description provided for @kvmMemberRelay.
  ///
  /// In en, this message translates to:
  /// **'Relay only'**
  String get kvmMemberRelay;

  /// No description provided for @kvmMemberRelayTip.
  ///
  /// In en, this message translates to:
  /// **'Only a relayed route exists. Sharing needs a direct connection.'**
  String get kvmMemberRelayTip;

  /// No description provided for @kvmHandTo.
  ///
  /// In en, this message translates to:
  /// **'Hand over'**
  String get kvmHandTo;

  /// No description provided for @kvmHandToTip.
  ///
  /// In en, this message translates to:
  /// **'Hand the keyboard and mouse to {name}'**
  String kvmHandToTip(String name);

  /// No description provided for @kvmTakeBack.
  ///
  /// In en, this message translates to:
  /// **'Take back'**
  String get kvmTakeBack;

  /// No description provided for @kvmRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}'**
  String kvmRemove(String name);

  /// No description provided for @kvmMembersEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No other device has joined'**
  String get kvmMembersEmptyTitle;

  /// No description provided for @kvmMembersEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Invite a device below. It shows up here once the other side accepts. Turn on keyboard and mouse sharing on that computer too.'**
  String get kvmMembersEmptyBody;

  /// No description provided for @kvmCandidatesTitle.
  ///
  /// In en, this message translates to:
  /// **'Devices you can invite'**
  String get kvmCandidatesTitle;

  /// No description provided for @kvmCandidatesNone.
  ///
  /// In en, this message translates to:
  /// **'No computer to invite right now. Turn on keyboard and mouse sharing on the other computer, and check that both are on the same network.'**
  String get kvmCandidatesNone;

  /// No description provided for @kvmInvite.
  ///
  /// In en, this message translates to:
  /// **'Invite'**
  String get kvmInvite;

  /// No description provided for @kvmInvited.
  ///
  /// In en, this message translates to:
  /// **'Waiting for them to accept…'**
  String get kvmInvited;

  /// No description provided for @kvmInviteAgain.
  ///
  /// In en, this message translates to:
  /// **'Invite again'**
  String get kvmInviteAgain;

  /// No description provided for @kvmSameAccount.
  ///
  /// In en, this message translates to:
  /// **'Same account'**
  String get kvmSameAccount;

  /// No description provided for @kvmGroupFullNote.
  ///
  /// In en, this message translates to:
  /// **'A group has at most 4 devices. Remove one before inviting another.'**
  String get kvmGroupFullNote;

  /// No description provided for @kvmLayoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Arrangement'**
  String get kvmLayoutTitle;

  /// No description provided for @kvmLayoutBody.
  ///
  /// In en, this message translates to:
  /// **'Drag the screens to where they really stand, like the display arrangement of the system. A screen snaps to the edge of another when you let go. Move the pointer over a shared edge to carry on at that device.'**
  String get kvmLayoutBody;

  /// No description provided for @kvmLayoutKeyboard.
  ///
  /// In en, this message translates to:
  /// **'With the keyboard: select a screen, press Space to pick it up, move it with the arrow keys and press Space again to put it down. Esc cancels.'**
  String get kvmLayoutKeyboard;

  /// No description provided for @kvmLayoutThis.
  ///
  /// In en, this message translates to:
  /// **'This computer'**
  String get kvmLayoutThis;

  /// No description provided for @kvmLayoutScreen.
  ///
  /// In en, this message translates to:
  /// **'Screen {n}'**
  String kvmLayoutScreen(int n);

  /// No description provided for @kvmLayoutScreenLabel.
  ///
  /// In en, this message translates to:
  /// **'{name}, {screen}, {width} × {height}'**
  String kvmLayoutScreenLabel(String name, String screen, int width, int height);

  /// No description provided for @kvmLayoutAuto.
  ///
  /// In en, this message translates to:
  /// **'Line them up'**
  String get kvmLayoutAuto;

  /// No description provided for @kvmLayoutFloating.
  ///
  /// In en, this message translates to:
  /// **'A screen can\'t stand on its own. It has to touch another screen.'**
  String get kvmLayoutFloating;

  /// No description provided for @kvmLayoutDisconnected.
  ///
  /// In en, this message translates to:
  /// **'That would cut some screens off from the others. Every screen has to be connected to the rest.'**
  String get kvmLayoutDisconnected;

  /// No description provided for @kvmLayoutNoRoom.
  ///
  /// In en, this message translates to:
  /// **'There is no room for it there. It went back.'**
  String get kvmLayoutNoRoom;

  /// No description provided for @kvmLayoutSplit.
  ///
  /// In en, this message translates to:
  /// **'Some screens are not connected to the others yet. Drag them next to the rest.'**
  String get kvmLayoutSplit;

  /// No description provided for @kvmLayoutPickedUp.
  ///
  /// In en, this message translates to:
  /// **'Picked up. Move it with the arrow keys, Space puts it down.'**
  String get kvmLayoutPickedUp;

  /// No description provided for @kvmSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get kvmSettingsTitle;

  /// No description provided for @kvmHotkeyTitle.
  ///
  /// In en, this message translates to:
  /// **'Emergency release shortcut'**
  String get kvmHotkeyTitle;

  /// No description provided for @kvmHotkeyBody.
  ///
  /// In en, this message translates to:
  /// **'While the keyboard and mouse are on another device, this brings them back at once.'**
  String get kvmHotkeyBody;

  /// No description provided for @kvmHotkeyRecord.
  ///
  /// In en, this message translates to:
  /// **'Record new'**
  String get kvmHotkeyRecord;

  /// No description provided for @kvmHotkeyRecording.
  ///
  /// In en, this message translates to:
  /// **'Press the new keys…'**
  String get kvmHotkeyRecording;

  /// No description provided for @kvmHotkeyNeedsModifier.
  ///
  /// In en, this message translates to:
  /// **'Include at least one of Ctrl, Alt, Shift or Cmd, plus one other key.'**
  String get kvmHotkeyNeedsModifier;

  /// No description provided for @kvmHotkeyKeyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'That key can\'t be used. Try another one.'**
  String get kvmHotkeyKeyUnsupported;

  /// No description provided for @kvmHotkeyRejected.
  ///
  /// In en, this message translates to:
  /// **'That shortcut can\'t be used. Try another one.'**
  String get kvmHotkeyRejected;

  /// No description provided for @kvmModifierTitle.
  ///
  /// In en, this message translates to:
  /// **'Hold Shift to switch'**
  String get kvmModifierTitle;

  /// No description provided for @kvmModifierBody.
  ///
  /// In en, this message translates to:
  /// **'The pointer only carries on at the next device when Shift is held as it reaches the edge. Keeps you from slipping off by accident.'**
  String get kvmModifierBody;

  /// No description provided for @kvmTranslateTitle.
  ///
  /// In en, this message translates to:
  /// **'Match typed characters'**
  String get kvmTranslateTitle;

  /// No description provided for @kvmTranslateBody.
  ///
  /// In en, this message translates to:
  /// **'Off: keys are matched by their position (best for shortcuts and games). On: printable keys type the same character the keyboard shows, which helps when the layouts differ. Dead keys and input methods work better with it off.'**
  String get kvmTranslateBody;

  /// No description provided for @kvmSwapTitle.
  ///
  /// In en, this message translates to:
  /// **'Swap Ctrl and Command with {name}'**
  String kvmSwapTitle(String name);

  /// No description provided for @kvmSwapBody.
  ///
  /// In en, this message translates to:
  /// **'The Ctrl key of Windows works as Command on the Mac, so copy and paste feel the same on both.'**
  String get kvmSwapBody;

  /// No description provided for @kvmLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave group'**
  String get kvmLeave;

  /// No description provided for @kvmLeaveBody.
  ///
  /// In en, this message translates to:
  /// **'This computer stops sharing its keyboard and mouse with the group.'**
  String get kvmLeaveBody;

  /// No description provided for @kvmLeaveConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave the group?'**
  String get kvmLeaveConfirmTitle;

  /// No description provided for @kvmLeaveConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'You will have to be invited again to join.'**
  String get kvmLeaveConfirmBody;

  /// No description provided for @kvmRemoveConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}?'**
  String kvmRemoveConfirmTitle(String name);

  /// No description provided for @kvmRemoveConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'{name} stops sharing the keyboard and mouse with this computer. Invite it again to bring it back.'**
  String kvmRemoveConfirmBody(String name);

  /// No description provided for @kvmRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get kvmRemoveConfirm;

  /// No description provided for @kvmPermAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'Accessibility permission needed'**
  String get kvmPermAccessTitle;

  /// No description provided for @kvmPermAccessBody.
  ///
  /// In en, this message translates to:
  /// **'Sharing has to control the keyboard and mouse. In System Settings > Privacy & Security > Accessibility, switch KubeDesk on.'**
  String get kvmPermAccessBody;

  /// No description provided for @kvmPermInputTitle.
  ///
  /// In en, this message translates to:
  /// **'Input Monitoring permission needed'**
  String get kvmPermInputTitle;

  /// No description provided for @kvmPermInputBody.
  ///
  /// In en, this message translates to:
  /// **'This Mac can receive keyboard and mouse input from other computers. To switch from this Mac to another computer, turn on KubeDesk in System Settings > Privacy & Security > Input Monitoring.'**
  String get kvmPermInputBody;

  /// No description provided for @kvmPermBothTitle.
  ///
  /// In en, this message translates to:
  /// **'Two system permissions needed'**
  String get kvmPermBothTitle;

  /// No description provided for @kvmPermBothBody.
  ///
  /// In en, this message translates to:
  /// **'In System Settings > Privacy & Security, switch KubeDesk on under both Accessibility and Input Monitoring.'**
  String get kvmPermBothBody;

  /// No description provided for @kvmPermOpenAccess.
  ///
  /// In en, this message translates to:
  /// **'Open Accessibility settings'**
  String get kvmPermOpenAccess;

  /// No description provided for @kvmPermOpenInput.
  ///
  /// In en, this message translates to:
  /// **'Open Input Monitoring settings'**
  String get kvmPermOpenInput;

  /// No description provided for @kvmPermRestartHint.
  ///
  /// In en, this message translates to:
  /// **'If nothing changes here after you allow it, quit KubeDesk and open it again.'**
  String get kvmPermRestartHint;

  /// No description provided for @kvmPermOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t open System Settings. Open it by hand.'**
  String get kvmPermOpenFailed;

  /// No description provided for @kvmSecureTitle.
  ///
  /// In en, this message translates to:
  /// **'An app is taking a password'**
  String get kvmSecureTitle;

  /// No description provided for @kvmSecureBody.
  ///
  /// In en, this message translates to:
  /// **'The keyboard can\'t be handed to other devices for now. It works again once the password field is closed.'**
  String get kvmSecureBody;

  /// No description provided for @kvmElevatedTitle.
  ///
  /// In en, this message translates to:
  /// **'An app running as administrator is in front'**
  String get kvmElevatedTitle;

  /// No description provided for @kvmElevatedBody.
  ///
  /// In en, this message translates to:
  /// **'The keyboard and mouse can\'t move to other devices while it\'s in front. Switch to another window and it works again.'**
  String get kvmElevatedBody;

  /// No description provided for @kvmErrorNeedsDirectTitle.
  ///
  /// In en, this message translates to:
  /// **'A direct connection is needed'**
  String get kvmErrorNeedsDirectTitle;

  /// No description provided for @kvmErrorNeedsDirectBody.
  ///
  /// In en, this message translates to:
  /// **'Sharing only works over a direct connection on the local network or in your private network. A relay or a proxy adds too much delay, so it is not used. Put both computers on the same network, turn off the proxy, or wait until the private network has a direct route, then try again.'**
  String get kvmErrorNeedsDirectBody;

  /// No description provided for @kvmErrorPermissionTitle.
  ///
  /// In en, this message translates to:
  /// **'A system permission is missing'**
  String get kvmErrorPermissionTitle;

  /// No description provided for @kvmErrorPermissionBody.
  ///
  /// In en, this message translates to:
  /// **'Allow Accessibility and Input Monitoring for KubeDesk in System Settings first, as described above.'**
  String get kvmErrorPermissionBody;

  /// No description provided for @kvmErrorAccessibilityTitle.
  ///
  /// In en, this message translates to:
  /// **'Accessibility permission needed to join'**
  String get kvmErrorAccessibilityTitle;

  /// No description provided for @kvmErrorAccessibilityBody.
  ///
  /// In en, this message translates to:
  /// **'On the Mac joining the group, turn on KubeDesk in System Settings > Privacy & Security > Accessibility, then try again.'**
  String get kvmErrorAccessibilityBody;

  /// No description provided for @kvmErrorDesktopUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'The desktop is unavailable'**
  String get kvmErrorDesktopUnavailableTitle;

  /// No description provided for @kvmErrorDesktopUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'Unlock the computer and return to its desktop, then try again.'**
  String get kvmErrorDesktopUnavailableBody;

  /// No description provided for @kvmErrorAlreadyGroupedTitle.
  ///
  /// In en, this message translates to:
  /// **'Already in another group'**
  String get kvmErrorAlreadyGroupedTitle;

  /// No description provided for @kvmErrorAlreadyGroupedBody.
  ///
  /// In en, this message translates to:
  /// **'Leave the current group on the invited computer before trying again.'**
  String get kvmErrorAlreadyGroupedBody;

  /// No description provided for @kvmErrorJoinUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'The computer couldn\'t join'**
  String get kvmErrorJoinUnavailableTitle;

  /// No description provided for @kvmErrorJoinUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'Check that keyboard and mouse sharing is on and the desktop is available on the invited computer, then try again.'**
  String get kvmErrorJoinUnavailableBody;

  /// No description provided for @kvmErrorInviteDeclinedTitle.
  ///
  /// In en, this message translates to:
  /// **'Invitation declined or expired'**
  String get kvmErrorInviteDeclinedTitle;

  /// No description provided for @kvmErrorInviteDeclinedBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer declined the invitation or did not respond in time. You can invite it again.'**
  String get kvmErrorInviteDeclinedBody;

  /// No description provided for @kvmErrorRejectedTitle.
  ///
  /// In en, this message translates to:
  /// **'It did not work out'**
  String get kvmErrorRejectedTitle;

  /// No description provided for @kvmErrorRejectedBody.
  ///
  /// In en, this message translates to:
  /// **'The other side did not agree, or it is not a good moment to hand over the keyboard (for example a password is being typed). Try again in a moment.'**
  String get kvmErrorRejectedBody;

  /// No description provided for @kvmErrorUnsupportedTitle.
  ///
  /// In en, this message translates to:
  /// **'Sharing is not available here'**
  String get kvmErrorUnsupportedTitle;

  /// No description provided for @kvmErrorUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'This system or version does not support it yet, or keyboard and mouse sharing is switched off.'**
  String get kvmErrorUnsupportedBody;

  /// No description provided for @kvmErrorPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Turned off by policy'**
  String get kvmErrorPolicyTitle;

  /// No description provided for @kvmErrorPolicyBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator has turned off keyboard and mouse sharing. Contact your administrator.'**
  String get kvmErrorPolicyBody;

  /// No description provided for @kvmErrorGroupFullTitle.
  ///
  /// In en, this message translates to:
  /// **'The group is full'**
  String get kvmErrorGroupFullTitle;

  /// No description provided for @kvmErrorGroupFullBody.
  ///
  /// In en, this message translates to:
  /// **'A group has at most 4 devices. Remove one, then invite the new one.'**
  String get kvmErrorGroupFullBody;

  /// No description provided for @kvmErrorUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'That did not work'**
  String get kvmErrorUnknownTitle;

  /// No description provided for @kvmErrorUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get kvmErrorUnknownBody;

  /// No description provided for @kvmErrorDismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get kvmErrorDismiss;

  /// No description provided for @kvmInviteWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Sharing invitation'**
  String get kvmInviteWindowTitle;

  /// No description provided for @kvmInviteHeadline.
  ///
  /// In en, this message translates to:
  /// **'{name} invites you to share keyboard and mouse'**
  String kvmInviteHeadline(String name);

  /// No description provided for @kvmInviteExplain.
  ///
  /// In en, this message translates to:
  /// **'If you agree, the other computer can take over your keyboard and mouse when its pointer reaches the edge of its screen, and your keyboard and mouse can control it the same way.'**
  String get kvmInviteExplain;

  /// No description provided for @kvmInviteClipboard.
  ///
  /// In en, this message translates to:
  /// **'Each time the keyboard and mouse change hands, the clipboard is copied across once.'**
  String get kvmInviteClipboard;

  /// No description provided for @kvmInviteSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get kvmInviteSystem;

  /// No description provided for @kvmInviteCareful.
  ///
  /// In en, this message translates to:
  /// **'Agree only if you know this device.'**
  String get kvmInviteCareful;

  /// No description provided for @kvmInviteAllow.
  ///
  /// In en, this message translates to:
  /// **'Agree'**
  String get kvmInviteAllow;

  /// No description provided for @kvmIndicatorWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Keyboard and mouse sharing'**
  String get kvmIndicatorWindowTitle;

  /// No description provided for @kvmHandoverTitle.
  ///
  /// In en, this message translates to:
  /// **'The keyboard and mouse are on {name}'**
  String kvmHandoverTitle(String name);

  /// No description provided for @kvmHandoverBack.
  ///
  /// In en, this message translates to:
  /// **'Move the pointer back over the edge, or press'**
  String get kvmHandoverBack;

  /// No description provided for @kvmReceivingTitle.
  ///
  /// In en, this message translates to:
  /// **'{name} is using this computer\'s keyboard and mouse'**
  String kvmReceivingTitle(String name);

  /// No description provided for @kvmReceivingBody.
  ///
  /// In en, this message translates to:
  /// **'This is the keyboard and mouse sharing you agreed to.'**
  String get kvmReceivingBody;

  /// No description provided for @kvmReceivingOff.
  ///
  /// In en, this message translates to:
  /// **'Turn off sharing'**
  String get kvmReceivingOff;

  /// No description provided for @kvmBarReceiving.
  ///
  /// In en, this message translates to:
  /// **'{name} is controlling this computer with its keyboard and mouse (sharing)'**
  String kvmBarReceiving(String name);

  /// No description provided for @hostServiceTitle.
  ///
  /// In en, this message translates to:
  /// **'Background running: status and permissions'**
  String get hostServiceTitle;

  /// No description provided for @hostServiceBody.
  ///
  /// In en, this message translates to:
  /// **'The background process needs its own Screen Recording and Accessibility permissions. Turn it on or off with “Run in the background” above.'**
  String get hostServiceBody;

  /// No description provided for @hostServiceRunning.
  ///
  /// In en, this message translates to:
  /// **'Running in the background'**
  String get hostServiceRunning;

  /// No description provided for @hostServiceStopped.
  ///
  /// In en, this message translates to:
  /// **'Not running in the background'**
  String get hostServiceStopped;

  /// No description provided for @hostServiceNeedsApproval.
  ///
  /// In en, this message translates to:
  /// **'Allow the login item in System Settings to start it automatically.'**
  String get hostServiceNeedsApproval;

  /// No description provided for @hostServiceLoginSettings.
  ///
  /// In en, this message translates to:
  /// **'Login item settings'**
  String get hostServiceLoginSettings;

  /// No description provided for @hostServiceUninstall.
  ///
  /// In en, this message translates to:
  /// **'Turn off and remove the background process'**
  String get hostServiceUninstall;

  /// No description provided for @updateTitle.
  ///
  /// In en, this message translates to:
  /// **'Software updates'**
  String get updateTitle;

  /// No description provided for @updateDisabled.
  ///
  /// In en, this message translates to:
  /// **'No signed update channel is configured for this build.'**
  String get updateDisabled;

  /// No description provided for @updateCurrent.
  ///
  /// In en, this message translates to:
  /// **'You’re up to date'**
  String get updateCurrent;

  /// Installed version, under the "up to date" line
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String updateVersionLabel(String version);

  /// Under the "up to date" line; the time of day is already formatted
  ///
  /// In en, this message translates to:
  /// **'Last checked today at {time}'**
  String updateCheckedToday(String time);

  /// Under the "up to date" line; the time of day is already formatted
  ///
  /// In en, this message translates to:
  /// **'Last checked yesterday at {time}'**
  String updateCheckedYesterday(String time);

  /// For a check that was before yesterday; date and time are already formatted
  ///
  /// In en, this message translates to:
  /// **'Last checked {date} at {time}'**
  String updateCheckedOn(String date, String time);

  /// No description provided for @updateChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking for updates…'**
  String get updateChecking;

  /// No description provided for @updateAvailable.
  ///
  /// In en, this message translates to:
  /// **'Version {version} found. Getting ready to download…'**
  String updateAvailable(String version);

  /// No description provided for @updateManualAvailable.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is available. The Linux app needs the new package downloaded and installed by hand.'**
  String updateManualAvailable(String version);

  /// No description provided for @updateDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading version {version}'**
  String updateDownloading(String version);

  /// No description provided for @updateDownloadingHint.
  ///
  /// In en, this message translates to:
  /// **'It downloads in the background and is verified when it finishes. Nothing to do.'**
  String get updateDownloadingHint;

  /// No description provided for @updateReady.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is ready'**
  String updateReady(String version);

  /// No description provided for @updateReadyHint.
  ///
  /// In en, this message translates to:
  /// **'Restart to start using it.'**
  String get updateReadyHint;

  /// Shown next to the restart button while sessions are still running
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 session is in progress. Restarting waits for it to end, then updates automatically.} other{{count} sessions are in progress. Restarting waits for them to end, then updates automatically.}}'**
  String updateReadySessions(int count);

  /// No description provided for @updateWaitForSessions.
  ///
  /// In en, this message translates to:
  /// **'Updates when sessions end ({count} in progress)'**
  String updateWaitForSessions(int count);

  /// Waiting phase when the last session just ended
  ///
  /// In en, this message translates to:
  /// **'Sessions have ended. Updating in a moment…'**
  String get updateWaitConfirming;

  /// No description provided for @updateWaitHint.
  ///
  /// In en, this message translates to:
  /// **'It restarts and reopens on its own once they are all done.'**
  String get updateWaitHint;

  /// No description provided for @updateCancelPending.
  ///
  /// In en, this message translates to:
  /// **'Cancel update'**
  String get updateCancelPending;

  /// No description provided for @updateRestartNow.
  ///
  /// In en, this message translates to:
  /// **'Restart now'**
  String get updateRestartNow;

  /// No description provided for @updateForceTitle.
  ///
  /// In en, this message translates to:
  /// **'Restart and update now?'**
  String get updateForceTitle;

  /// No description provided for @updateForceConfirmation.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{This will disconnect 1 active session.} other{This will disconnect {count} active sessions.}} The app restarts to update and reopens afterwards. Disconnected sessions are not restored.'**
  String updateForceConfirmation(int count);

  /// No description provided for @updateInstalling.
  ///
  /// In en, this message translates to:
  /// **'Installing the update…'**
  String get updateInstalling;

  /// No description provided for @updateInstallingHint.
  ///
  /// In en, this message translates to:
  /// **'The app reopens by itself when it is done.'**
  String get updateInstallingHint;

  /// No description provided for @updateCheck.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get updateCheck;

  /// No description provided for @updateRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get updateRetry;

  /// No description provided for @updateFailNetwork.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t reach the update server'**
  String get updateFailNetwork;

  /// No description provided for @updateFailNetworkAdvice.
  ///
  /// In en, this message translates to:
  /// **'Check that this computer is online. If you use a proxy, make sure its settings are right.'**
  String get updateFailNetworkAdvice;

  /// Button in the failed update row that opens the network proxy settings
  ///
  /// In en, this message translates to:
  /// **'Proxy settings'**
  String get updateFailProxy;

  /// No description provided for @updateFailVerify.
  ///
  /// In en, this message translates to:
  /// **'The downloaded update didn’t pass verification, so it wasn’t installed'**
  String get updateFailVerify;

  /// No description provided for @updateFailVerifyAdvice.
  ///
  /// In en, this message translates to:
  /// **'The file may be incomplete or was changed on the way. Trying again downloads it afresh. If it keeps happening, try another network.'**
  String get updateFailVerifyAdvice;

  /// No description provided for @updateFailDisk.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save the update to disk'**
  String get updateFailDisk;

  /// No description provided for @updateFailDiskAdvice.
  ///
  /// In en, this message translates to:
  /// **'Make sure the disk has free space and isn’t read-only, then try again.'**
  String get updateFailDiskAdvice;

  /// No description provided for @updateFailDenied.
  ///
  /// In en, this message translates to:
  /// **'The installation was cancelled or isn’t allowed'**
  String get updateFailDenied;

  /// No description provided for @updateFailDeniedAdvice.
  ///
  /// In en, this message translates to:
  /// **'If the system asked for permission, choose Allow, then try again.'**
  String get updateFailDeniedAdvice;

  /// No description provided for @updateFailService.
  ///
  /// In en, this message translates to:
  /// **'The background update service isn’t responding'**
  String get updateFailService;

  /// No description provided for @updateFailServiceAdvice.
  ///
  /// In en, this message translates to:
  /// **'Try again in a moment. If it keeps happening, restart the app and try again.'**
  String get updateFailServiceAdvice;

  /// No description provided for @updateFailGeneric.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong while updating'**
  String get updateFailGeneric;

  /// No description provided for @updateFailGenericAdvice.
  ///
  /// In en, this message translates to:
  /// **'Try again in a moment. If it keeps happening, please send us the technical details.'**
  String get updateFailGenericAdvice;

  /// Toggle under a failed update that shows the updater’s own message
  ///
  /// In en, this message translates to:
  /// **'Technical details'**
  String get updateFailDetails;

  /// No description provided for @updateNotesAction.
  ///
  /// In en, this message translates to:
  /// **'What’s new'**
  String get updateNotesAction;

  /// No description provided for @updateNotesTitle.
  ///
  /// In en, this message translates to:
  /// **'What’s new in {version}'**
  String updateNotesTitle(String version);

  /// Opens the full release notes from the short preview in the settings
  ///
  /// In en, this message translates to:
  /// **'View all'**
  String get updateNotesAll;

  /// Small label above the first lines of the release notes of a ready update
  ///
  /// In en, this message translates to:
  /// **'In this update'**
  String get updateNotesPreviewLabel;

  /// No description provided for @releaseNotesLinkFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t open the browser. The link is {url}'**
  String releaseNotesLinkFailed(String url);

  /// No description provided for @whatsNewTitle.
  ///
  /// In en, this message translates to:
  /// **'Updated to {version}'**
  String whatsNewTitle(String version);

  /// No description provided for @whatsNewSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Here’s what’s new in this version.'**
  String get whatsNewSubtitle;

  /// No description provided for @whatsNewDismiss.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get whatsNewDismiss;

  /// No description provided for @updateInstall.
  ///
  /// In en, this message translates to:
  /// **'Restart to update'**
  String get updateInstall;

  /// No description provided for @updateAutoCheckTitle.
  ///
  /// In en, this message translates to:
  /// **'Check for updates automatically'**
  String get updateAutoCheckTitle;

  /// No description provided for @updateAutoCheckHint.
  ///
  /// In en, this message translates to:
  /// **'At startup and every 6 hours, downloads a small signed update manifest from the project website. A new version is then downloaded in the background. You can still check manually when it’s off.'**
  String get updateAutoCheckHint;

  /// No description provided for @updateAutoCheckSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save this setting. It may revert the next time the app starts.'**
  String get updateAutoCheckSaveFailed;

  /// No description provided for @updateAutoInstallTitle.
  ///
  /// In en, this message translates to:
  /// **'Update when idle'**
  String get updateAutoInstallTitle;

  /// No description provided for @updateAutoInstallHint.
  ///
  /// In en, this message translates to:
  /// **'With no sessions and no open windows (only in the tray or menu bar), after 10 idle minutes the update installs and the app reopens by itself.'**
  String get updateAutoInstallHint;

  /// No description provided for @updateDownloadNew.
  ///
  /// In en, this message translates to:
  /// **'Download new version'**
  String get updateDownloadNew;

  /// No description provided for @updateDownloadOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t open the browser. Download it from {url}'**
  String updateDownloadOpenFailed(String url);

  /// No description provided for @permissionGuideDesktopHint.
  ///
  /// In en, this message translates to:
  /// **'Turn on both for {product} so others can see and control this Mac. The background agent is authorised separately.'**
  String permissionGuideDesktopHint(String product);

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

  /// No description provided for @nearbyBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get nearbyBack;

  /// No description provided for @nearbySecondScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screen'**
  String get nearbySecondScreenTitle;

  /// No description provided for @nearbySecondScreenBody.
  ///
  /// In en, this message translates to:
  /// **'Use a tablet, a phone or another computer as an extra display for this one.'**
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

  /// No description provided for @nearbyLanHint.
  ///
  /// In en, this message translates to:
  /// **'Want to show this screen on a device nearby? Open Nearby devices.'**
  String get nearbyLanHint;

  /// No description provided for @nearbyLanAction.
  ///
  /// In en, this message translates to:
  /// **'Nearby devices'**
  String get nearbyLanAction;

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
  /// **'Cast to other devices'**
  String get castSendTitle;

  /// No description provided for @castReceiveHeading.
  ///
  /// In en, this message translates to:
  /// **'Receive from other devices'**
  String get castReceiveHeading;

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

  /// No description provided for @castReachServer.
  ///
  /// In en, this message translates to:
  /// **'Via the server'**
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

  /// No description provided for @castTargetActionTo.
  ///
  /// In en, this message translates to:
  /// **'Cast to {name}'**
  String castTargetActionTo(String name);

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

  /// No description provided for @castEndedOther.
  ///
  /// In en, this message translates to:
  /// **'The connection to the other device ended.'**
  String get castEndedOther;

  /// No description provided for @nearRemoteSessionBody.
  ///
  /// In en, this message translates to:
  /// **'Sign in at this computer to use this feature.'**
  String get nearRemoteSessionBody;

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

  /// No description provided for @castStop.
  ///
  /// In en, this message translates to:
  /// **'Stop casting'**
  String get castStop;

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

  /// No description provided for @castReceivingControl.
  ///
  /// In en, this message translates to:
  /// **'You can operate it'**
  String get castReceivingControl;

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

  /// No description provided for @castOfferWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming cast'**
  String get castOfferWindowTitle;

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

  /// No description provided for @castViewerTitle.
  ///
  /// In en, this message translates to:
  /// **'{name} · {source}'**
  String castViewerTitle(String name, String source);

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

  /// No description provided for @castViewerControlHint.
  ///
  /// In en, this message translates to:
  /// **'The sender lets you operate this screen.'**
  String get castViewerControlHint;

  /// No description provided for @castViewerExitFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Exit full screen'**
  String get castViewerExitFullscreen;

  /// No description provided for @castViewerEnterFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Full screen'**
  String get castViewerEnterFullscreen;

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

  /// No description provided for @castBarSource.
  ///
  /// In en, this message translates to:
  /// **'Showing {source}'**
  String castBarSource(String source);

  /// No description provided for @castBarOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get castBarOpen;

  /// No description provided for @castWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Casting'**
  String get castWindowTitle;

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

  /// No description provided for @onboardingStepPermissions.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get onboardingStepPermissions;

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

  /// No description provided for @onboardingPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow remote control of this computer'**
  String get onboardingPermissionsTitle;

  /// No description provided for @onboardingPermissionsBody.
  ///
  /// In en, this message translates to:
  /// **'To let others see and control this computer, the system asks for two permissions. You can also grant them later from the home page.'**
  String get onboardingPermissionsBody;

  /// No description provided for @onboardingFinish.
  ///
  /// In en, this message translates to:
  /// **'Finish'**
  String get onboardingFinish;

  /// No description provided for @onboardingSkipForNow.
  ///
  /// In en, this message translates to:
  /// **'Skip for now'**
  String get onboardingSkipForNow;

  /// No description provided for @permissionGuideScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen recording'**
  String get permissionGuideScreenTitle;

  /// What Screen Recording is for, under its name on the permission page and in the floating guide.
  ///
  /// In en, this message translates to:
  /// **'Lets the other person see your screen.'**
  String get permissionGuideScreenBody;

  /// What happens while Screen Recording is off. Shown only while it is off.
  ///
  /// In en, this message translates to:
  /// **'Without it, they only see a black screen or your wallpaper.'**
  String get permissionGuideScreenOff;

  /// No description provided for @permissionGuideAccessibilityTitle.
  ///
  /// In en, this message translates to:
  /// **'Accessibility'**
  String get permissionGuideAccessibilityTitle;

  /// What Accessibility is for, under its name on the permission page and in the floating guide.
  ///
  /// In en, this message translates to:
  /// **'Lets the other person use your mouse and keyboard to help you. Clicking and typing in a remote app depend on it too.'**
  String get permissionGuideAccessibilityBody;

  /// What happens while Accessibility is off. Shown only while it is off.
  ///
  /// In en, this message translates to:
  /// **'Without it, they can only watch, not control.'**
  String get permissionGuideAccessibilityOff;

  /// Heading of the note on the background agent permission page.
  ///
  /// In en, this message translates to:
  /// **'Why ask for permissions again?'**
  String get permissionGuideAgentWhyTitle;

  /// No description provided for @permissionGuideAgentWhyBody.
  ///
  /// In en, this message translates to:
  /// **'The background agent is a separate small program, so the system treats it as another app and asks again. It keeps this Mac reachable when the screen is locked or the {product} window is closed. Without it, nobody can connect then.'**
  String permissionGuideAgentWhyBody(String product);

  /// No description provided for @permissionGuideAgentName.
  ///
  /// In en, this message translates to:
  /// **'In the System Settings list it is called “{name}”.'**
  String permissionGuideAgentName(String name);

  /// Reassurance under the permission steps: turning these on does not let anyone in by itself.
  ///
  /// In en, this message translates to:
  /// **'Nobody can connect without your password or your approval.'**
  String get permissionGuideReassure;

  /// No description provided for @permissionGuideGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted'**
  String get permissionGuideGranted;

  /// No description provided for @permissionGuideMissing.
  ///
  /// In en, this message translates to:
  /// **'Not granted'**
  String get permissionGuideMissing;

  /// No description provided for @permissionGuideOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open System Settings'**
  String get permissionGuideOpenSettings;

  /// No description provided for @permissionGuideRestartHint.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording takes effect after {product} restarts. The background agent restarts automatically.'**
  String permissionGuideRestartHint(String product);

  /// No description provided for @permissionGuideRecheck.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get permissionGuideRecheck;

  /// No description provided for @permissionGuideAllGranted.
  ///
  /// In en, this message translates to:
  /// **'All permissions are granted'**
  String get permissionGuideAllGranted;

  /// No description provided for @permissionGuideNotNeededTitle.
  ///
  /// In en, this message translates to:
  /// **'No extra permissions are needed'**
  String get permissionGuideNotNeededTitle;

  /// No description provided for @permissionGuideNotNeededBody.
  ///
  /// In en, this message translates to:
  /// **'This system does not require any manual permission setup.'**
  String get permissionGuideNotNeededBody;

  /// No description provided for @permissionGuideDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'System permissions'**
  String get permissionGuideDialogTitle;

  /// No description provided for @permissionGuideAgentDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Background agent permissions'**
  String get permissionGuideAgentDialogTitle;

  /// Second line of the permission intro on macOS: what happens after the button is pressed.
  ///
  /// In en, this message translates to:
  /// **'Choose Open System Settings and a small guide appears beside the window.'**
  String get permissionGuideHowItWorks;

  /// Button that quits the app and starts it again so a new permission takes effect.
  ///
  /// In en, this message translates to:
  /// **'Reopen app'**
  String get permissionGuideReopen;

  /// Status pill: the permission is on but only takes effect after the app reopens.
  ///
  /// In en, this message translates to:
  /// **'Reopen to apply'**
  String get permissionGuideNeedsRestart;

  /// No description provided for @permissionGuideReopenHint.
  ///
  /// In en, this message translates to:
  /// **'Reopen the app to apply this permission.'**
  String get permissionGuideReopenHint;

  /// Status pill while the guide next to System Settings is open for this permission.
  ///
  /// In en, this message translates to:
  /// **'Waiting to turn on'**
  String get permissionGuideInProgress;

  /// No description provided for @permissionGuideInProgressHint.
  ///
  /// In en, this message translates to:
  /// **'Follow the guide beside System Settings.'**
  String get permissionGuideInProgressHint;

  /// No description provided for @permissionGuideOpenAgain.
  ///
  /// In en, this message translates to:
  /// **'Open again'**
  String get permissionGuideOpenAgain;

  /// No description provided for @permissionGuideSettingsClosedHint.
  ///
  /// In en, this message translates to:
  /// **'System Settings was closed. Open it again when you are ready.'**
  String get permissionGuideSettingsClosedHint;

  /// No description provided for @permissionGuideInstallTitle.
  ///
  /// In en, this message translates to:
  /// **'Move {product} to Applications first'**
  String permissionGuideInstallTitle(String product);

  /// No description provided for @permissionGuideInstallBody.
  ///
  /// In en, this message translates to:
  /// **'Permissions follow the app\'s location. We will copy it to Applications and reopen it from there.'**
  String get permissionGuideInstallBody;

  /// No description provided for @permissionGuideInstallFinderBody.
  ///
  /// In en, this message translates to:
  /// **'In Finder, drag {product} from the disk image into Applications, then open it from there.'**
  String permissionGuideInstallFinderBody(String product);

  /// No description provided for @permissionGuideInstallTranslocatedBody.
  ///
  /// In en, this message translates to:
  /// **'Quit {product}. In Finder, drag the original app into Applications, then open it from there.'**
  String permissionGuideInstallTranslocatedBody(String product);

  /// No description provided for @permissionGuideInstallAgentNote.
  ///
  /// In en, this message translates to:
  /// **'The background agent lives inside {product}, so it moves with it.'**
  String permissionGuideInstallAgentNote(String product);

  /// No description provided for @permissionGuideInstallAction.
  ///
  /// In en, this message translates to:
  /// **'Copy to Applications & Open'**
  String get permissionGuideInstallAction;

  /// No description provided for @permissionGuideBusySessions.
  ///
  /// In en, this message translates to:
  /// **'End the active sessions and try again.'**
  String get permissionGuideBusySessions;

  /// No description provided for @permissionGuideErrorBusy.
  ///
  /// In en, this message translates to:
  /// **'System Settings is still opening. Try again in a moment.'**
  String get permissionGuideErrorBusy;

  /// No description provided for @permissionGuideErrorFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open System Settings. Try again.'**
  String get permissionGuideErrorFailed;

  /// No description provided for @permissionGuideErrorNoRestart.
  ///
  /// In en, this message translates to:
  /// **'Nothing needs a reopen right now.'**
  String get permissionGuideErrorNoRestart;

  /// Button in the floating guide beside System Settings that shows what the permission is for.
  ///
  /// In en, this message translates to:
  /// **'What’s this for?'**
  String get permissionGuidePanelWhy;

  /// Button in the floating guide that goes back from the explanation to the steps.
  ///
  /// In en, this message translates to:
  /// **'Hide'**
  String get permissionGuidePanelWhyClose;

  /// Why the background agent needs its own permissions, short enough for the floating guide.
  ///
  /// In en, this message translates to:
  /// **'The background agent is a separate small program, so the system asks again. It keeps this Mac reachable when the screen is locked or the window is closed.'**
  String get permissionGuidePanelAgentWhy;

  /// Spoken name of the app icon that can be dragged out of the floating guide.
  ///
  /// In en, this message translates to:
  /// **'Drag {product} into the list in System Settings'**
  String permissionGuidePanelDragLabel(String product);

  /// Spoken hint of the app icon that can be dragged out of the floating guide.
  ///
  /// In en, this message translates to:
  /// **'Drag this icon into the list of apps in System Settings.'**
  String get permissionGuidePanelDragHelp;

  /// Floating guide beside System Settings, before the window has appeared.
  ///
  /// In en, this message translates to:
  /// **'Opening System Settings…'**
  String get permissionGuidePanelWaiting;

  /// Floating guide title. The app icon shown below it is the thing to drag.
  ///
  /// In en, this message translates to:
  /// **'Drag {product} into the list'**
  String permissionGuidePanelDragTitle(String product);

  /// No description provided for @permissionGuidePanelDragHint.
  ///
  /// In en, this message translates to:
  /// **'Already listed? Just turn it on.'**
  String get permissionGuidePanelDragHint;

  /// Floating guide title above a picture of the list row with its switch.
  ///
  /// In en, this message translates to:
  /// **'Turn on {product}'**
  String permissionGuidePanelToggleTitle(String product);

  /// Shown next to a small app icon that can be dragged into the System Settings list.
  ///
  /// In en, this message translates to:
  /// **'Not in the list? Drag this icon in.'**
  String get permissionGuidePanelToggleHint;

  /// Floating guide success title; {permission} is a permission name such as Screen recording.
  ///
  /// In en, this message translates to:
  /// **'{permission} is on'**
  String permissionGuidePanelGrantedTitle(String permission);

  /// No description provided for @permissionGuidePanelGrantedRestart.
  ///
  /// In en, this message translates to:
  /// **'Reopen {product} to apply it.'**
  String permissionGuidePanelGrantedRestart(String product);

  /// No description provided for @permissionGuidePanelRestartTitle.
  ///
  /// In en, this message translates to:
  /// **'Reopen to finish'**
  String get permissionGuidePanelRestartTitle;

  /// No description provided for @permissionGuidePanelRestartBody.
  ///
  /// In en, this message translates to:
  /// **'Switch back to {product} and choose Reopen app.'**
  String permissionGuidePanelRestartBody(String product);

  /// No description provided for @permissionGuidePanelInstallTitle.
  ///
  /// In en, this message translates to:
  /// **'Move to Applications first'**
  String get permissionGuidePanelInstallTitle;

  /// No description provided for @permissionGuidePanelInstallBody.
  ///
  /// In en, this message translates to:
  /// **'Copy {product} to Applications and open it from there.'**
  String permissionGuidePanelInstallBody(String product);

  /// No description provided for @permissionGuidePanelInstallFinderBody.
  ///
  /// In en, this message translates to:
  /// **'In Finder, drag the original app into Applications.'**
  String get permissionGuidePanelInstallFinderBody;

  /// Privacy line under the server address field, before the link to the privacy page.
  ///
  /// In en, this message translates to:
  /// **'With the default server, the metadata a connection needs (device ID, IP address and so on) passes through the public server run by the project. You can enter your own server instead. Automatic update checks can be turned off in Settings.'**
  String get serverSetupPrivacy;

  /// Text of the link to the privacy page.
  ///
  /// In en, this message translates to:
  /// **'Privacy notice'**
  String get privacyLinkLabel;

  /// Address of the privacy page in the language of the app.
  ///
  /// In en, this message translates to:
  /// **'https://desk.usekube.com/en/privacy/'**
  String get privacyPageUrl;

  /// No description provided for @privacyLinkFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the browser. The privacy notice is at {url}'**
  String privacyLinkFailed(String url);

  /// No description provided for @powerCountChanged.
  ///
  /// In en, this message translates to:
  /// **'The number of people connected changed. Please confirm again'**
  String get powerCountChanged;

  /// No description provided for @rdpOpen.
  ///
  /// In en, this message translates to:
  /// **'Open with Remote Desktop'**
  String get rdpOpen;

  /// No description provided for @rdpOpening.
  ///
  /// In en, this message translates to:
  /// **'Opening Remote Desktop…'**
  String get rdpOpening;

  /// No description provided for @rdpIntroBody.
  ///
  /// In en, this message translates to:
  /// **'After you sign in, the other computer\'s screen locks. Sign in with the Windows account and password of that computer, not the KubeDesk password.'**
  String get rdpIntroBody;

  /// No description provided for @rdpIntroAddress.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop shows the address 127.0.0.1 and may say that it cannot verify the computer. Both are expected: the connection runs through KubeDesk, which has already verified and encrypted it.'**
  String get rdpIntroAddress;

  /// No description provided for @rdpNoAppTitle.
  ///
  /// In en, this message translates to:
  /// **'Windows App is not installed'**
  String get rdpNoAppTitle;

  /// No description provided for @rdpNoAppBody.
  ///
  /// In en, this message translates to:
  /// **'On a Mac, Remote Desktop opens in Windows App, a free app from Microsoft. Install it from the App Store, then try again.'**
  String get rdpNoAppBody;

  /// No description provided for @rdpNoAppGet.
  ///
  /// In en, this message translates to:
  /// **'Open the App Store'**
  String get rdpNoAppGet;

  /// No description provided for @rdpOffTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop is off on the other computer'**
  String get rdpOffTitle;

  /// No description provided for @rdpOffBody.
  ///
  /// In en, this message translates to:
  /// **'On that computer, open Settings › System › Remote Desktop and turn it on, then try again. Windows Home does not have this feature.'**
  String get rdpOffBody;

  /// No description provided for @rdpDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Port forwarding is not allowed'**
  String get rdpDeniedTitle;

  /// No description provided for @rdpDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop connects through port forwarding, which that computer does not allow.'**
  String get rdpDeniedBody;

  /// No description provided for @rdpDeniedHint.
  ///
  /// In en, this message translates to:
  /// **'An administrator can turn it on in the admin console: Policies › Permissions › Port forwarding. If that computer runs the portable edition of KubeDesk, also select Port forwarding there: Settings › Security of this device › Default permissions.'**
  String get rdpDeniedHint;

  /// No description provided for @rdpOldPeerTitle.
  ///
  /// In en, this message translates to:
  /// **'Update KubeDesk on the other computer'**
  String get rdpOldPeerTitle;

  /// No description provided for @rdpOldPeerBody.
  ///
  /// In en, this message translates to:
  /// **'The KubeDesk version on that computer would end the connection as soon as you sign in with Remote Desktop. Update it, then try again.'**
  String get rdpOldPeerBody;

  /// No description provided for @rdpClientFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop did not open'**
  String get rdpClientFailedTitle;

  /// No description provided for @rdpClientFailedBody.
  ///
  /// In en, this message translates to:
  /// **'The Remote Desktop app on this computer could not be started. The connection has been closed.'**
  String get rdpClientFailedBody;

  /// No description provided for @rdpTunnelTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote Desktop · {name}'**
  String rdpTunnelTitle(String name);

  /// No description provided for @rdpTunnelWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for you to sign in'**
  String get rdpTunnelWaiting;

  /// No description provided for @rdpTunnelConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get rdpTunnelConnected;

  /// No description provided for @rdpTunnelReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Connection interrupted, reconnecting'**
  String get rdpTunnelReconnecting;

  /// No description provided for @rdpTunnelLost.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get rdpTunnelLost;

  /// No description provided for @rdpTunnelReopen.
  ///
  /// In en, this message translates to:
  /// **'Open again'**
  String get rdpTunnelReopen;

  /// Tooltip of the button that puts a shortcut of a remote app in the Start menu or on the desktop
  ///
  /// In en, this message translates to:
  /// **'Shortcut'**
  String get appShortcutTooltip;

  /// No description provided for @appShortcutTooltipAdded.
  ///
  /// In en, this message translates to:
  /// **'Shortcut added. Click to manage it.'**
  String get appShortcutTooltipAdded;

  /// Line at the top of the shortcut menu on Windows
  ///
  /// In en, this message translates to:
  /// **'Open this app straight from the Start menu, the desktop or the taskbar, without opening KubeDesk first.'**
  String get appShortcutHint;

  /// Line at the top of the shortcut menu on a Mac
  ///
  /// In en, this message translates to:
  /// **'Open this app straight from Launchpad or the Dock, without opening KubeDesk first.'**
  String get appShortcutHintMac;

  /// No description provided for @appShortcutAddMenu.
  ///
  /// In en, this message translates to:
  /// **'Add to Start menu'**
  String get appShortcutAddMenu;

  /// No description provided for @appShortcutAddDesktop.
  ///
  /// In en, this message translates to:
  /// **'Add to desktop'**
  String get appShortcutAddDesktop;

  /// No description provided for @appShortcutAddApplications.
  ///
  /// In en, this message translates to:
  /// **'Add to Applications'**
  String get appShortcutAddApplications;

  /// No description provided for @appShortcutInMenu.
  ///
  /// In en, this message translates to:
  /// **'In the Start menu'**
  String get appShortcutInMenu;

  /// No description provided for @appShortcutOnDesktop.
  ///
  /// In en, this message translates to:
  /// **'On the desktop'**
  String get appShortcutOnDesktop;

  /// No description provided for @appShortcutInApplications.
  ///
  /// In en, this message translates to:
  /// **'In Applications'**
  String get appShortcutInApplications;

  /// No description provided for @appShortcutRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove shortcut'**
  String get appShortcutRemove;

  /// The name of the shortcut of a remote app, also the name of its group in the task bar: the app and the computer it runs on
  ///
  /// In en, this message translates to:
  /// **'{app} ({device})'**
  String appShortcutName(String app, String device);

  /// No description provided for @appShortcutDone.
  ///
  /// In en, this message translates to:
  /// **'Shortcut added'**
  String get appShortcutDone;

  /// No description provided for @appShortcutRemoved.
  ///
  /// In en, this message translates to:
  /// **'Shortcut removed'**
  String get appShortcutRemoved;

  /// No description provided for @appShortcutFailed.
  ///
  /// In en, this message translates to:
  /// **'The shortcut could not be added'**
  String get appShortcutFailed;

  /// No description provided for @appShortcutRemoveFailed.
  ///
  /// In en, this message translates to:
  /// **'The shortcut could not be removed'**
  String get appShortcutRemoveFailed;

  /// Last line of a notification of a remote app that is shown here: which app and which computer it came from
  ///
  /// In en, this message translates to:
  /// **'From {app} on {device}'**
  String appNotificationSource(String app, String device);

  /// No description provided for @trayOpenApp.
  ///
  /// In en, this message translates to:
  /// **'Open {product}'**
  String trayOpenApp(String product);

  /// No description provided for @trayRemoteApps.
  ///
  /// In en, this message translates to:
  /// **'Remote apps in use'**
  String get trayRemoteApps;

  /// Entry of a remote app in the tray menu while it has something unread: the badge is what the app shows on its icon
  ///
  /// In en, this message translates to:
  /// **'{label} · {badge} unread'**
  String trayAppUnread(String label, String badge);

  /// No description provided for @trayQuit.
  ///
  /// In en, this message translates to:
  /// **'Quit'**
  String get trayQuit;

  /// Title of the small card shown while a remote app opens from a shortcut, with the main window kept away
  ///
  /// In en, this message translates to:
  /// **'Opening {app} ({device})…'**
  String appLinkOpening(String app, String device);

  /// No description provided for @appLinkStepStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting {app} on the other computer…'**
  String appLinkStepStarting(String app);

  /// No description provided for @appLinkStepWindows.
  ///
  /// In en, this message translates to:
  /// **'Waiting for its window…'**
  String get appLinkStepWindows;

  /// No description provided for @appLinkHint.
  ///
  /// In en, this message translates to:
  /// **'Only the app\'s window will stay open.'**
  String get appLinkHint;

  /// No description provided for @appLinkFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'Why: {reason}'**
  String appLinkFailedMessage(String reason);

  /// No description provided for @settingsSectionRemoteApps.
  ///
  /// In en, this message translates to:
  /// **'Remote apps'**
  String get settingsSectionRemoteApps;

  /// Under the title "Island style" in the settings
  ///
  /// In en, this message translates to:
  /// **'How the control at the top of a remote app window looks until you open it.'**
  String get settingsIslandStyleHint;

  /// Under the choice "Capsule"
  ///
  /// In en, this message translates to:
  /// **'Shows the status in words'**
  String get settingsIslandCapsuleHint;

  /// Under the choice "Thin bar"
  ///
  /// In en, this message translates to:
  /// **'Shows the status by color and shape'**
  String get settingsIslandBarHint;

  /// No description provided for @settingsIslandHover.
  ///
  /// In en, this message translates to:
  /// **'Expand on hover'**
  String get settingsIslandHover;

  /// No description provided for @settingsIslandHoverHint.
  ///
  /// In en, this message translates to:
  /// **'When this is off, click the island to expand it.'**
  String get settingsIslandHoverHint;

  /// No description provided for @settingsKeepInTray.
  ///
  /// In en, this message translates to:
  /// **'Keep in the tray when the main window is closed'**
  String get settingsKeepInTray;

  /// No description provided for @settingsKeepInTrayHint.
  ///
  /// In en, this message translates to:
  /// **'While a remote app is open, closing the main window only hides it and the app windows keep working. Quit from the tray menu.'**
  String get settingsKeepInTrayHint;

  /// No description provided for @settingsKeepInMenuBar.
  ///
  /// In en, this message translates to:
  /// **'Keep in the menu bar when the main window is closed'**
  String get settingsKeepInMenuBar;

  /// No description provided for @settingsKeepInMenuBarHint.
  ///
  /// In en, this message translates to:
  /// **'While a remote app is open, closing the main window only hides it and the app windows keep working. Quit from the menu bar item.'**
  String get settingsKeepInMenuBarHint;

  /// No description provided for @settingsAppNotifications.
  ///
  /// In en, this message translates to:
  /// **'Notifications from remote apps'**
  String get settingsAppNotifications;

  /// No description provided for @settingsAppNotificationsHint.
  ///
  /// In en, this message translates to:
  /// **'Show what a remote app notifies on the other computer here too. Turn it off for each app and computer below. KubeDesk can only read what the other computer\'s system lets it read, so a notification can be missed.'**
  String get settingsAppNotificationsHint;

  /// No description provided for @settingsAppNotificationsEmpty.
  ///
  /// In en, this message translates to:
  /// **'The remote apps you use will be listed here.'**
  String get settingsAppNotificationsEmpty;

  /// No description provided for @settingsAppNotificationsFor.
  ///
  /// In en, this message translates to:
  /// **'Notifications from {app} on {device}'**
  String settingsAppNotificationsFor(String app, String device);

  /// No description provided for @settingsAppHasShortcut.
  ///
  /// In en, this message translates to:
  /// **'Shortcut'**
  String get settingsAppHasShortcut;

  /// No description provided for @secondUseTitle.
  ///
  /// In en, this message translates to:
  /// **'Use another device as a second screen'**
  String get secondUseTitle;

  /// No description provided for @secondUseBody.
  ///
  /// In en, this message translates to:
  /// **'Pick a device. It shows an extra screen of this computer, and you can work on it with that device\'s touch, mouse and keyboard.'**
  String get secondUseBody;

  /// No description provided for @secondUseAction.
  ///
  /// In en, this message translates to:
  /// **'Use as screen'**
  String get secondUseAction;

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

  /// No description provided for @secondUseEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No devices to use as a screen yet'**
  String get secondUseEmptyTitle;

  /// No description provided for @secondUseEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'On the other device, turn on “Receive casts” and it will show up here.'**
  String get secondUseEmptyBody;

  /// No description provided for @secondSessionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screens now'**
  String get secondSessionsTitle;

  /// No description provided for @secondSessionHost.
  ///
  /// In en, this message translates to:
  /// **'{name} is a second screen of this computer'**
  String secondSessionHost(String name);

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

  /// No description provided for @secondChangeSide.
  ///
  /// In en, this message translates to:
  /// **'Move it'**
  String get secondChangeSide;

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

  /// No description provided for @secondSideHostPrompt.
  ///
  /// In en, this message translates to:
  /// **'Choose a direction in this computer’s display layout'**
  String get secondSideHostPrompt;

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

  /// No description provided for @secondSupportNoDriverTitle.
  ///
  /// In en, this message translates to:
  /// **'The virtual display driver is not installed'**
  String get secondSupportNoDriverTitle;

  /// No description provided for @secondSupportNoDriverBody.
  ///
  /// In en, this message translates to:
  /// **'To use another device as a second screen, this computer needs the virtual display driver. It isn’t installed with KubeDesk by default; choose Install driver to add it.'**
  String get secondSupportNoDriverBody;

  /// No description provided for @secondSupportRemoteSessionTitle.
  ///
  /// In en, this message translates to:
  /// **'This is a Remote Desktop session'**
  String get secondSupportRemoteSessionTitle;

  /// No description provided for @secondSupportRemoteSessionBody.
  ///
  /// In en, this message translates to:
  /// **'Windows provides virtual displays only in the session signed in at this computer. Sign in at the computer, or disconnect Remote Desktop, and try again.'**
  String get secondSupportRemoteSessionBody;

  /// No description provided for @secondSupportOsTooOldTitle.
  ///
  /// In en, this message translates to:
  /// **'This system is too old'**
  String get secondSupportOsTooOldTitle;

  /// No description provided for @secondSupportOsTooOldBody.
  ///
  /// In en, this message translates to:
  /// **'This version of the system can\'t add a virtual display. Update the system, then come back.'**
  String get secondSupportOsTooOldBody;

  /// No description provided for @secondSupportDisabledTitle.
  ///
  /// In en, this message translates to:
  /// **'Virtual displays are turned off in Settings'**
  String get secondSupportDisabledTitle;

  /// No description provided for @secondSupportDisabledBody.
  ///
  /// In en, this message translates to:
  /// **'Turn on “Allow controllers and second screens to use virtual displays” in Settings. The same switch covers matching the screen to a window.'**
  String get secondSupportDisabledBody;

  /// No description provided for @secondSupportPlatformTitle.
  ///
  /// In en, this message translates to:
  /// **'This system can\'t host second screens yet'**
  String get secondSupportPlatformTitle;

  /// No description provided for @secondSupportPlatformBody.
  ///
  /// In en, this message translates to:
  /// **'Only Windows and Mac computers can use another device as a second screen. This device can still be the second screen of one of them.'**
  String get secondSupportPlatformBody;

  /// No description provided for @secondSupportPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Second screens are turned off by policy'**
  String get secondSupportPolicyTitle;

  /// No description provided for @secondSupportPolicyBody.
  ///
  /// In en, this message translates to:
  /// **'An administrator has turned off second screens. Contact your administrator.'**
  String get secondSupportPolicyBody;

  /// No description provided for @secondSupportOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Settings'**
  String get secondSupportOpenSettings;

  /// No description provided for @secondUseDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Use {name} as a second screen'**
  String secondUseDialogTitle(String name);

  /// No description provided for @secondUseCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Find the 6 digits on the other device, under “Receive casts”. Leave it empty and the other side has to tap Allow.'**
  String get secondUseCodeHint;

  /// No description provided for @secondUseStart.
  ///
  /// In en, this message translates to:
  /// **'Use as second screen'**
  String get secondUseStart;

  /// No description provided for @secondUseConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {name}…'**
  String secondUseConnecting(String name);

  /// No description provided for @secondUseWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to accept…'**
  String secondUseWaiting(String name);

  /// No description provided for @secondUseLive.
  ///
  /// In en, this message translates to:
  /// **'{name} is now a second screen'**
  String secondUseLive(String name);

  /// No description provided for @secondUseLiveBody.
  ///
  /// In en, this message translates to:
  /// **'Drag a window across the edge to move it there.'**
  String get secondUseLiveBody;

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
  /// **'The computer that would host the screen has no virtual display driver yet. On that computer, open Nearby devices › Second screen and install it.'**
  String get secondErrorNoDriverBody;

  /// No description provided for @secondErrorDisabledTitle.
  ///
  /// In en, this message translates to:
  /// **'Virtual displays are turned off'**
  String get secondErrorDisabledTitle;

  /// No description provided for @secondErrorDisabledBody.
  ///
  /// In en, this message translates to:
  /// **'Turn on “Allow controllers and second screens to use virtual displays” in Settings on the computer that hosts the screen.'**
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

  /// No description provided for @secondSessionToggleTitle.
  ///
  /// In en, this message translates to:
  /// **'Also use {name} as a second screen'**
  String secondSessionToggleTitle(String name);

  /// No description provided for @secondSessionToggleBody.
  ///
  /// In en, this message translates to:
  /// **'The screen of {name} shows an extra screen of this computer.'**
  String secondSessionToggleBody(String name);

  /// No description provided for @secondSessionSideMenu.
  ///
  /// In en, this message translates to:
  /// **'Where it sits'**
  String get secondSessionSideMenu;

  /// No description provided for @secondSessionToggleFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change the second screen. Try again.'**
  String get secondSessionToggleFailed;

  /// No description provided for @secondViewerExit.
  ///
  /// In en, this message translates to:
  /// **'Leave second screen'**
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

  /// No description provided for @hostServiceOtherSessionTitle.
  ///
  /// In en, this message translates to:
  /// **'Hosted by the background service'**
  String get hostServiceOtherSessionTitle;

  /// No description provided for @hostServiceOtherSessionBody.
  ///
  /// In en, this message translates to:
  /// **'You\'re signed in through Remote Desktop, so this computer\'s ID and password aren\'t shown here.'**
  String get hostServiceOtherSessionBody;

  /// No description provided for @hostServiceOtherSessionWhyHeading.
  ///
  /// In en, this message translates to:
  /// **'Why there\'s no ID here'**
  String get hostServiceOtherSessionWhyHeading;

  /// No description provided for @hostServiceOtherSessionWhy.
  ///
  /// In en, this message translates to:
  /// **'This computer is hosted by the background service, which serves whoever is signed in at the computer. You\'re signed in through Remote Desktop, so its ID and password aren\'t shown here.'**
  String get hostServiceOtherSessionWhy;

  /// No description provided for @hostServiceOtherSessionMoreHeading.
  ///
  /// In en, this message translates to:
  /// **'What still works'**
  String get hostServiceOtherSessionMoreHeading;

  /// No description provided for @hostServiceOtherSessionMore.
  ///
  /// In en, this message translates to:
  /// **'Connecting to other devices works as usual. Once you sign in at the computer itself, this card switches to the ID and password automatically.'**
  String get hostServiceOtherSessionMore;

  /// No description provided for @hostServiceLearnMore.
  ///
  /// In en, this message translates to:
  /// **'Learn more'**
  String get hostServiceLearnMore;

  /// No description provided for @hostServiceStarting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the background service…'**
  String get hostServiceStarting;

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

  /// No description provided for @sessionToolbarDisplays.
  ///
  /// In en, this message translates to:
  /// **'Switch display'**
  String get sessionToolbarDisplays;

  /// No description provided for @sessionDisplayItem.
  ///
  /// In en, this message translates to:
  /// **'{name} ({width}×{height})'**
  String sessionDisplayItem(String name, int width, int height);

  /// No description provided for @sessionDisplayPrimary.
  ///
  /// In en, this message translates to:
  /// **'Primary'**
  String get sessionDisplayPrimary;

  /// No description provided for @sessionToolbarScaleMode.
  ///
  /// In en, this message translates to:
  /// **'Display mode'**
  String get sessionToolbarScaleMode;

  /// No description provided for @sessionScaleFit.
  ///
  /// In en, this message translates to:
  /// **'Fit to window'**
  String get sessionScaleFit;

  /// No description provided for @sessionScaleOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original size'**
  String get sessionScaleOriginal;

  /// No description provided for @sessionScaleStretch.
  ///
  /// In en, this message translates to:
  /// **'Stretch to window'**
  String get sessionScaleStretch;

  /// No description provided for @sessionToolbarQuality.
  ///
  /// In en, this message translates to:
  /// **'Picture quality'**
  String get sessionToolbarQuality;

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

  /// No description provided for @sessionQualityCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get sessionQualityCustom;

  /// No description provided for @sessionQualityFps.
  ///
  /// In en, this message translates to:
  /// **'Frame rate: {fps} fps'**
  String sessionQualityFps(int fps);

  /// No description provided for @sessionQualityBitrate.
  ///
  /// In en, this message translates to:
  /// **'Bitrate: {kbps} kbps'**
  String sessionQualityBitrate(int kbps);

  /// No description provided for @sessionToolbarViewOnly.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get sessionToolbarViewOnly;

  /// No description provided for @sessionViewOnlyOnHint.
  ///
  /// In en, this message translates to:
  /// **'View only is on. Click to take control.'**
  String get sessionViewOnlyOnHint;

  /// No description provided for @sessionViewOnlyOffHint.
  ///
  /// In en, this message translates to:
  /// **'Click to switch to view only.'**
  String get sessionViewOnlyOffHint;

  /// No description provided for @sessionViewOnlyBadge.
  ///
  /// In en, this message translates to:
  /// **'View only'**
  String get sessionViewOnlyBadge;

  /// No description provided for @sessionToolbarKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Keyboard mode'**
  String get sessionToolbarKeyboard;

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

  /// No description provided for @sessionCtrlAltDel.
  ///
  /// In en, this message translates to:
  /// **'Send Ctrl+Alt+Del'**
  String get sessionCtrlAltDel;

  /// No description provided for @sessionCtrlAltDelSent.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+Alt+Del sent'**
  String get sessionCtrlAltDelSent;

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

  /// No description provided for @sessionFiles.
  ///
  /// In en, this message translates to:
  /// **'File transfer'**
  String get sessionFiles;

  /// No description provided for @sessionChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get sessionChat;

  /// No description provided for @sessionFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Full screen'**
  String get sessionFullscreen;

  /// No description provided for @sessionExitFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Exit full screen'**
  String get sessionExitFullscreen;

  /// No description provided for @sessionExitFullscreenHint.
  ///
  /// In en, this message translates to:
  /// **'Or press Esc twice.'**
  String get sessionExitFullscreenHint;

  /// No description provided for @sessionInfo.
  ///
  /// In en, this message translates to:
  /// **'Connection info'**
  String get sessionInfo;

  /// No description provided for @sessionDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get sessionDisconnect;

  /// No description provided for @sessionPinToolbar.
  ///
  /// In en, this message translates to:
  /// **'Keep toolbar visible'**
  String get sessionPinToolbar;

  /// No description provided for @sessionUnpinToolbar.
  ///
  /// In en, this message translates to:
  /// **'Hide toolbar automatically'**
  String get sessionUnpinToolbar;

  /// No description provided for @sessionToolbarLabel.
  ///
  /// In en, this message translates to:
  /// **'Session toolbar'**
  String get sessionToolbarLabel;

  /// No description provided for @sessionHideToolbar.
  ///
  /// In en, this message translates to:
  /// **'Hide toolbar'**
  String get sessionHideToolbar;

  /// No description provided for @sessionHideToolbarHint.
  ///
  /// In en, this message translates to:
  /// **'Hidden for this session only. Press Ctrl+Alt+Shift+T, or use the tab\'s right-click menu, to bring it back.'**
  String get sessionHideToolbarHint;

  /// No description provided for @sessionToolbarHiddenNote.
  ///
  /// In en, this message translates to:
  /// **'Toolbar hidden. Press Ctrl+Alt+Shift+T to bring it back.'**
  String get sessionToolbarHiddenNote;

  /// No description provided for @sessionToolbarDrag.
  ///
  /// In en, this message translates to:
  /// **'Drag to move the toolbar'**
  String get sessionToolbarDrag;

  /// No description provided for @sessionCollapseToolbar.
  ///
  /// In en, this message translates to:
  /// **'Collapse toolbar'**
  String get sessionCollapseToolbar;

  /// No description provided for @sessionCollapseToolbarHint.
  ///
  /// In en, this message translates to:
  /// **'Click the bar at the top edge, or press Ctrl+Alt+Shift+T, to bring it back.'**
  String get sessionCollapseToolbarHint;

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

  /// No description provided for @sessionPathLanShort.
  ///
  /// In en, this message translates to:
  /// **'LAN'**
  String get sessionPathLanShort;

  /// No description provided for @sessionPathInternetShort.
  ///
  /// In en, this message translates to:
  /// **'Internet'**
  String get sessionPathInternetShort;

  /// No description provided for @sessionPathOverlayShort.
  ///
  /// In en, this message translates to:
  /// **'Overlay'**
  String get sessionPathOverlayShort;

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

  /// No description provided for @sessionInfoStatsOverlay.
  ///
  /// In en, this message translates to:
  /// **'Show statistics on the picture'**
  String get sessionInfoStatsOverlay;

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

  /// No description provided for @sessionConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {name}…'**
  String sessionConnecting(String name);

  /// No description provided for @sessionAuthenticating.
  ///
  /// In en, this message translates to:
  /// **'Verifying identity…'**
  String get sessionAuthenticating;

  /// No description provided for @sessionWaitingApproval.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {name} to accept…'**
  String sessionWaitingApproval(String name);

  /// No description provided for @sessionWaitingApprovalHint.
  ///
  /// In en, this message translates to:
  /// **'Someone at the other computer needs to click Allow.'**
  String get sessionWaitingApprovalHint;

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

  /// No description provided for @sessionEndedUnknown.
  ///
  /// In en, this message translates to:
  /// **'The session ended unexpectedly.'**
  String get sessionEndedUnknown;

  /// No description provided for @sessionCloseTab.
  ///
  /// In en, this message translates to:
  /// **'Close tab'**
  String get sessionCloseTab;

  /// No description provided for @sessionDisconnectConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Disconnect now?'**
  String get sessionDisconnectConfirmTitle;

  /// No description provided for @sessionDisconnectConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{A file transfer is still running. It will stop.} other{{count} file transfers are still running. They will stop.}}'**
  String sessionDisconnectConfirmBody(int count);

  /// No description provided for @sessionPanelFiles.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get sessionPanelFiles;

  /// No description provided for @sessionPanelChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get sessionPanelChat;

  /// No description provided for @sessionClosePanel.
  ///
  /// In en, this message translates to:
  /// **'Close panel'**
  String get sessionClosePanel;

  /// No description provided for @sessionResizePanel.
  ///
  /// In en, this message translates to:
  /// **'Resize panel'**
  String get sessionResizePanel;

  /// Entry of the display menu, next to matching the window: opens the list of applications of the other computer, one of which is then used in a window of its own
  ///
  /// In en, this message translates to:
  /// **'Remote app…'**
  String get sessionAppViewTitle;

  /// No description provided for @sessionAppViewHint.
  ///
  /// In en, this message translates to:
  /// **'Use one app of the other computer in a window of its own, like a local app'**
  String get sessionAppViewHint;

  /// No description provided for @sessionAppViewLoading.
  ///
  /// In en, this message translates to:
  /// **'Opening…'**
  String get sessionAppViewLoading;

  /// Subtitle of the entry while a remote app is open
  ///
  /// In en, this message translates to:
  /// **'{app} is open in its own window'**
  String sessionAppViewInUse(String app);

  /// No description provided for @sessionAppViewGoToWindow.
  ///
  /// In en, this message translates to:
  /// **'Go to its window'**
  String get sessionAppViewGoToWindow;

  /// No description provided for @sessionAppViewEndEntry.
  ///
  /// In en, this message translates to:
  /// **'End remote app'**
  String get sessionAppViewEndEntry;

  /// No description provided for @sessionAppViewOccupiedBy.
  ///
  /// In en, this message translates to:
  /// **'{name} is using a remote app'**
  String sessionAppViewOccupiedBy(String name);

  /// No description provided for @sessionAppViewOccupiedUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another connection is using a remote app'**
  String get sessionAppViewOccupiedUnknown;

  /// Row of the display menu that opens the app list in order to take the remote app over from the participant who has it
  ///
  /// In en, this message translates to:
  /// **'Take over…'**
  String get sessionAppViewTakeOver;

  /// No description provided for @sessionAppViewTakeOverHint.
  ///
  /// In en, this message translates to:
  /// **'Ends the remote app {name} is using and opens yours'**
  String sessionAppViewTakeOverHint(String name);

  /// No description provided for @sessionAppViewTakeOverHintUnknown.
  ///
  /// In en, this message translates to:
  /// **'Ends the remote app of the other connection and opens yours'**
  String get sessionAppViewTakeOverHintUnknown;

  /// No description provided for @sessionAppViewNeedMulti.
  ///
  /// In en, this message translates to:
  /// **'the other computer can only send one screen at a time, and a remote app needs its own'**
  String get sessionAppViewNeedMulti;

  /// No description provided for @sessionAppWhyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the other computer cannot do it yet (it needs macOS 14 or later and the latest KubeDesk)'**
  String get sessionAppWhyUnsupported;

  /// No description provided for @sessionAppWhyDisabled.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not allowed virtual displays (turn on “Allow controllers to use virtual displays” in its Settings › Host security)'**
  String get sessionAppWhyDisabled;

  /// No description provided for @sessionAppWhyViewDenied.
  ///
  /// In en, this message translates to:
  /// **'this connection may not view the other computer\'s screen'**
  String get sessionAppWhyViewDenied;

  /// No description provided for @sessionAppWhyInputDenied.
  ///
  /// In en, this message translates to:
  /// **'this connection may not control the other computer'**
  String get sessionAppWhyInputDenied;

  /// No description provided for @sessionAppWhyScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not given KubeDesk the Screen Recording permission (System Settings › Privacy & Security)'**
  String get sessionAppWhyScreenRecording;

  /// No description provided for @sessionAppWhyAccessibility.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not given KubeDesk the Accessibility permission, so it cannot move the app\'s windows'**
  String get sessionAppWhyAccessibility;

  /// No description provided for @sessionAppWhyOccupied.
  ///
  /// In en, this message translates to:
  /// **'another connection is using a remote app'**
  String get sessionAppWhyOccupied;

  /// No description provided for @sessionAppWhyControl.
  ///
  /// In en, this message translates to:
  /// **'you do not have control, take control first'**
  String get sessionAppWhyControl;

  /// No description provided for @sessionAppWhySize.
  ///
  /// In en, this message translates to:
  /// **'the window size is out of range'**
  String get sessionAppWhySize;

  /// No description provided for @sessionAppWhyAppNotFound.
  ///
  /// In en, this message translates to:
  /// **'the app is no longer on the other computer\'s list'**
  String get sessionAppWhyAppNotFound;

  /// No description provided for @sessionAppWhyLaunch.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not open the app'**
  String get sessionAppWhyLaunch;

  /// No description provided for @sessionAppWhyNoWindow.
  ///
  /// In en, this message translates to:
  /// **'the app did not open a window in time'**
  String get sessionAppWhyNoWindow;

  /// No description provided for @sessionAppWhyBusy.
  ///
  /// In en, this message translates to:
  /// **'the app\'s windows are in use by another feature of the other computer, or are still being put back; try again in a moment'**
  String get sessionAppWhyBusy;

  /// No description provided for @sessionAppWhyCreation.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not create the screen'**
  String get sessionAppWhyCreation;

  /// No description provided for @sessionAppWhyMove.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not move the app\'s windows'**
  String get sessionAppWhyMove;

  /// No description provided for @sessionAppWhyCapture.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not capture the app'**
  String get sessionAppWhyCapture;

  /// No description provided for @sessionAppWhyNotActive.
  ///
  /// In en, this message translates to:
  /// **'no remote app is open any more'**
  String get sessionAppWhyNotActive;

  /// No description provided for @appPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose an app'**
  String get appPickerTitle;

  /// No description provided for @appPickerIntro.
  ///
  /// In en, this message translates to:
  /// **'The app opens in a window of its own, and you work in it like in a local app. The rest of {device}\'s desktop stays out of sight.'**
  String appPickerIntro(String device);

  /// No description provided for @appPickerSearch.
  ///
  /// In en, this message translates to:
  /// **'Search apps'**
  String get appPickerSearch;

  /// No description provided for @appPickerRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get appPickerRunning;

  /// No description provided for @appPickerOthers.
  ///
  /// In en, this message translates to:
  /// **'Other apps'**
  String get appPickerOthers;

  /// No description provided for @appPickerEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No apps to open'**
  String get appPickerEmptyTitle;

  /// No description provided for @appPickerEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'The other computer\'s list has no app yet.'**
  String get appPickerEmptyBody;

  /// No description provided for @appPickerNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No app is called “{query}”'**
  String appPickerNoMatch(String query);

  /// No description provided for @appPickerLoading.
  ///
  /// In en, this message translates to:
  /// **'Reading the app list…'**
  String get appPickerLoading;

  /// No description provided for @appPickerFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not read the app list: {reason}'**
  String appPickerFailed(String reason);

  /// Tooltip of a row of the app list
  ///
  /// In en, this message translates to:
  /// **'Open {app}'**
  String appPickerOpen(String app);

  /// No description provided for @appPickerCannotOpen.
  ///
  /// In en, this message translates to:
  /// **'{app} is not running and cannot be started from here'**
  String appPickerCannotOpen(String app);

  /// No description provided for @appPickerTakeOverBanner.
  ///
  /// In en, this message translates to:
  /// **'{name} is using a remote app. Opening one here ends theirs.'**
  String appPickerTakeOverBanner(String name);

  /// No description provided for @appPickerTakeOverBannerUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another connection is using a remote app. Opening one here ends theirs.'**
  String get appPickerTakeOverBannerUnknown;

  /// No description provided for @appPickerTakeOverNeedControl.
  ///
  /// In en, this message translates to:
  /// **'Take control first to take the remote app over.'**
  String get appPickerTakeOverNeedControl;

  /// Title of the window that shows one application of the other computer: the app's name and a short mark that it runs on another computer
  ///
  /// In en, this message translates to:
  /// **'{app} · Remote'**
  String appViewWindowTitle(String app);

  /// No description provided for @appViewOpening.
  ///
  /// In en, this message translates to:
  /// **'Opening {app} on {device}…'**
  String appViewOpening(String app, String device);

  /// No description provided for @appViewOpeningTakeOver.
  ///
  /// In en, this message translates to:
  /// **'Taking over and opening {app}…'**
  String appViewOpeningTakeOver(String app);

  /// No description provided for @appViewOpeningHint.
  ///
  /// In en, this message translates to:
  /// **'The other computer is getting the app\'s windows ready. This can take a few seconds.'**
  String get appViewOpeningHint;

  /// Second line of the card shown while a remote app opens: where the controls of its windows are (the small island at the top of a window, or the toolbar where the app is in the session's window), as they are tucked away by default
  ///
  /// In en, this message translates to:
  /// **'Once it is open, rest the pointer at the top middle of its window, or press Ctrl+Alt+Shift+T, for its controls.'**
  String get appViewOpeningToolbarHint;

  /// No description provided for @appViewStartFailed.
  ///
  /// In en, this message translates to:
  /// **'{app} could not be opened'**
  String appViewStartFailed(String app);

  /// The reason a remote app could not be opened, in a sentence of its own
  ///
  /// In en, this message translates to:
  /// **'{reason}'**
  String appViewStartFailedReason(String reason);

  /// No description provided for @appViewRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get appViewRetry;

  /// No description provided for @appViewCloseWindow.
  ///
  /// In en, this message translates to:
  /// **'Close window'**
  String get appViewCloseWindow;

  /// No description provided for @appViewReopen.
  ///
  /// In en, this message translates to:
  /// **'Open again'**
  String get appViewReopen;

  /// Small label over the picture while the other computer follows a new window size
  ///
  /// In en, this message translates to:
  /// **'Resizing…'**
  String get appViewResizing;

  /// No description provided for @appViewToolbarLabel.
  ///
  /// In en, this message translates to:
  /// **'Remote app toolbar'**
  String get appViewToolbarLabel;

  /// No description provided for @appViewChipTip.
  ///
  /// In en, this message translates to:
  /// **'{app}, from {device}'**
  String appViewChipTip(String app, String device);

  /// Button of the remote app's toolbar: goes to the normal picture of the other computer's screen
  ///
  /// In en, this message translates to:
  /// **'Full desktop'**
  String get appViewFullDesktop;

  /// No description provided for @appViewFullDesktopTip.
  ///
  /// In en, this message translates to:
  /// **'Switch to the full desktop of the other computer, in the session window. This window stays open.'**
  String get appViewFullDesktopTip;

  /// Toggle of the remote app's toolbar; {cmd} is the Command key symbol
  ///
  /// In en, this message translates to:
  /// **'Ctrl → {cmd}'**
  String appViewKeyMappingLabel(String cmd);

  /// No description provided for @appViewKeyMappingOnTip.
  ///
  /// In en, this message translates to:
  /// **'Key mapping is on: Ctrl is sent as {cmd}, and the {win} key as Ctrl. Click to send keys as they are.'**
  String appViewKeyMappingOnTip(String cmd, String win);

  /// No description provided for @appViewKeyMappingOffTip.
  ///
  /// In en, this message translates to:
  /// **'Key mapping is off: keys are sent as they are. Click to send Ctrl as {cmd} and the {win} key as Ctrl.'**
  String appViewKeyMappingOffTip(String cmd, String win);

  /// No description provided for @appViewKeyMappingFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change the key mapping: {reason}'**
  String appViewKeyMappingFailed(String reason);

  /// No description provided for @appViewEnd.
  ///
  /// In en, this message translates to:
  /// **'End remote app'**
  String get appViewEnd;

  /// Short label of the end button on the floating toolbar of a remote app
  ///
  /// In en, this message translates to:
  /// **'End'**
  String get appViewEndShort;

  /// No description provided for @appViewEndTip.
  ///
  /// In en, this message translates to:
  /// **'End the remote app. The app keeps running on the other computer, and its windows go back to its screen.'**
  String get appViewEndTip;

  /// Tooltip of the connection chip on the floating toolbar of a remote app: how to bring the toolbar out
  ///
  /// In en, this message translates to:
  /// **'Rest the pointer in the top middle of the window for a moment, or press Ctrl+Alt+Shift+T, to bring this toolbar out.'**
  String get appViewToolbarHowTo;

  /// No description provided for @appViewToolbarEscHint.
  ///
  /// In en, this message translates to:
  /// **'Esc puts it away.'**
  String get appViewToolbarEscHint;

  /// No description provided for @appViewEndFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not end the remote app: {reason}'**
  String appViewEndFailed(String reason);

  /// No description provided for @appViewResizeFailed.
  ///
  /// In en, this message translates to:
  /// **'The remote app could not follow the window size: {reason}'**
  String appViewResizeFailed(String reason);

  /// No description provided for @appViewNoticeInputBlocked.
  ///
  /// In en, this message translates to:
  /// **'That click was not on this app, so it was not sent'**
  String get appViewNoticeInputBlocked;

  /// Light reminder of a remote app: the click hit a window of somebody else; {owner} is whose
  ///
  /// In en, this message translates to:
  /// **'That click landed on “{owner}”, so it was not sent'**
  String appViewNoticeInputBlockedBy(String owner);

  /// No description provided for @appViewNoticeForeground.
  ///
  /// In en, this message translates to:
  /// **'“{name}” came to the front on the other computer, so keys cannot reach this app for now'**
  String appViewNoticeForeground(String name);

  /// No description provided for @appViewNoticeForegroundUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another app came to the front on the other computer, so keys cannot reach this app for now'**
  String get appViewNoticeForegroundUnknown;

  /// No description provided for @appViewNoticeSystem.
  ///
  /// In en, this message translates to:
  /// **'The other computer showed a “{name}” dialog that cannot be seen in the app\'s picture'**
  String appViewNoticeSystem(String name);

  /// No description provided for @appViewNoticeSystemUnknown.
  ///
  /// In en, this message translates to:
  /// **'The other computer showed a system dialog that cannot be seen in the app\'s picture'**
  String get appViewNoticeSystemUnknown;

  /// No description provided for @appViewEndedAppExited.
  ///
  /// In en, this message translates to:
  /// **'{app} has quit on the other computer'**
  String appViewEndedAppExited(String app);

  /// No description provided for @appViewEndedTakenOver.
  ///
  /// In en, this message translates to:
  /// **'{name} took over the remote app'**
  String appViewEndedTakenOver(String name);

  /// No description provided for @appViewEndedTakenOverUnknown.
  ///
  /// In en, this message translates to:
  /// **'Another connection took over the remote app'**
  String get appViewEndedTakenOverUnknown;

  /// No description provided for @appViewEndedHost.
  ///
  /// In en, this message translates to:
  /// **'The other computer ended the remote app'**
  String get appViewEndedHost;

  /// No description provided for @appViewEndedFailed.
  ///
  /// In en, this message translates to:
  /// **'The remote app stopped because of an error'**
  String get appViewEndedFailed;

  /// No description provided for @appViewEndedBecause.
  ///
  /// In en, this message translates to:
  /// **'The remote app ended: {reason}'**
  String appViewEndedBecause(String reason);

  /// No description provided for @appViewEndedBody.
  ///
  /// In en, this message translates to:
  /// **'The windows that were brought over are back where they were on the other computer.'**
  String get appViewEndedBody;

  /// No description provided for @appViewEndedDisconnected.
  ///
  /// In en, this message translates to:
  /// **'The connection ended, and so did the remote app'**
  String get appViewEndedDisconnected;

  /// No description provided for @appPickerClearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get appPickerClearSearch;

  /// Button of the reminder of a remote app: shows the other computer's whole desktop in the session window
  ///
  /// In en, this message translates to:
  /// **'Switch to full desktop'**
  String get appViewFullDesktopAction;

  /// No description provided for @appViewEndedBodyExited.
  ///
  /// In en, this message translates to:
  /// **'It was closed over there, so there is nothing left to show here.'**
  String get appViewEndedBodyExited;

  /// Shown over the window of a remote app whose picture the other computer has stopped sending (it keeps a limited number of windows running)
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get appWindowPaused;

  /// No description provided for @appWindowPausedHint.
  ///
  /// In en, this message translates to:
  /// **'Click this window and it picks up again.'**
  String get appWindowPausedHint;

  /// Spoken name of the red window button drawn over the picture of a remote app's window
  ///
  /// In en, this message translates to:
  /// **'Close window'**
  String get appWindowButtonClose;

  /// Spoken name of the yellow window button drawn over the picture of a remote app's window
  ///
  /// In en, this message translates to:
  /// **'Minimize window'**
  String get appWindowButtonMinimize;

  /// Spoken name of the green window button while the window is not maximized
  ///
  /// In en, this message translates to:
  /// **'Maximize window'**
  String get appWindowButtonMaximize;

  /// Spoken name of the green window button while the window is maximized
  ///
  /// In en, this message translates to:
  /// **'Restore window size'**
  String get appWindowButtonRestore;

  /// No description provided for @appViewStartFailedBecause.
  ///
  /// In en, this message translates to:
  /// **'{app} could not be opened: {reason}'**
  String appViewStartFailedBecause(String app, String reason);

  /// No description provided for @sessionAssistNotAllowed.
  ///
  /// In en, this message translates to:
  /// **'Not allowed by the other side'**
  String get sessionAssistNotAllowed;

  /// No description provided for @sessionAssistActionFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Try again.'**
  String get sessionAssistActionFailed;

  /// No description provided for @sessionAssistDenied.
  ///
  /// In en, this message translates to:
  /// **'The other side did not allow this.'**
  String get sessionAssistDenied;

  /// No description provided for @sessionAssistUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support this.'**
  String get sessionAssistUnsupported;

  /// No description provided for @sessionAssistAudio.
  ///
  /// In en, this message translates to:
  /// **'Remote audio'**
  String get sessionAssistAudio;

  /// No description provided for @sessionAssistAudioSwitch.
  ///
  /// In en, this message translates to:
  /// **'Remote audio'**
  String get sessionAssistAudioSwitch;

  /// No description provided for @sessionAssistAudioHint.
  ///
  /// In en, this message translates to:
  /// **'Play the sound of the other computer here. Voice calls are a separate switch.'**
  String get sessionAssistAudioHint;

  /// No description provided for @sessionAssistVolume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get sessionAssistVolume;

  /// No description provided for @sessionAssistPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode'**
  String get sessionAssistPrivacy;

  /// No description provided for @sessionAssistPrivacyHint.
  ///
  /// In en, this message translates to:
  /// **'Blanks the other computer\'s screen while you work. You still see everything.'**
  String get sessionAssistPrivacyHint;

  /// No description provided for @sessionAssistPrivacyBlockInput.
  ///
  /// In en, this message translates to:
  /// **'Also lock the other computer\'s keyboard and mouse'**
  String get sessionAssistPrivacyBlockInput;

  /// No description provided for @sessionAssistPrivacyBlockInputHint.
  ///
  /// In en, this message translates to:
  /// **'Whoever sits there cannot take over while it is on.'**
  String get sessionAssistPrivacyBlockInputHint;

  /// No description provided for @sessionAssistPrivacyBadge.
  ///
  /// In en, this message translates to:
  /// **'Privacy mode on'**
  String get sessionAssistPrivacyBadge;

  /// No description provided for @sessionAssistPrivacyBadgeTip.
  ///
  /// In en, this message translates to:
  /// **'The other computer\'s screen is black for people there.'**
  String get sessionAssistPrivacyBadgeTip;

  /// No description provided for @sessionAssistPrivacyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support privacy mode.'**
  String get sessionAssistPrivacyUnsupported;

  /// No description provided for @sessionAssistRecordTooltip.
  ///
  /// In en, this message translates to:
  /// **'Record session'**
  String get sessionAssistRecordTooltip;

  /// No description provided for @sessionAssistRecordingBadge.
  ///
  /// In en, this message translates to:
  /// **'Recording'**
  String get sessionAssistRecordingBadge;

  /// No description provided for @sessionAssistRecordTitle.
  ///
  /// In en, this message translates to:
  /// **'Record this session'**
  String get sessionAssistRecordTitle;

  /// No description provided for @sessionAssistRecordBody.
  ///
  /// In en, this message translates to:
  /// **'The picture is saved on this computer as it arrives. The file is not encrypted.'**
  String get sessionAssistRecordBody;

  /// No description provided for @sessionAssistRecordFolder.
  ///
  /// In en, this message translates to:
  /// **'Save to folder'**
  String get sessionAssistRecordFolder;

  /// No description provided for @sessionAssistRecordChoose.
  ///
  /// In en, this message translates to:
  /// **'Choose…'**
  String get sessionAssistRecordChoose;

  /// No description provided for @sessionAssistRecordStart.
  ///
  /// In en, this message translates to:
  /// **'Start recording'**
  String get sessionAssistRecordStart;

  /// No description provided for @sessionAssistRecordStop.
  ///
  /// In en, this message translates to:
  /// **'Stop recording'**
  String get sessionAssistRecordStop;

  /// No description provided for @sessionAssistRecordingTo.
  ///
  /// In en, this message translates to:
  /// **'Recording to'**
  String get sessionAssistRecordingTo;

  /// No description provided for @sessionAssistRecordCopyPath.
  ///
  /// In en, this message translates to:
  /// **'Copy path'**
  String get sessionAssistRecordCopyPath;

  /// No description provided for @sessionAssistRecordReveal.
  ///
  /// In en, this message translates to:
  /// **'Show in folder'**
  String get sessionAssistRecordReveal;

  /// No description provided for @sessionAssistRecordRevealFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the folder.'**
  String get sessionAssistRecordRevealFailed;

  /// No description provided for @sessionAssistRecordRequired.
  ///
  /// In en, this message translates to:
  /// **'The other computer\'s policy requires this session to be recorded, so it cannot be stopped.'**
  String get sessionAssistRecordRequired;

  /// No description provided for @sessionAssistFolderTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose a folder'**
  String get sessionAssistFolderTitle;

  /// No description provided for @sessionAssistFolderUp.
  ///
  /// In en, this message translates to:
  /// **'Up one level'**
  String get sessionAssistFolderUp;

  /// No description provided for @sessionAssistFolderSelect.
  ///
  /// In en, this message translates to:
  /// **'Use this folder'**
  String get sessionAssistFolderSelect;

  /// No description provided for @sessionAssistFolderEmpty.
  ///
  /// In en, this message translates to:
  /// **'No subfolders here'**
  String get sessionAssistFolderEmpty;

  /// No description provided for @sessionAssistFolderError.
  ///
  /// In en, this message translates to:
  /// **'This folder cannot be read.'**
  String get sessionAssistFolderError;

  /// No description provided for @sessionAssistPower.
  ///
  /// In en, this message translates to:
  /// **'Remote power'**
  String get sessionAssistPower;

  /// No description provided for @sessionAssistPowerLock.
  ///
  /// In en, this message translates to:
  /// **'Lock screen'**
  String get sessionAssistPowerLock;

  /// No description provided for @sessionAssistPowerLogout.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get sessionAssistPowerLogout;

  /// No description provided for @sessionAssistPowerRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get sessionAssistPowerRestart;

  /// No description provided for @sessionAssistLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Lock the other computer?'**
  String get sessionAssistLockTitle;

  /// No description provided for @sessionAssistLockBody.
  ///
  /// In en, this message translates to:
  /// **'Its screen locks and whoever is there needs the password to continue. You stay connected and see the lock screen.'**
  String get sessionAssistLockBody;

  /// No description provided for @sessionAssistLockConfirm.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get sessionAssistLockConfirm;

  /// No description provided for @sessionAssistLogoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign out of the other computer?'**
  String get sessionAssistLogoutTitle;

  /// No description provided for @sessionAssistLogoutBody.
  ///
  /// In en, this message translates to:
  /// **'The signed-in user is signed out. Unsaved work in their open apps may be lost, and this connection may end.'**
  String get sessionAssistLogoutBody;

  /// No description provided for @sessionAssistLogoutConfirm.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get sessionAssistLogoutConfirm;

  /// No description provided for @sessionAssistRestartTitle.
  ///
  /// In en, this message translates to:
  /// **'Restart the other computer?'**
  String get sessionAssistRestartTitle;

  /// No description provided for @sessionAssistRestartBody.
  ///
  /// In en, this message translates to:
  /// **'It restarts right away. Unsaved work in open apps may be lost.'**
  String get sessionAssistRestartBody;

  /// No description provided for @sessionAssistRestartReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect automatically after restart'**
  String get sessionAssistRestartReconnect;

  /// No description provided for @sessionAssistRestartReconnectHint.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk waits up to 5 minutes for it to come back and resumes this session. The other computer must start KubeDesk by itself at boot.'**
  String get sessionAssistRestartReconnectHint;

  /// No description provided for @sessionAssistRestartConfirm.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get sessionAssistRestartConfirm;

  /// No description provided for @sessionAssistRestartWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the other computer to restart…'**
  String get sessionAssistRestartWaiting;

  /// No description provided for @sessionAssistRestartWaitingHint.
  ///
  /// In en, this message translates to:
  /// **'The session resumes automatically once it is back. It gives up after 5 minutes.'**
  String get sessionAssistRestartWaitingHint;

  /// No description provided for @sessionAssistRestartCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel and disconnect'**
  String get sessionAssistRestartCancel;

  /// No description provided for @sessionAssistRestartTimedOut.
  ///
  /// In en, this message translates to:
  /// **'The other computer did not come back after restarting.'**
  String get sessionAssistRestartTimedOut;

  /// No description provided for @sessionAssistHostViewOnlyBadge.
  ///
  /// In en, this message translates to:
  /// **'The other side allows viewing only'**
  String get sessionAssistHostViewOnlyBadge;

  /// No description provided for @sessionAssistPermissionsOff.
  ///
  /// In en, this message translates to:
  /// **'The other side turned off: {list}'**
  String sessionAssistPermissionsOff(String list);

  /// No description provided for @sessionAssistPermissionsOn.
  ///
  /// In en, this message translates to:
  /// **'The other side turned on: {list}'**
  String sessionAssistPermissionsOn(String list);

  /// No description provided for @sessionAssistListSeparator.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get sessionAssistListSeparator;

  /// Menu entry that chooses which video codec the picture of the session uses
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

  /// Line under the codec entry: the codec the picture uses
  ///
  /// In en, this message translates to:
  /// **'Using {codec}'**
  String sessionCodecCurrent(String codec);

  /// Line under the codec entry while a chosen codec has not taken over yet
  ///
  /// In en, this message translates to:
  /// **'{chosen} selected, still on {current}'**
  String sessionCodecSwitching(String chosen, String current);

  /// Line under the codec entry when the other computer cannot switch during a session
  ///
  /// In en, this message translates to:
  /// **'{chosen} selected for the next connection'**
  String sessionCodecNextTime(String chosen);

  /// Note in the codec menu when the other computer offers a single codec
  ///
  /// In en, this message translates to:
  /// **'The other computer supports only this codec, so there is nothing else to pick.'**
  String get sessionCodecSingleNote;

  /// Note in the codec menu when the other computer cannot switch during a session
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

  /// Toast when a codec change made the recording continue in a new file
  ///
  /// In en, this message translates to:
  /// **'Recording has started a new segment'**
  String get sessionCodecNewSegment;

  /// No description provided for @sessionDisplayOpenWindow.
  ///
  /// In en, this message translates to:
  /// **'Open in new window'**
  String get sessionDisplayOpenWindow;

  /// No description provided for @sessionDisplayOpenTab.
  ///
  /// In en, this message translates to:
  /// **'Open in tab'**
  String get sessionDisplayOpenTab;

  /// No description provided for @sessionDisplayMore.
  ///
  /// In en, this message translates to:
  /// **'More for this display'**
  String get sessionDisplayMore;

  /// No description provided for @sessionDisplayTiled.
  ///
  /// In en, this message translates to:
  /// **'All displays (tiled)'**
  String get sessionDisplayTiled;

  /// No description provided for @sessionDisplayVirtualTag.
  ///
  /// In en, this message translates to:
  /// **'Virtual'**
  String get sessionDisplayVirtualTag;

  /// No description provided for @sessionDisplayMatchTag.
  ///
  /// In en, this message translates to:
  /// **'Window match'**
  String get sessionDisplayMatchTag;

  /// Name of the screen that takes the size of the window, in the list of displays
  ///
  /// In en, this message translates to:
  /// **'Window match display'**
  String get sessionDisplayNameMatch;

  /// Name of a virtual display this app added, numbered in the order they came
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

  /// No description provided for @sessionDisplayRemoveVirtual.
  ///
  /// In en, this message translates to:
  /// **'Remove virtual display'**
  String get sessionDisplayRemoveVirtual;

  /// No description provided for @sessionDisplayAddVirtual.
  ///
  /// In en, this message translates to:
  /// **'Add virtual display'**
  String get sessionDisplayAddVirtual;

  /// No description provided for @sessionDisplayAddingVirtual.
  ///
  /// In en, this message translates to:
  /// **'Adding virtual display…'**
  String get sessionDisplayAddingVirtual;

  /// No description provided for @sessionDisplayVirtualLocal.
  ///
  /// In en, this message translates to:
  /// **'This screen\'s resolution, {width}×{height} (default)'**
  String sessionDisplayVirtualLocal(int width, int height);

  /// Title of the window that shows one display of the other computer
  ///
  /// In en, this message translates to:
  /// **'{device} · {display}'**
  String sessionDisplayWindowTitle(String device, String display);

  /// No description provided for @sessionDisplayLimit.
  ///
  /// In en, this message translates to:
  /// **'At most 4 displays can be shown at once. Close a display tab or window, or leave the tiled view first.'**
  String get sessionDisplayLimit;

  /// No description provided for @sessionDisplayActionFailed.
  ///
  /// In en, this message translates to:
  /// **'The displays could not be changed. Try again.'**
  String get sessionDisplayActionFailed;

  /// No description provided for @sessionDisplayTiledScaleHint.
  ///
  /// In en, this message translates to:
  /// **'The tiled view always fits the window'**
  String get sessionDisplayTiledScaleHint;

  /// No description provided for @sessionDisplayGone.
  ///
  /// In en, this message translates to:
  /// **'This display is no longer on the other computer.'**
  String get sessionDisplayGone;

  /// No description provided for @sessionDisplayGoneClose.
  ///
  /// In en, this message translates to:
  /// **'Close window'**
  String get sessionDisplayGoneClose;

  /// No description provided for @sessionDisplayFailNotFound.
  ///
  /// In en, this message translates to:
  /// **'This display could not be found'**
  String get sessionDisplayFailNotFound;

  /// No description provided for @sessionDisplayFailCapture.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot capture this display'**
  String get sessionDisplayFailCapture;

  /// No description provided for @sessionDisplayFailEncode.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot encode this display'**
  String get sessionDisplayFailEncode;

  /// No description provided for @sessionDisplayFailDecode.
  ///
  /// In en, this message translates to:
  /// **'The picture of this display cannot be decoded here'**
  String get sessionDisplayFailDecode;

  /// No description provided for @sessionDisplayFailTexture.
  ///
  /// In en, this message translates to:
  /// **'The picture of this display cannot be shown'**
  String get sessionDisplayFailTexture;

  /// No description provided for @sessionDisplayFailUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This display is not available right now'**
  String get sessionDisplayFailUnavailable;

  /// No description provided for @sessionVirtualErrDisabled.
  ///
  /// In en, this message translates to:
  /// **'The other computer has not allowed virtual displays. On that computer, open Settings › Host security and turn on “Allow controllers to use virtual displays (experimental)”.'**
  String get sessionVirtualErrDisabled;

  /// No description provided for @sessionVirtualErrUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot create virtual displays (it needs macOS 14 or later).'**
  String get sessionVirtualErrUnsupported;

  /// No description provided for @sessionVirtualErrPermission.
  ///
  /// In en, this message translates to:
  /// **'This connection is not allowed to control the other computer, so it cannot add a virtual display. Ask the person there to allow it.'**
  String get sessionVirtualErrPermission;

  /// No description provided for @sessionVirtualErrSessionLimit.
  ///
  /// In en, this message translates to:
  /// **'This connection already has a virtual display. Remove it before adding another.'**
  String get sessionVirtualErrSessionLimit;

  /// No description provided for @sessionVirtualErrHostLimit.
  ///
  /// In en, this message translates to:
  /// **'The other computer already has as many virtual displays as it allows (2). Remove one first.'**
  String get sessionVirtualErrHostLimit;

  /// No description provided for @sessionVirtualErrSize.
  ///
  /// In en, this message translates to:
  /// **'That resolution is out of range. Pick a smaller one.'**
  String get sessionVirtualErrSize;

  /// No description provided for @sessionVirtualErrCreation.
  ///
  /// In en, this message translates to:
  /// **'The other computer could not create the virtual display. Try again in a moment.'**
  String get sessionVirtualErrCreation;

  /// No description provided for @sessionVirtualErrNotFound.
  ///
  /// In en, this message translates to:
  /// **'That virtual display is gone, or it was not added by this connection.'**
  String get sessionVirtualErrNotFound;

  /// No description provided for @sessionVirtualErrOther.
  ///
  /// In en, this message translates to:
  /// **'The virtual display could not be added or removed. Try again.'**
  String get sessionVirtualErrOther;

  /// No description provided for @sessionDisplayAddVirtualFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not add a virtual display'**
  String get sessionDisplayAddVirtualFailedTitle;

  /// No description provided for @sessionDisplayAddedVirtual.
  ///
  /// In en, this message translates to:
  /// **'Virtual display added. Pick it in the display menu to see it.'**
  String get sessionDisplayAddedVirtual;

  /// No description provided for @sessionElevateEntry.
  ///
  /// In en, this message translates to:
  /// **'Request administrator permission'**
  String get sessionElevateEntry;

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

  /// No description provided for @sessionElevateBadgeTip.
  ///
  /// In en, this message translates to:
  /// **'Administrator mode: you can operate administrator windows, UAC prompts and the lock screen.'**
  String get sessionElevateBadgeTip;

  /// No description provided for @sessionInputHintViewOnlyTitle.
  ///
  /// In en, this message translates to:
  /// **'View-only mode is on'**
  String get sessionInputHintViewOnlyTitle;

  /// No description provided for @sessionInputHintViewOnlyBody.
  ///
  /// In en, this message translates to:
  /// **'Clicks and keys are not sent to the other computer.'**
  String get sessionInputHintViewOnlyBody;

  /// No description provided for @sessionInputHintTurnOff.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get sessionInputHintTurnOff;

  /// No description provided for @sessionInputHintDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other side has not allowed control'**
  String get sessionInputHintDeniedTitle;

  /// No description provided for @sessionInputHintDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'You can only watch the screen. Ask them to switch on “Keyboard and mouse” in the control window on their computer.'**
  String get sessionInputHintDeniedBody;

  /// No description provided for @sessionHostViewOnlyBadgeTip.
  ///
  /// In en, this message translates to:
  /// **'You can watch but not control. Only the other side can change this.'**
  String get sessionHostViewOnlyBadgeTip;

  /// No description provided for @sessionReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get sessionReconnect;

  /// No description provided for @sessionEndedPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'The other side withdrew your access.'**
  String get sessionEndedPermissionDenied;

  /// No description provided for @sessionEndedPermissionDeniedHint.
  ///
  /// In en, this message translates to:
  /// **'Ask them to allow it again, then reconnect.'**
  String get sessionEndedPermissionDeniedHint;

  /// No description provided for @sessionEndedRemoteHint.
  ///
  /// In en, this message translates to:
  /// **'They may have disconnected on purpose or closed the app.'**
  String get sessionEndedRemoteHint;

  /// No description provided for @sessionEndedOfflineHint.
  ///
  /// In en, this message translates to:
  /// **'Check that the other computer is on and online, then reconnect.'**
  String get sessionEndedOfflineHint;

  /// No description provided for @sessionEndedTimeoutHint.
  ///
  /// In en, this message translates to:
  /// **'Make sure someone is there to allow the connection, or that unattended access is set up.'**
  String get sessionEndedTimeoutHint;

  /// No description provided for @sessionEndedNetworkHint.
  ///
  /// In en, this message translates to:
  /// **'Check your network, then reconnect.'**
  String get sessionEndedNetworkHint;

  /// No description provided for @sessionEndedUnknownHint.
  ///
  /// In en, this message translates to:
  /// **'Reconnect. If it keeps happening, check the network and the other computer.'**
  String get sessionEndedUnknownHint;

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

  /// No description provided for @sessionLinkSilentFor.
  ///
  /// In en, this message translates to:
  /// **'Nothing has arrived from the other side for {seconds} s. The picture carries on by itself once it recovers.'**
  String sessionLinkSilentFor(int seconds);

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

  /// No description provided for @sessionHostInputSecureTitle.
  ///
  /// In en, this message translates to:
  /// **'The other computer is showing a sign-in or administrator prompt'**
  String get sessionHostInputSecureTitle;

  /// No description provided for @sessionHostInputSecureBody.
  ///
  /// In en, this message translates to:
  /// **'Your actions are still sent, but they may not reach it: only a computer with the background service installed can be controlled there. Ask them to install the service, or to deal with that window themselves.'**
  String get sessionHostInputSecureBody;

  /// No description provided for @sessionHostInputAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'The other Mac has not allowed Accessibility yet'**
  String get sessionHostInputAccessTitle;

  /// No description provided for @sessionHostInputAccessBody.
  ///
  /// In en, this message translates to:
  /// **'Your actions are still sent, but they may not arrive. Ask them to allow the app under System Settings → Privacy & Security → Accessibility.'**
  String get sessionHostInputAccessBody;

  /// No description provided for @sessionHostInputElevatedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other computer is showing an administrator window'**
  String get sessionHostInputElevatedTitle;

  /// No description provided for @sessionHostInputElevatedBody.
  ///
  /// In en, this message translates to:
  /// **'Your actions are still sent, but that window runs with more rights than this app, so the system may block them. Ask them to close it or to install the background service, or click another window to carry on.'**
  String get sessionHostInputElevatedBody;

  /// No description provided for @sessionHostInputFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The other computer may not be receiving your keyboard and mouse'**
  String get sessionHostInputFailedTitle;

  /// No description provided for @sessionHostInputFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Your actions are still sent, but input keeps failing there. Ask them to check the system permissions and restart the app. If it persists, they should look into it on their side.'**
  String get sessionHostInputFailedBody;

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
  /// **'The session was lost and could not be restored. Connect again to continue.'**
  String get sessionEndedPeerSessionLost;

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

  /// No description provided for @sessionDisplaySwitched.
  ///
  /// In en, this message translates to:
  /// **'Now showing: display {number} ({width} × {height})'**
  String sessionDisplaySwitched(int number, int width, int height);

  /// No description provided for @sessionDisplaySwitchedPlain.
  ///
  /// In en, this message translates to:
  /// **'Now showing: display {number}'**
  String sessionDisplaySwitchedPlain(int number);

  /// No description provided for @sessionToolbarMore.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get sessionToolbarMore;

  /// Name of the session mode that raises the frame rate and lowers the latency for games; the title of its toolbar menu and switch
  ///
  /// In en, this message translates to:
  /// **'Game mode'**
  String get gameModeTitle;

  /// Line under the game mode switch while it is off
  ///
  /// In en, this message translates to:
  /// **'Higher frame rate and lower latency, for games.'**
  String get gameModeHint;

  /// What game mode asks the other computer for: the highest frame rate and the bitrate ceiling. The bitrate is already formatted in megabits per second
  ///
  /// In en, this message translates to:
  /// **'Up to {fps} fps · {mbps} Mbps'**
  String gameModeTarget(int fps, String mbps);

  /// Line under the disabled game mode switch when the two computers could not agree on game mode
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support game mode yet. It is usually an older version; update it to use game mode.'**
  String get gameModeUnsupported;

  /// Toast when turning game mode on was refused because the other computer does not support it
  ///
  /// In en, this message translates to:
  /// **'The other computer does not support game mode.'**
  String get gameModeErrorUnsupported;

  /// Toast when turning game mode on failed
  ///
  /// In en, this message translates to:
  /// **'Could not turn on game mode. Try again in a moment.'**
  String get gameModeEnableFailed;

  /// Toast when turning game mode off failed
  ///
  /// In en, this message translates to:
  /// **'Could not turn off game mode. Try again in a moment.'**
  String get gameModeDisableFailed;

  /// Note at the top of the picture quality menu while game mode is on and the frame rate and bitrate choices are greyed out
  ///
  /// In en, this message translates to:
  /// **'Game mode is on. Picture quality is set by game mode.'**
  String get gameModeQualityNote;

  /// Switch in the game mode menu that shows frame rate, latency and bitrate in a corner of the picture
  ///
  /// In en, this message translates to:
  /// **'Performance overlay'**
  String get gameModeHudTitle;

  /// Line under the performance overlay switch
  ///
  /// In en, this message translates to:
  /// **'Frame rate, latency and bitrate in the top left corner.'**
  String get gameModeHudHint;

  /// Frame rate on the performance overlay
  ///
  /// In en, this message translates to:
  /// **'{value} FPS'**
  String gameModeHudFps(int value);

  /// Round-trip time on the performance overlay
  ///
  /// In en, this message translates to:
  /// **'{value} ms'**
  String gameModeHudMs(int value);

  /// Bitrate on the performance overlay, already formatted in megabits per second
  ///
  /// In en, this message translates to:
  /// **'{value} Mbps'**
  String gameModeHudMbps(String value);

  /// Spoken form of the performance overlay
  ///
  /// In en, this message translates to:
  /// **'Frame rate {fps}, latency {rtt} milliseconds, bitrate {mbps} megabits per second'**
  String gameModeHudSpoken(int fps, int rtt, String mbps);

  /// Light notice over the picture that suggests game mode when the connection is direct and fast
  ///
  /// In en, this message translates to:
  /// **'You are on a direct local connection. Turn on game mode for a higher frame rate and lower latency.'**
  String get gameModeSuggestBody;

  /// Button of the game mode suggestion that turns game mode on
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get gameModeSuggestTurnOn;

  /// Button of the game mode suggestion that dismisses it for the rest of the connection
  ///
  /// In en, this message translates to:
  /// **'No thanks'**
  String get gameModeSuggestDismiss;

  /// Toolbar button and menu entry that locks the pointer to the picture, for first-person games
  ///
  /// In en, this message translates to:
  /// **'Lock mouse'**
  String get gameModeLockMouse;

  /// Second line of the tooltip of the lock mouse button; the shortcut is already formatted
  ///
  /// In en, this message translates to:
  /// **'Shortcut: {shortcut}. Press it again to release.'**
  String gameModeLockMouseHint(String shortcut);

  /// Second line of the tooltip of the lock mouse button while the session is view only
  ///
  /// In en, this message translates to:
  /// **'Turn off view only to lock the mouse.'**
  String get gameModeLockMouseViewOnly;

  /// Toast when the lock mouse button did not lock the pointer
  ///
  /// In en, this message translates to:
  /// **'Could not lock the mouse. Make sure the picture can be controlled and this window is in front.'**
  String get gameModeLockMouseFailed;

  /// Toast shown once after game mode is turned on; the shortcut is already formatted for the platform
  ///
  /// In en, this message translates to:
  /// **'Press {shortcut} to lock the mouse (good for first-person games)'**
  String gameModeLockTip(String shortcut);

  /// Small notice at the top of the picture while the pointer is locked
  ///
  /// In en, this message translates to:
  /// **'Mouse locked · press {shortcut} to release'**
  String gameModeLocked(String shortcut);

  /// The same notice where the platform has no shortcut to tell
  ///
  /// In en, this message translates to:
  /// **'Mouse locked'**
  String get gameModeLockedPlain;

  /// Small notice at the top of the picture after the pointer was released while the window is in front
  ///
  /// In en, this message translates to:
  /// **'Mouse released'**
  String get gameModeUnlocked;

  /// Submenu of the session toolbar's more menu that chooses which computer's input method composes the typed text
  ///
  /// In en, this message translates to:
  /// **'Input method'**
  String get sessionInputMethod;

  /// Choice of the input method submenu: the default
  ///
  /// In en, this message translates to:
  /// **'Use this computer\'s input method'**
  String get sessionInputMethodLocal;

  /// Explains the local input method choice
  ///
  /// In en, this message translates to:
  /// **'Type here; the finished text is sent.'**
  String get sessionInputMethodLocalHint;

  /// Choice of the input method submenu
  ///
  /// In en, this message translates to:
  /// **'Use the other computer\'s input method'**
  String get sessionInputMethodRemote;

  /// Explains the remote input method choice
  ///
  /// In en, this message translates to:
  /// **'Keys are sent as they are; the other computer composes the text.'**
  String get sessionInputMethodRemoteHint;

  /// Toast when the session did not take the input method change
  ///
  /// In en, this message translates to:
  /// **'Could not change the input method'**
  String get sessionInputMethodFailed;

  /// Tooltip of the toolbar mark that shows the other computer's keyboard input source, for example Pinyin or ABC
  ///
  /// In en, this message translates to:
  /// **'Input source of the other computer: {name}'**
  String sessionInputSourceTip(String name);

  /// Second line of the tooltip of the input source mark
  ///
  /// In en, this message translates to:
  /// **'Click to switch to the next one'**
  String get sessionInputSourceSwitchHint;

  /// Toast when the request to switch the other computer's input source failed
  ///
  /// In en, this message translates to:
  /// **'Could not switch the other computer\'s input source'**
  String get sessionInputSourceSwitchFailed;

  /// Entry of the session toolbar's more menu; shown when a computer that is not a Mac controls a Mac
  ///
  /// In en, this message translates to:
  /// **'Mac-style shortcuts'**
  String get sessionMacShortcuts;

  /// Explains the Mac-style shortcuts entry
  ///
  /// In en, this message translates to:
  /// **'Ctrl acts as Command, Win as Control'**
  String get sessionMacShortcutsHint;

  /// Toast when the session did not take the change of the Mac-style shortcuts
  ///
  /// In en, this message translates to:
  /// **'Could not change the shortcut mapping'**
  String get sessionMacShortcutsFailed;

  /// Notice over the picture when the other computer's clipboard content arrived and was put on this computer's clipboard
  ///
  /// In en, this message translates to:
  /// **'Copied to this computer'**
  String get sessionClipboardCopiedHere;

  /// What arrived on the clipboard, in the notice, when no start of the text is known
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get sessionClipboardKindText;

  /// What arrived on the clipboard, in the notice
  ///
  /// In en, this message translates to:
  /// **'Image'**
  String get sessionClipboardKindImage;

  /// What arrived on the clipboard, in the notice
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get sessionClipboardKindFiles;

  /// Toast when switching clipboard sync on or off failed
  ///
  /// In en, this message translates to:
  /// **'Could not change clipboard sync'**
  String get sessionClipboardFailed;

  /// Headline of the loading screen while a session opens
  ///
  /// In en, this message translates to:
  /// **'Connecting to {peer}'**
  String sessionLoadTitle(String peer);

  /// Headline of the loading screen while a session that was up is restored
  ///
  /// In en, this message translates to:
  /// **'Reconnecting to {peer}'**
  String sessionLoadTitleAgain(String peer);

  /// No description provided for @sessionLoadStepServer.
  ///
  /// In en, this message translates to:
  /// **'Reach device'**
  String get sessionLoadStepServer;

  /// No description provided for @sessionLoadStepSecure.
  ///
  /// In en, this message translates to:
  /// **'Secure link'**
  String get sessionLoadStepSecure;

  /// No description provided for @sessionLoadStepApproval.
  ///
  /// In en, this message translates to:
  /// **'Approval'**
  String get sessionLoadStepApproval;

  /// No description provided for @sessionLoadStepPicture.
  ///
  /// In en, this message translates to:
  /// **'Screen'**
  String get sessionLoadStepPicture;

  /// No description provided for @sessionLoadServer.
  ///
  /// In en, this message translates to:
  /// **'Looking for {peer} and opening a route to it…'**
  String sessionLoadServer(String peer);

  /// No description provided for @sessionLoadSecure.
  ///
  /// In en, this message translates to:
  /// **'Setting up an encrypted link. Only you and {peer} can read what passes through.'**
  String sessionLoadSecure(String peer);

  /// No description provided for @sessionLoadApproval.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {peer} to accept. Ask them to click Allow.'**
  String sessionLoadApproval(String peer);

  /// No description provided for @sessionLoadPicture.
  ///
  /// In en, this message translates to:
  /// **'Connected and encrypted. Bringing up the screen…'**
  String get sessionLoadPicture;

  /// No description provided for @sessionLoadServerAgain.
  ///
  /// In en, this message translates to:
  /// **'The link was interrupted. Getting back to {peer}…'**
  String sessionLoadServerAgain(String peer);

  /// No description provided for @sessionLoadSecureAgain.
  ///
  /// In en, this message translates to:
  /// **'{peer} answered. Verifying identity again…'**
  String sessionLoadSecureAgain(String peer);

  /// No description provided for @sessionLoadApprovalAgain.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {peer} to accept the reconnection…'**
  String sessionLoadApprovalAgain(String peer);

  /// No description provided for @sessionLoadPictureAgain.
  ///
  /// In en, this message translates to:
  /// **'Reconnected. Waiting for the picture to resume…'**
  String get sessionLoadPictureAgain;

  /// No description provided for @sessionLoadSlowServer.
  ///
  /// In en, this message translates to:
  /// **'This is taking longer than usual. The network may be slow, or the connection may be moving to a relay route. A few more seconds is normal. If it drags on, check that {peer} is switched on and online.'**
  String sessionLoadSlowServer(String peer);

  /// No description provided for @sessionLoadSlowSecure.
  ///
  /// In en, this message translates to:
  /// **'The identity check is slow, which usually means a weak network. It carries on by itself.'**
  String get sessionLoadSlowSecure;

  /// No description provided for @sessionLoadSlowApproval.
  ///
  /// In en, this message translates to:
  /// **'No answer yet. {peer} may be away from the computer, or the Allow prompt may be hidden behind other windows. You could get in touch and ask them to take a look.'**
  String sessionLoadSlowApproval(String peer);

  /// No description provided for @sessionLoadSlowPicture.
  ///
  /// In en, this message translates to:
  /// **'The picture is slow to start. The other computer may be locked, asleep or busy preparing its screen, or the network is slow. It shows up as soon as it arrives.'**
  String get sessionLoadSlowPicture;

  /// No description provided for @sessionLoadSlowAgain.
  ///
  /// In en, this message translates to:
  /// **'Still trying to reach {peer}. It may have lost its network or gone to sleep. You can keep waiting, or cancel.'**
  String sessionLoadSlowAgain(String peer);

  /// No description provided for @sessionLoadElapsed.
  ///
  /// In en, this message translates to:
  /// **'{seconds} s so far'**
  String sessionLoadElapsed(int seconds);

  /// No description provided for @sessionLoadCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel connection'**
  String get sessionLoadCancel;

  /// Switch in the display menu: the other computer's screen takes the size of this window, so the picture has no black bars
  ///
  /// In en, this message translates to:
  /// **'Match window size'**
  String get sessionMatchTitle;

  /// No description provided for @sessionMatchHint.
  ///
  /// In en, this message translates to:
  /// **'The other screen follows this window\'s size, so there are no black bars'**
  String get sessionMatchHint;

  /// Subtitle of the window matching switch while the other computer makes the screen: another click cancels it
  ///
  /// In en, this message translates to:
  /// **'Turning on… (click again to cancel)'**
  String get sessionMatchStartingCancel;

  /// Subtitle of the take over row while the other computer opens the new match: another click cancels it
  ///
  /// In en, this message translates to:
  /// **'Taking over… (click again to cancel)'**
  String get sessionMatchTakingOverCancel;

  /// Title of the card over the picture while the other computer makes the screen that has the size of this window; the size is the one asked for, in pixels
  ///
  /// In en, this message translates to:
  /// **'Matching the window {width}×{height}…'**
  String sessionMatchOpeningTo(int width, int height);

  /// No description provided for @sessionMatchOpeningDetail.
  ///
  /// In en, this message translates to:
  /// **'The other computer is preparing a screen the size of this window. Clicks and keys are not sent meanwhile.'**
  String get sessionMatchOpeningDetail;

  /// Title of the card over the picture (and subtitle of the switch) while the other computer changes the size of the screen that matches the window
  ///
  /// In en, this message translates to:
  /// **'Adjusting to {width}×{height}…'**
  String sessionMatchAdjustingTo(int width, int height);

  /// No description provided for @sessionMatchAdjustingDetail.
  ///
  /// In en, this message translates to:
  /// **'The other computer is changing the size of its screen. Clicks and keys are not sent meanwhile.'**
  String get sessionMatchAdjustingDetail;

  /// Title of the card over the picture (and subtitle of the switch) after the user cancelled turning window matching on
  ///
  /// In en, this message translates to:
  /// **'Canceling…'**
  String get sessionMatchCanceling;

  /// No description provided for @sessionMatchCancelingDetail.
  ///
  /// In en, this message translates to:
  /// **'The other computer is stopping and putting back what it has already moved.'**
  String get sessionMatchCancelingDetail;

  /// Title of the card over the picture (and subtitle of the switch) while the other computer puts its windows and screen back after window matching was turned off
  ///
  /// In en, this message translates to:
  /// **'Restoring…'**
  String get sessionMatchClosing;

  /// No description provided for @sessionMatchClosingDetail.
  ///
  /// In en, this message translates to:
  /// **'The other computer is putting its windows and screen back the way they were.'**
  String get sessionMatchClosingDetail;

  /// No description provided for @sessionMatchSlowWait.
  ///
  /// In en, this message translates to:
  /// **'This is taking longer than usual. The connection may be slow; still waiting for the other computer…'**
  String get sessionMatchSlowWait;

  /// No description provided for @sessionMatchStuckWait.
  ///
  /// In en, this message translates to:
  /// **'Still nothing? You can disconnect with the button at the right end of the toolbar. The other computer restores itself.'**
  String get sessionMatchStuckWait;

  /// Tooltip of the display menu rows that cannot be used while the other computer is making, resizing or restoring the screen that matches the window
  ///
  /// In en, this message translates to:
  /// **'Window matching is switching. Try again once it is done.'**
  String get sessionMatchBusyWhy;

  /// Note in the HiDPI submenu while window matching is switching: the choice is kept and used afterwards
  ///
  /// In en, this message translates to:
  /// **'Applied once the picture of the new size has arrived'**
  String get sessionMatchHiDpiLater;

  /// Size of the screen that matches the window, in pixels
  ///
  /// In en, this message translates to:
  /// **'{width}×{height}'**
  String sessionMatchSize(int width, int height);

  /// No description provided for @sessionMatchSizeHiDpi.
  ///
  /// In en, this message translates to:
  /// **'{width}×{height} · HiDPI'**
  String sessionMatchSizeHiDpi(int width, int height);

  /// Subtitle of the switch while the matched screen is part of the tiled picture: it keeps this size
  ///
  /// In en, this message translates to:
  /// **'Following paused while tiled ({width}×{height})'**
  String sessionMatchPausedTiled(int width, int height);

  /// Subtitle of the switch while the tab shows another display: the matched screen keeps this size
  ///
  /// In en, this message translates to:
  /// **'Following paused while another display is shown ({width}×{height})'**
  String sessionMatchPausedOther(int width, int height);

  /// No description provided for @sessionMatchUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Unavailable: {reason}'**
  String sessionMatchUnavailable(String reason);

  /// No description provided for @sessionMatchHiDpiMenu.
  ///
  /// In en, this message translates to:
  /// **'HiDPI: {value}'**
  String sessionMatchHiDpiMenu(String value);

  /// No description provided for @sessionMatchHiDpiAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto (on from 175% scaling)'**
  String get sessionMatchHiDpiAuto;

  /// No description provided for @sessionMatchHiDpiAutoShort.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get sessionMatchHiDpiAutoShort;

  /// No description provided for @sessionMatchHiDpiOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get sessionMatchHiDpiOn;

  /// No description provided for @sessionMatchHiDpiOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get sessionMatchHiDpiOff;

  /// No description provided for @sessionMatchOldHost.
  ///
  /// In en, this message translates to:
  /// **'The other computer\'s app is out of date: to show another display, turn off “Match window size” first'**
  String get sessionMatchOldHost;

  /// No description provided for @sessionMatchScaleHint.
  ///
  /// In en, this message translates to:
  /// **'While the window is matched, the picture always fits the window'**
  String get sessionMatchScaleHint;

  /// No description provided for @sessionMatchFailedStart.
  ///
  /// In en, this message translates to:
  /// **'Window matching did not start: {reason}. Showing the normal picture.'**
  String sessionMatchFailedStart(String reason);

  /// No description provided for @sessionMatchFailedResize.
  ///
  /// In en, this message translates to:
  /// **'Window matching could not follow the window size: {reason}. The picture keeps its last size and tries again when the window changes.'**
  String sessionMatchFailedResize(String reason);

  /// No description provided for @sessionMatchEndedByHost.
  ///
  /// In en, this message translates to:
  /// **'The other computer ended window matching. Showing the normal picture; you can turn it on again from the display menu.'**
  String get sessionMatchEndedByHost;

  /// No description provided for @sessionMatchRestoredByHost.
  ///
  /// In en, this message translates to:
  /// **'The other computer ended window matching with its local controls and put the desktop back. Showing the normal picture; you can turn it on again from the display menu.'**
  String get sessionMatchRestoredByHost;

  /// No description provided for @sessionMatchEndedBecause.
  ///
  /// In en, this message translates to:
  /// **'Window matching ended: {reason}. Showing the normal picture.'**
  String sessionMatchEndedBecause(String reason);

  /// Subtitle of the window matching switch while another participant of the session has it; the name is drawn in their colour
  ///
  /// In en, this message translates to:
  /// **'{name} is using it'**
  String sessionMatchOccupiedBy(String name);

  /// Menu row and toast button that ends the other participant's window matching and starts one for this window
  ///
  /// In en, this message translates to:
  /// **'Take over'**
  String get sessionMatchTakeOver;

  /// No description provided for @sessionMatchTakeOverHint.
  ///
  /// In en, this message translates to:
  /// **'{name} returns to the normal picture and this window\'s size is used'**
  String sessionMatchTakeOverHint(String name);

  /// No description provided for @sessionMatchTakeOverHintUnknown.
  ///
  /// In en, this message translates to:
  /// **'The other connection returns to the normal picture and this window\'s size is used'**
  String get sessionMatchTakeOverHintUnknown;

  /// Why the take over row is greyed out: only whoever operates (or the only person connected) may take over
  ///
  /// In en, this message translates to:
  /// **'Take control first, then take over'**
  String get sessionMatchTakeOverNeedControl;

  /// No description provided for @sessionMatchTakingOver.
  ///
  /// In en, this message translates to:
  /// **'Taking over…'**
  String get sessionMatchTakingOver;

  /// No description provided for @sessionMatchTakingOverHint.
  ///
  /// In en, this message translates to:
  /// **'Restoring the old match and opening yours. This can take a few seconds.'**
  String get sessionMatchTakingOverHint;

  /// Line under the title of the card over the picture while a match of another participant is taken over
  ///
  /// In en, this message translates to:
  /// **'The other computer puts the old match back first, then opens one for this window. This takes a few seconds.'**
  String get sessionMatchTakingOverDetail;

  /// No description provided for @sessionMatchFailedStartNeedControl.
  ///
  /// In en, this message translates to:
  /// **'Window matching did not start: {reason}. Showing the normal picture. Take control first to take over.'**
  String sessionMatchFailedStartNeedControl(String reason);

  /// No description provided for @sessionMatchTakenOver.
  ///
  /// In en, this message translates to:
  /// **'Window matching was taken over by {name}. Showing the normal picture; to get it back, take it over from the display menu.'**
  String sessionMatchTakenOver(String name);

  /// No description provided for @sessionMatchTakenOverUnknown.
  ///
  /// In en, this message translates to:
  /// **'Window matching was taken over by another connection. Showing the normal picture; to get it back, take it over from the display menu.'**
  String get sessionMatchTakenOverUnknown;

  /// No description provided for @sessionMatchTakeOverFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not take over window matching: {reason}'**
  String sessionMatchTakeOverFailed(String reason);

  /// No description provided for @sessionMatchTakeOverWhyControl.
  ///
  /// In en, this message translates to:
  /// **'you do not have control, take control first'**
  String get sessionMatchTakeOverWhyControl;

  /// No description provided for @sessionMatchTakeOverWhyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the other computer\'s version cannot do this, update it and try again'**
  String get sessionMatchTakeOverWhyUnsupported;

  /// No description provided for @sessionMatchTakeOverWhyMove.
  ///
  /// In en, this message translates to:
  /// **'the other connection did not let go in time, try again in a moment'**
  String get sessionMatchTakeOverWhyMove;

  /// No description provided for @sessionMatchWhyDisabled.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not allowed virtual displays (turn it on in its Settings › Host security)'**
  String get sessionMatchWhyDisabled;

  /// No description provided for @sessionMatchWhyUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the other computer does not support it (it needs macOS 14 or later)'**
  String get sessionMatchWhyUnsupported;

  /// No description provided for @sessionMatchWhyPermission.
  ///
  /// In en, this message translates to:
  /// **'this connection may not control the other computer'**
  String get sessionMatchWhyPermission;

  /// No description provided for @sessionMatchWhySessionLimit.
  ///
  /// In en, this message translates to:
  /// **'this connection already has a virtual display or a workspace window, and it can only use one at a time; close that one first and try again'**
  String get sessionMatchWhySessionLimit;

  /// No description provided for @sessionMatchWhyHostLimit.
  ///
  /// In en, this message translates to:
  /// **'the other computer has reached its limit of virtual displays; try again once another connection has let one go'**
  String get sessionMatchWhyHostLimit;

  /// No description provided for @sessionMatchWhySize.
  ///
  /// In en, this message translates to:
  /// **'the window size is out of the range the other computer can make; resize the window and try again'**
  String get sessionMatchWhySize;

  /// No description provided for @sessionMatchWhyCreation.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not create the screen; try again in a moment'**
  String get sessionMatchWhyCreation;

  /// No description provided for @sessionMatchWhyNotFound.
  ///
  /// In en, this message translates to:
  /// **'the matched display is gone'**
  String get sessionMatchWhyNotFound;

  /// No description provided for @sessionMatchWhyOccupied.
  ///
  /// In en, this message translates to:
  /// **'another connection is using it'**
  String get sessionMatchWhyOccupied;

  /// No description provided for @sessionMatchWhyAccessibility.
  ///
  /// In en, this message translates to:
  /// **'the other computer has not given the app Accessibility permission, so it cannot move windows; allow it in System Settings there'**
  String get sessionMatchWhyAccessibility;

  /// No description provided for @sessionMatchWhyMove.
  ///
  /// In en, this message translates to:
  /// **'the other computer could not move its windows'**
  String get sessionMatchWhyMove;

  /// No description provided for @sessionMatchWhyTimeout.
  ///
  /// In en, this message translates to:
  /// **'the other computer did not answer in time, the connection may be slow'**
  String get sessionMatchWhyTimeout;

  /// No description provided for @sessionMatchWhyRateLimited.
  ///
  /// In en, this message translates to:
  /// **'too many requests in a short time, wait a moment and try again'**
  String get sessionMatchWhyRateLimited;

  /// Reason in a notice for an error code that has no text of its own; the code is for reporting it
  ///
  /// In en, this message translates to:
  /// **'the other computer reported an error that this version does not know ({code})'**
  String sessionMatchWhyUnknown(String code);

  /// No description provided for @sessionMatchWhyNone.
  ///
  /// In en, this message translates to:
  /// **'no reason was given'**
  String get sessionMatchWhyNone;

  /// No description provided for @sessionMatchWhyOther.
  ///
  /// In en, this message translates to:
  /// **'something went wrong'**
  String get sessionMatchWhyOther;

  /// Menu entry that draws or hides the other computer's mouse cursor in the picture
  ///
  /// In en, this message translates to:
  /// **'Show remote cursor'**
  String get sessionPrefShowCursor;

  /// Menu entry that exchanges the left and right mouse buttons sent to the other computer
  ///
  /// In en, this message translates to:
  /// **'Swap mouse buttons'**
  String get sessionPrefSwapButtons;

  /// Tooltip of the session-local display options
  ///
  /// In en, this message translates to:
  /// **'This session only. The starting value is in Settings.'**
  String get sessionPrefThisSessionOnly;

  /// No description provided for @sessionVirtualGroupCommon.
  ///
  /// In en, this message translates to:
  /// **'Common sizes'**
  String get sessionVirtualGroupCommon;

  /// No description provided for @sessionVirtualGroupMore.
  ///
  /// In en, this message translates to:
  /// **'More sizes'**
  String get sessionVirtualGroupMore;

  /// No description provided for @sessionVirtualGroupLaptop.
  ///
  /// In en, this message translates to:
  /// **'Laptops'**
  String get sessionVirtualGroupLaptop;

  /// No description provided for @sessionVirtualGroupSmall.
  ///
  /// In en, this message translates to:
  /// **'Smaller screens'**
  String get sessionVirtualGroupSmall;

  /// No description provided for @sessionVirtualGroupPortrait.
  ///
  /// In en, this message translates to:
  /// **'Portrait'**
  String get sessionVirtualGroupPortrait;

  /// No description provided for @sessionVirtualGroupTablet.
  ///
  /// In en, this message translates to:
  /// **'Tablets'**
  String get sessionVirtualGroupTablet;

  /// No description provided for @sessionVirtualTagFullHd.
  ///
  /// In en, this message translates to:
  /// **'Full HD'**
  String get sessionVirtualTagFullHd;

  /// No description provided for @sessionVirtualTagQhd.
  ///
  /// In en, this message translates to:
  /// **'2K'**
  String get sessionVirtualTagQhd;

  /// No description provided for @sessionVirtualTagUhd.
  ///
  /// In en, this message translates to:
  /// **'4K'**
  String get sessionVirtualTagUhd;

  /// No description provided for @sessionVirtualTagLaptopCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact laptop'**
  String get sessionVirtualTagLaptopCompact;

  /// No description provided for @sessionVirtualTagLaptop.
  ///
  /// In en, this message translates to:
  /// **'Laptop'**
  String get sessionVirtualTagLaptop;

  /// No description provided for @sessionVirtualTagLaptopSharp.
  ///
  /// In en, this message translates to:
  /// **'Laptop, sharp'**
  String get sessionVirtualTagLaptopSharp;

  /// No description provided for @sessionVirtualTagLaptopLarge.
  ///
  /// In en, this message translates to:
  /// **'Large laptop, sharp'**
  String get sessionVirtualTagLaptopLarge;

  /// No description provided for @sessionVirtualTagHd.
  ///
  /// In en, this message translates to:
  /// **'HD'**
  String get sessionVirtualTagHd;

  /// No description provided for @sessionVirtualTagHdPlus.
  ///
  /// In en, this message translates to:
  /// **'HD+'**
  String get sessionVirtualTagHdPlus;

  /// No description provided for @sessionVirtualTagLaptopOld.
  ///
  /// In en, this message translates to:
  /// **'Older laptop'**
  String get sessionVirtualTagLaptopOld;

  /// No description provided for @sessionVirtualTagPortrait.
  ///
  /// In en, this message translates to:
  /// **'Portrait'**
  String get sessionVirtualTagPortrait;

  /// No description provided for @sessionVirtualTagPortraitQhd.
  ///
  /// In en, this message translates to:
  /// **'Portrait 2K'**
  String get sessionVirtualTagPortraitQhd;

  /// No description provided for @sessionVirtualTagTablet.
  ///
  /// In en, this message translates to:
  /// **'Tablet'**
  String get sessionVirtualTagTablet;

  /// No description provided for @sessionVirtualTagTabletLarge.
  ///
  /// In en, this message translates to:
  /// **'Large tablet'**
  String get sessionVirtualTagTabletLarge;

  /// No description provided for @sessionVirtualCustomEntry.
  ///
  /// In en, this message translates to:
  /// **'Custom size…'**
  String get sessionVirtualCustomEntry;

  /// No description provided for @sessionVirtualCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom virtual display size'**
  String get sessionVirtualCustomTitle;

  /// No description provided for @sessionVirtualCustomIntro.
  ///
  /// In en, this message translates to:
  /// **'Pick the size of the new screen, in pixels.'**
  String get sessionVirtualCustomIntro;

  /// No description provided for @sessionVirtualCustomWidth.
  ///
  /// In en, this message translates to:
  /// **'Width'**
  String get sessionVirtualCustomWidth;

  /// No description provided for @sessionVirtualCustomHeight.
  ///
  /// In en, this message translates to:
  /// **'Height'**
  String get sessionVirtualCustomHeight;

  /// No description provided for @sessionVirtualCustomSwap.
  ///
  /// In en, this message translates to:
  /// **'Swap width and height'**
  String get sessionVirtualCustomSwap;

  /// No description provided for @sessionVirtualCustomHelp.
  ///
  /// In en, this message translates to:
  /// **'Even numbers from {min} to {max} pixels on each side.'**
  String sessionVirtualCustomHelp(int min, int max);

  /// No description provided for @sessionVirtualCustomRatio.
  ///
  /// In en, this message translates to:
  /// **'Aspect ratio {ratio}'**
  String sessionVirtualCustomRatio(String ratio);

  /// No description provided for @sessionVirtualCustomErrMin.
  ///
  /// In en, this message translates to:
  /// **'At least {min}'**
  String sessionVirtualCustomErrMin(int min);

  /// No description provided for @sessionVirtualCustomErrMax.
  ///
  /// In en, this message translates to:
  /// **'At most {max}'**
  String sessionVirtualCustomErrMax(int max);

  /// No description provided for @sessionVirtualCustomErrEven.
  ///
  /// In en, this message translates to:
  /// **'Use an even number'**
  String get sessionVirtualCustomErrEven;

  /// No description provided for @sessionVirtualCustomErrPixels.
  ///
  /// In en, this message translates to:
  /// **'That is too many pixels in all. Keep width × height under {limit} million.'**
  String sessionVirtualCustomErrPixels(String limit);

  /// No description provided for @sessionVirtualCustomAdd.
  ///
  /// In en, this message translates to:
  /// **'Add display'**
  String get sessionVirtualCustomAdd;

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

  /// No description provided for @winSessionBadgeTip.
  ///
  /// In en, this message translates to:
  /// **'The Windows session you are looking at.'**
  String get winSessionBadgeTip;

  /// No description provided for @winSessionBadgeTipSwitch.
  ///
  /// In en, this message translates to:
  /// **'The Windows session you are looking at. Press to switch to another one.'**
  String get winSessionBadgeTipSwitch;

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

  /// No description provided for @winSessionPickerIntro.
  ///
  /// In en, this message translates to:
  /// **'{name} has more than one Windows session. Choose the one you want to see and control.'**
  String winSessionPickerIntro(String name);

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

  /// No description provided for @winSessionSwitching.
  ///
  /// In en, this message translates to:
  /// **'Switching…'**
  String get winSessionSwitching;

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

  /// No description provided for @winSessionSection.
  ///
  /// In en, this message translates to:
  /// **'Windows session'**
  String get winSessionSection;

  /// No description provided for @sessionDisplaysSection.
  ///
  /// In en, this message translates to:
  /// **'Displays'**
  String get sessionDisplaysSection;

  /// No description provided for @sessionToolbarDisplaysAndSessions.
  ///
  /// In en, this message translates to:
  /// **'Switch display or Windows session'**
  String get sessionToolbarDisplaysAndSessions;

  /// No description provided for @winSessionSwitchTip.
  ///
  /// In en, this message translates to:
  /// **'Switch Windows session'**
  String get winSessionSwitchTip;

  /// No description provided for @winSessionMenuWhy.
  ///
  /// In en, this message translates to:
  /// **'Disconnected. You can pick it again after they reconnect.'**
  String get winSessionMenuWhy;

  /// No description provided for @winSessionErrOther.
  ///
  /// In en, this message translates to:
  /// **'Switching did not work.'**
  String get winSessionErrOther;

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

  /// No description provided for @winSessionWhySwap.
  ///
  /// In en, this message translates to:
  /// **'Swapping who controls whom does not work in a Remote Desktop session. Switch to the console session first.'**
  String get winSessionWhySwap;

  /// No description provided for @settingsOpenDisplayTabs.
  ///
  /// In en, this message translates to:
  /// **'Open a tab for each display on connection'**
  String get settingsOpenDisplayTabs;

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

  /// No description provided for @settingsSectionSecurity.
  ///
  /// In en, this message translates to:
  /// **'Security of this device'**
  String get settingsSectionSecurity;

  /// No description provided for @settingsSectionSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsSectionSystem;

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

  /// No description provided for @settingsTabBar.
  ///
  /// In en, this message translates to:
  /// **'Tab bar position'**
  String get settingsTabBar;

  /// No description provided for @settingsTabBarHint.
  ///
  /// In en, this message translates to:
  /// **'Where the tabs of a window are shown.'**
  String get settingsTabBarHint;

  /// No description provided for @settingsTabBarTop.
  ///
  /// In en, this message translates to:
  /// **'Top'**
  String get settingsTabBarTop;

  /// No description provided for @settingsTabBarLeft.
  ///
  /// In en, this message translates to:
  /// **'Left'**
  String get settingsTabBarLeft;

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

  /// No description provided for @settingsQualityHint.
  ///
  /// In en, this message translates to:
  /// **'Used by new sessions; you can change it during a session.'**
  String get settingsQualityHint;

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

  /// No description provided for @settingsMacShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Mac-style shortcuts'**
  String get settingsMacShortcuts;

  /// No description provided for @settingsMacShortcutsHint.
  ///
  /// In en, this message translates to:
  /// **'When a Windows or Linux computer controls a Mac, Ctrl acts as Command and Win as Control. A session can still turn it off.'**
  String get settingsMacShortcutsHint;

  /// No description provided for @settingsDefaultPermissions.
  ///
  /// In en, this message translates to:
  /// **'Default permissions'**
  String get settingsDefaultPermissions;

  /// No description provided for @settingsDefaultPermissionsHint.
  ///
  /// In en, this message translates to:
  /// **'Pre-selected in the confirmation window. Viewing is always allowed.'**
  String get settingsDefaultPermissionsHint;

  /// No description provided for @settingsPermissionLocked.
  ///
  /// In en, this message translates to:
  /// **'Always on'**
  String get settingsPermissionLocked;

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

  /// No description provided for @settingsFixedPasswordSetAction.
  ///
  /// In en, this message translates to:
  /// **'Set password…'**
  String get settingsFixedPasswordSetAction;

  /// No description provided for @settingsFixedPasswordChangeAction.
  ///
  /// In en, this message translates to:
  /// **'Change password…'**
  String get settingsFixedPasswordChangeAction;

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

  /// No description provided for @settingsFixedPasswordServiceLength.
  ///
  /// In en, this message translates to:
  /// **'Use {min}–{max} UTF-8 bytes for background hosting'**
  String settingsFixedPasswordServiceLength(int min, int max);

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

  /// No description provided for @settingsDiagTitle.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics: this app’s own identity'**
  String get settingsDiagTitle;

  /// No description provided for @settingsDiagHint.
  ///
  /// In en, this message translates to:
  /// **'The background service hosts this computer, so the ID above is the one to give out. The app has an identity of its own that is shown here only for troubleshooting. Do not use it to connect.'**
  String get settingsDiagHint;

  /// Hint of the background row in the settings of a Linux desktop whose background service runs.
  ///
  /// In en, this message translates to:
  /// **'The background service runs under systemd and starts with the computer, so it can be reached with this window closed. To stop or remove it, use systemd or your package manager.'**
  String get settingsBackgroundLinuxHint;

  /// Hint of the background row in the settings of a Linux desktop whose background service is installed but stopped.
  ///
  /// In en, this message translates to:
  /// **'The background service is installed but not running. Start it with systemd. To remove it, use your package manager.'**
  String get settingsBackgroundLinuxStoppedHint;

  /// Setup guide, Linux: why the background item is not met. The command and the unit name stay as they are.
  ///
  /// In en, this message translates to:
  /// **'The service is installed but not running. Start it with systemd: sudo systemctl start kubedesk-agent.'**
  String get settingsUnattendedBackgroundStoppedLinux;

  /// Setup guide, Linux: the reminder about sleep. The service blocks sleep while a connection is open and releases it after the last one ends; with no connection a sleeping computer is unreachable. There is no switch for this on Linux.
  ///
  /// In en, this message translates to:
  /// **'While someone is connected, KubeDesk keeps this computer from going to sleep, and lets it sleep again once everyone has disconnected. With nobody connected, a sleeping computer can’t be reached, so in your system settings turn automatic sleep off or set it much longer.'**
  String get settingsUnattendedSleepBodyLinux;

  /// Setup guide, Linux: the fixed password is missing, and this sign-in is not an administrator.
  ///
  /// In en, this message translates to:
  /// **'Not set yet. Only an administrator of this computer can set it.'**
  String get settingsUnattendedFixedAdminOnly;

  /// Setup guide, Linux: the accept mode waits for a click, and this sign-in is not an administrator.
  ///
  /// In en, this message translates to:
  /// **'It is set to “Always ask me to confirm”. Only an administrator of this computer can change that.'**
  String get settingsUnattendedApprovalAdminOnly;

  /// Note at the top of the security settings of a Linux desktop whose background service lets only administrators change settings.
  ///
  /// In en, this message translates to:
  /// **'You’re not an administrator of this computer, so you can only view these settings. A member of the sudo, admin or wheel group can change them.'**
  String get settingsServiceReadOnlyNote;

  /// Shown when the background service refuses a change because this sign-in is not allowed to make it (on Linux: not an administrator).
  ///
  /// In en, this message translates to:
  /// **'This sign-in can’t change this. Ask an administrator of this computer.'**
  String get settingsErrAdminOnly;

  /// Short line on the home card, after the state of a setting, where the background service of a Linux desktop lets only administrators change it and this sign-in is not one.
  ///
  /// In en, this message translates to:
  /// **'Only an administrator can change this.'**
  String get homeAdminOnly;

  /// Title of the switch in the security settings of a Linux desktop with the background service. DRM is the Linux graphics interface the service reads the screen from.
  ///
  /// In en, this message translates to:
  /// **'Screen capture at sign-in and lock screens (DRM)'**
  String get settingsDrmTitle;

  /// Hint under the DRM capture switch. Says what the switch changes.
  ///
  /// In en, this message translates to:
  /// **'When on, the service reads the screen straight from the graphics card on the Wayland sign-in screen, on the lock screen, and whenever the desktop portal has not given permission, and it types with a virtual keyboard and mouse. This lets you sign in and unlock this computer remotely.'**
  String get settingsDrmHint;

  /// No description provided for @settingsProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Network proxy'**
  String get settingsProxyTitle;

  /// No description provided for @settingsProxyHint.
  ///
  /// In en, this message translates to:
  /// **'Reach the network through a SOCKS5 or HTTP proxy.'**
  String get settingsProxyHint;

  /// No description provided for @settingsProxyOnHint.
  ///
  /// In en, this message translates to:
  /// **'On: connections only go through the server relay, never direct.'**
  String get settingsProxyOnHint;

  /// No description provided for @settingsProxyOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsProxyOff;

  /// No description provided for @settingsProxyEdit.
  ///
  /// In en, this message translates to:
  /// **'Set up…'**
  String get settingsProxyEdit;

  /// No description provided for @settingsProxySaved.
  ///
  /// In en, this message translates to:
  /// **'Proxy saved'**
  String get settingsProxySaved;

  /// No description provided for @settingsProxySavedOff.
  ///
  /// In en, this message translates to:
  /// **'Proxy turned off'**
  String get settingsProxySavedOff;

  /// No description provided for @settingsProxyKindNone.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get settingsProxyKindNone;

  /// No description provided for @settingsProxyRelayNote.
  ///
  /// In en, this message translates to:
  /// **'When on, connections only go through the server relay, never direct. Speed depends on the server, and local-network and direct connections are not used.'**
  String get settingsProxyRelayNote;

  /// No description provided for @settingsProxyHost.
  ///
  /// In en, this message translates to:
  /// **'Host'**
  String get settingsProxyHost;

  /// No description provided for @settingsProxyPort.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get settingsProxyPort;

  /// No description provided for @settingsProxyUser.
  ///
  /// In en, this message translates to:
  /// **'User name'**
  String get settingsProxyUser;

  /// No description provided for @settingsProxyPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get settingsProxyPassword;

  /// No description provided for @settingsProxyOptional.
  ///
  /// In en, this message translates to:
  /// **'Optional'**
  String get settingsProxyOptional;

  /// No description provided for @settingsProxyErrHost.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid proxy host, for example proxy.example.com'**
  String get settingsProxyErrHost;

  /// No description provided for @settingsProxyErrPort.
  ///
  /// In en, this message translates to:
  /// **'The port must be between 1 and 65535'**
  String get settingsProxyErrPort;

  /// No description provided for @settingsProxySavedUnreachableTitle.
  ///
  /// In en, this message translates to:
  /// **'Proxy saved, but the server can’t be reached yet'**
  String get settingsProxySavedUnreachableTitle;

  /// No description provided for @settingsProxySavedUnreachableBody.
  ///
  /// In en, this message translates to:
  /// **'Check the proxy address, port and account. You can fix them and save again.'**
  String get settingsProxySavedUnreachableBody;

  /// No description provided for @settingsDisplayScale.
  ///
  /// In en, this message translates to:
  /// **'Default scaling'**
  String get settingsDisplayScale;

  /// No description provided for @settingsDisplayScaleHint.
  ///
  /// In en, this message translates to:
  /// **'New sessions start with this. You can still change it inside a session without touching this setting.'**
  String get settingsDisplayScaleHint;

  /// No description provided for @settingsDisplayScaleFit.
  ///
  /// In en, this message translates to:
  /// **'Fit window'**
  String get settingsDisplayScaleFit;

  /// No description provided for @settingsDisplayScaleOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original size'**
  String get settingsDisplayScaleOriginal;

  /// No description provided for @settingsDisplayScaleStretch.
  ///
  /// In en, this message translates to:
  /// **'Stretch to fill'**
  String get settingsDisplayScaleStretch;

  /// No description provided for @settingsDisplayCursor.
  ///
  /// In en, this message translates to:
  /// **'Show the remote cursor'**
  String get settingsDisplayCursor;

  /// No description provided for @settingsDisplayCursorHint.
  ///
  /// In en, this message translates to:
  /// **'Turn off to see only your own pointer. Applies to sessions opened afterwards.'**
  String get settingsDisplayCursorHint;

  /// No description provided for @settingsDisplaySwapButtons.
  ///
  /// In en, this message translates to:
  /// **'Swap left and right mouse buttons'**
  String get settingsDisplaySwapButtons;

  /// No description provided for @settingsDisplaySwapButtonsHint.
  ///
  /// In en, this message translates to:
  /// **'The left button acts as the right one and the other way round. Applies to sessions opened afterwards.'**
  String get settingsDisplaySwapButtonsHint;

  /// No description provided for @settingsDeviceNameTitle.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get settingsDeviceNameTitle;

  /// No description provided for @settingsDeviceNameRowHint.
  ///
  /// In en, this message translates to:
  /// **'This is the name other people see in their lists.'**
  String get settingsDeviceNameRowHint;

  /// No description provided for @settingsDeviceNameEdit.
  ///
  /// In en, this message translates to:
  /// **'Rename…'**
  String get settingsDeviceNameEdit;

  /// No description provided for @settingsDeviceNameHint.
  ///
  /// In en, this message translates to:
  /// **'The name syncs to the server, so others see the new name too. Your device ID does not change.'**
  String get settingsDeviceNameHint;

  /// No description provided for @settingsDeviceNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get settingsDeviceNameLabel;

  /// No description provided for @settingsDeviceNameInvalid.
  ///
  /// In en, this message translates to:
  /// **'The name can’t be empty or longer than 128 bytes (a Chinese character takes about 3)'**
  String get settingsDeviceNameInvalid;

  /// No description provided for @settingsDeviceNameSaved.
  ///
  /// In en, this message translates to:
  /// **'Device name updated'**
  String get settingsDeviceNameSaved;

  /// No description provided for @settingsBackgroundTitle.
  ///
  /// In en, this message translates to:
  /// **'Run in the background (unattended)'**
  String get settingsBackgroundTitle;

  /// No description provided for @settingsBackgroundMacHint.
  ///
  /// In en, this message translates to:
  /// **'Runs in the background after you log in, so this computer can still be reached when this window is closed. It keeps the same device ID.'**
  String get settingsBackgroundMacHint;

  /// No description provided for @settingsBackgroundWindowsHint.
  ///
  /// In en, this message translates to:
  /// **'The installed edition runs as a system service, so the lock screen and sign-in screen can be controlled too.'**
  String get settingsBackgroundWindowsHint;

  /// No description provided for @settingsBackgroundAfterInstall.
  ///
  /// In en, this message translates to:
  /// **'Available after installing'**
  String get settingsBackgroundAfterInstall;

  /// No description provided for @settingsBackgroundAfterInstallHint.
  ///
  /// In en, this message translates to:
  /// **'The portable edition can only be controlled while the app is open and you are signed in. Installing enables background running.'**
  String get settingsBackgroundAfterInstallHint;

  /// No description provided for @settingsBackgroundRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get settingsBackgroundRunning;

  /// No description provided for @settingsBackgroundStopped.
  ///
  /// In en, this message translates to:
  /// **'Not running'**
  String get settingsBackgroundStopped;

  /// No description provided for @settingsDeviceNameEditTip.
  ///
  /// In en, this message translates to:
  /// **'Rename this device'**
  String get settingsDeviceNameEditTip;

  /// No description provided for @settingsProxyErrLogin.
  ///
  /// In en, this message translates to:
  /// **'Login not accepted: a password needs a user name, an HTTP user name cannot contain a colon, and a SOCKS5 login needs both a user name and a password.'**
  String get settingsProxyErrLogin;

  /// No description provided for @settingsErrLocked.
  ///
  /// In en, this message translates to:
  /// **'Settings are locked. Enter your PIN first.'**
  String get settingsErrLocked;

  /// No description provided for @settingsErrWrongPin.
  ///
  /// In en, this message translates to:
  /// **'That PIN is not correct'**
  String get settingsErrWrongPin;

  /// No description provided for @settingsErrRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many wrong attempts. Please wait about a minute and try again.'**
  String get settingsErrRateLimited;

  /// No description provided for @settingsErrManaged.
  ///
  /// In en, this message translates to:
  /// **'This is set by your administrator and cannot be changed here.'**
  String get settingsErrManaged;

  /// No description provided for @settingsErrInvalid.
  ///
  /// In en, this message translates to:
  /// **'That value is not valid. Please check it and try again.'**
  String get settingsErrInvalid;

  /// No description provided for @settingsErrNetwork.
  ///
  /// In en, this message translates to:
  /// **'Cannot reach the server. Check your connection and try again.'**
  String get settingsErrNetwork;

  /// No description provided for @settingsErrGeneric.
  ///
  /// In en, this message translates to:
  /// **'That didn’t work. Please try again.'**
  String get settingsErrGeneric;

  /// No description provided for @settingsSavedUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Saved, but the server can’t be reached right now.'**
  String get settingsSavedUnreachable;

  /// No description provided for @settingsAcceptTitle.
  ///
  /// In en, this message translates to:
  /// **'How to accept connections'**
  String get settingsAcceptTitle;

  /// No description provided for @settingsAcceptHint.
  ///
  /// In en, this message translates to:
  /// **'When someone connects to this computer: let them straight in, or wait for you to confirm here.'**
  String get settingsAcceptHint;

  /// No description provided for @settingsAcceptRecommended.
  ///
  /// In en, this message translates to:
  /// **'Recommended'**
  String get settingsAcceptRecommended;

  /// No description provided for @settingsAcceptManaged.
  ///
  /// In en, this message translates to:
  /// **'Required by your administrator'**
  String get settingsAcceptManaged;

  /// No description provided for @settingsAcceptFixedTitle.
  ///
  /// In en, this message translates to:
  /// **'Fixed password connects directly; one-time passwords need confirmation'**
  String get settingsAcceptFixedTitle;

  /// No description provided for @settingsAcceptFixedHint.
  ///
  /// In en, this message translates to:
  /// **'People using the fixed password go straight in, which suits unattended access. Anyone using a one-time password, or no password, needs you to confirm on this computer.'**
  String get settingsAcceptFixedHint;

  /// No description provided for @settingsAcceptPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect directly when the password is correct'**
  String get settingsAcceptPasswordTitle;

  /// No description provided for @settingsAcceptPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'Neither the fixed nor the one-time password needs a confirmation: a correct password gets in. Choose this only if one-time passwords stay with the right people.'**
  String get settingsAcceptPasswordHint;

  /// No description provided for @settingsAcceptAlwaysTitle.
  ///
  /// In en, this message translates to:
  /// **'Always ask me to confirm'**
  String get settingsAcceptAlwaysTitle;

  /// No description provided for @settingsAcceptAlwaysHint.
  ///
  /// In en, this message translates to:
  /// **'Every connection waits for your click on this computer, even with the right password. Nobody can get in while you are away.'**
  String get settingsAcceptAlwaysHint;

  /// No description provided for @settingsUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter your PIN to unlock settings'**
  String get settingsUnlockTitle;

  /// No description provided for @settingsUnlockBody.
  ///
  /// In en, this message translates to:
  /// **'This setting is protected by the settings lock. Once unlocked, you can make changes for 5 minutes.'**
  String get settingsUnlockBody;

  /// No description provided for @settingsUnlockAction.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get settingsUnlockAction;

  /// No description provided for @settingsLockPinLabel.
  ///
  /// In en, this message translates to:
  /// **'PIN'**
  String get settingsLockPinLabel;

  /// No description provided for @settingsLockedBannerTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings are locked'**
  String get settingsLockedBannerTitle;

  /// No description provided for @settingsLockedBannerBody.
  ///
  /// In en, this message translates to:
  /// **'Enter your PIN to change the server, proxy and security settings.'**
  String get settingsLockedBannerBody;

  /// No description provided for @settingsLockedMarkTip.
  ///
  /// In en, this message translates to:
  /// **'Locked: enter your PIN before changing this'**
  String get settingsLockedMarkTip;

  /// No description provided for @settingsLockSection.
  ///
  /// In en, this message translates to:
  /// **'Settings lock'**
  String get settingsLockSection;

  /// No description provided for @settingsLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Protect settings with a PIN'**
  String get settingsLockTitle;

  /// No description provided for @settingsLockHint.
  ///
  /// In en, this message translates to:
  /// **'With a PIN set, changing the server, proxy and security settings needs the PIN first. An unlock lasts 5 minutes and ends when the app quits. It stops casual changes; it is not strong isolation. For strict control, use administrator policy.'**
  String get settingsLockHint;

  /// No description provided for @settingsLockStatusOff.
  ///
  /// In en, this message translates to:
  /// **'No PIN set'**
  String get settingsLockStatusOff;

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
  /// **'Unlocked · {time} left'**
  String settingsLockStatusUnlockedLeft(String time);

  /// No description provided for @settingsLockSetAction.
  ///
  /// In en, this message translates to:
  /// **'Set PIN…'**
  String get settingsLockSetAction;

  /// No description provided for @settingsLockChangeAction.
  ///
  /// In en, this message translates to:
  /// **'Change PIN…'**
  String get settingsLockChangeAction;

  /// No description provided for @settingsLockNowAction.
  ///
  /// In en, this message translates to:
  /// **'Lock now'**
  String get settingsLockNowAction;

  /// No description provided for @settingsLockClearAction.
  ///
  /// In en, this message translates to:
  /// **'Remove PIN'**
  String get settingsLockClearAction;

  /// No description provided for @settingsLockedToast.
  ///
  /// In en, this message translates to:
  /// **'Settings locked'**
  String get settingsLockedToast;

  /// No description provided for @settingsLockPinSaved.
  ///
  /// In en, this message translates to:
  /// **'PIN saved. Settings are now locked.'**
  String get settingsLockPinSaved;

  /// No description provided for @settingsLockPinCleared.
  ///
  /// In en, this message translates to:
  /// **'PIN removed'**
  String get settingsLockPinCleared;

  /// No description provided for @settingsLockClearTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove the PIN?'**
  String get settingsLockClearTitle;

  /// No description provided for @settingsLockClearBody.
  ///
  /// In en, this message translates to:
  /// **'Without a PIN, anyone who can use this computer can change these settings.'**
  String get settingsLockClearBody;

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

  /// No description provided for @settingsLockPinRequirement.
  ///
  /// In en, this message translates to:
  /// **'Use 4 to 12 digits.'**
  String get settingsLockPinRequirement;

  /// No description provided for @settingsLockPinNew.
  ///
  /// In en, this message translates to:
  /// **'New PIN'**
  String get settingsLockPinNew;

  /// No description provided for @settingsLockPinConfirm.
  ///
  /// In en, this message translates to:
  /// **'Enter it again'**
  String get settingsLockPinConfirm;

  /// No description provided for @settingsLockPinInvalid.
  ///
  /// In en, this message translates to:
  /// **'The PIN needs 4 to 12 digits'**
  String get settingsLockPinInvalid;

  /// No description provided for @settingsLockPinMismatch.
  ///
  /// In en, this message translates to:
  /// **'The PINs do not match'**
  String get settingsLockPinMismatch;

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
  /// **'When a device that has never connected to this computer asks to connect, you are shown a scam warning and Allow stays locked for 5 seconds. A fixed password set or changed in the last 24 hours also needs your confirmation when a new device uses it.'**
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

  /// No description provided for @settingsHostSecManaged.
  ///
  /// In en, this message translates to:
  /// **'Set by your administrator'**
  String get settingsHostSecManaged;

  /// No description provided for @settingsHostSecErrIdle.
  ///
  /// In en, this message translates to:
  /// **'Enter a number of minutes from 0 to 1440.'**
  String get settingsHostSecErrIdle;

  /// No description provided for @settingsHostSecErrAllowlist.
  ///
  /// In en, this message translates to:
  /// **'The list contains an address that is not valid.'**
  String get settingsHostSecErrAllowlist;

  /// No description provided for @settingsHostSecErrDirectory.
  ///
  /// In en, this message translates to:
  /// **'That folder path is not valid.'**
  String get settingsHostSecErrDirectory;

  /// No description provided for @settingsHostSecMinutes.
  ///
  /// In en, this message translates to:
  /// **'min'**
  String get settingsHostSecMinutes;

  /// No description provided for @settingsHostSecIdleTitle.
  ///
  /// In en, this message translates to:
  /// **'Disconnect when idle'**
  String get settingsHostSecIdleTitle;

  /// No description provided for @settingsHostSecIdleHint.
  ///
  /// In en, this message translates to:
  /// **'End the session when the other side has done nothing for this long. 0 turns it off.'**
  String get settingsHostSecIdleHint;

  /// No description provided for @settingsHostSecIdleNone.
  ///
  /// In en, this message translates to:
  /// **'Idle disconnect is off.'**
  String get settingsHostSecIdleNone;

  /// No description provided for @settingsHostSecIdleLocalOnly.
  ///
  /// In en, this message translates to:
  /// **'In effect: {minutes} min, set on this computer.'**
  String settingsHostSecIdleLocalOnly(int minutes);

  /// No description provided for @settingsHostSecIdleServerOnly.
  ///
  /// In en, this message translates to:
  /// **'In effect: {minutes} min from the server policy (nothing set here).'**
  String settingsHostSecIdleServerOnly(int minutes);

  /// No description provided for @settingsHostSecIdleBoth.
  ///
  /// In en, this message translates to:
  /// **'Server policy {server} min, this computer {local} min. The shorter one, {effective} min, applies.'**
  String settingsHostSecIdleBoth(int server, int local, int effective);

  /// No description provided for @settingsHostSecAllowlistTitle.
  ///
  /// In en, this message translates to:
  /// **'IP allowlist'**
  String get settingsHostSecAllowlistTitle;

  /// No description provided for @settingsHostSecAllowlistHint.
  ///
  /// In en, this message translates to:
  /// **'Only accept connections from these addresses. Use an IP address or a network range; leave it empty for no limit.'**
  String get settingsHostSecAllowlistHint;

  /// No description provided for @settingsHostSecAllowlistInvalid.
  ///
  /// In en, this message translates to:
  /// **'Not a valid IP or network, for example 192.0.2.10 or 192.0.2.0/24'**
  String get settingsHostSecAllowlistInvalid;

  /// No description provided for @settingsHostSecAllowlistDuplicate.
  ///
  /// In en, this message translates to:
  /// **'Already in the list'**
  String get settingsHostSecAllowlistDuplicate;

  /// No description provided for @settingsHostSecAllowlistFull.
  ///
  /// In en, this message translates to:
  /// **'At most {max} entries'**
  String settingsHostSecAllowlistFull(int max);

  /// No description provided for @settingsHostSecAllowlistRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove {entry}'**
  String settingsHostSecAllowlistRemove(String entry);

  /// No description provided for @settingsHostSecAllowlistAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get settingsHostSecAllowlistAdd;

  /// No description provided for @settingsHostSecAllowlistProxyWarning.
  ///
  /// In en, this message translates to:
  /// **'Servers behind a reverse proxy may not see the real source address; once the list is on, those connections are refused.'**
  String get settingsHostSecAllowlistProxyWarning;

  /// No description provided for @settingsHostSecAllowlistOnTitle.
  ///
  /// In en, this message translates to:
  /// **'Allowlist is on: other addresses are refused'**
  String get settingsHostSecAllowlistOnTitle;

  /// No description provided for @settingsHostSecLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Lock the screen after a session'**
  String get settingsHostSecLockTitle;

  /// No description provided for @settingsHostSecLockHint.
  ///
  /// In en, this message translates to:
  /// **'When the last session that could control this computer ends, its screen is locked.'**
  String get settingsHostSecLockHint;

  /// No description provided for @settingsHostSecAwakeTitle.
  ///
  /// In en, this message translates to:
  /// **'Stay awake while being controlled'**
  String get settingsHostSecAwakeTitle;

  /// No description provided for @settingsHostSecAwakeHint.
  ///
  /// In en, this message translates to:
  /// **'Keeps this computer and its display awake while someone controls it, and restores normal sleep afterwards. A computer that is already asleep still can’t be reached.'**
  String get settingsHostSecAwakeHint;

  /// No description provided for @settingsHostSecRecordTitle.
  ///
  /// In en, this message translates to:
  /// **'Record incoming sessions automatically'**
  String get settingsHostSecRecordTitle;

  /// No description provided for @settingsHostSecRecordHint.
  ///
  /// In en, this message translates to:
  /// **'While someone controls this computer, record what this computer shows, on this computer.'**
  String get settingsHostSecRecordHint;

  /// No description provided for @settingsHostSecDirTitle.
  ///
  /// In en, this message translates to:
  /// **'Recording folder'**
  String get settingsHostSecDirTitle;

  /// No description provided for @settingsHostSecDirHint.
  ///
  /// In en, this message translates to:
  /// **'Type a folder on this computer. Leave it empty to use the default (the recordings folder in the data directory).'**
  String get settingsHostSecDirHint;

  /// No description provided for @settingsHostSecDirDefault.
  ///
  /// In en, this message translates to:
  /// **'Default folder'**
  String get settingsHostSecDirDefault;

  /// No description provided for @settingsHostSecDirReset.
  ///
  /// In en, this message translates to:
  /// **'Use default'**
  String get settingsHostSecDirReset;

  /// macOS only. Switch that makes the windows a phone workspace shows live on a virtual display instead of resizing them on the real screen
  ///
  /// In en, this message translates to:
  /// **'Experimental: host the phone workspace on a virtual display'**
  String get settingsHostSecVirtualTitle;

  /// No description provided for @settingsHostSecVirtualHint.
  ///
  /// In en, this message translates to:
  /// **'When on, the windows a phone workspace uses are moved to a virtual display, and the window layout on your real screens stays as it is.\nThis relies on an undocumented system feature, which may stop working after a system update. If that happens, it switches back to resizing the windows directly, automatically. Applies to new connections.'**
  String get settingsHostSecVirtualHint;

  /// Shown beside the scam-warning switch when an administrator policy has turned the warnings off.
  ///
  /// In en, this message translates to:
  /// **'Turned off by your administrator'**
  String get settingsFraudManaged;

  /// No description provided for @settingsUnattendedTitle.
  ///
  /// In en, this message translates to:
  /// **'Unattended access'**
  String get settingsUnattendedTitle;

  /// No description provided for @settingsUnattendedIntro.
  ///
  /// In en, this message translates to:
  /// **'Reach this computer even when nobody is sitting at it. All of these need to be in place.'**
  String get settingsUnattendedIntro;

  /// No description provided for @settingsUnattendedReady.
  ///
  /// In en, this message translates to:
  /// **'Ready: the fixed password connects directly, with nobody at the computer.'**
  String get settingsUnattendedReady;

  /// No description provided for @settingsUnattendedMissing.
  ///
  /// In en, this message translates to:
  /// **'{count} to go: {names}'**
  String settingsUnattendedMissing(int count, String names);

  /// No description provided for @settingsUnattendedSeparator.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get settingsUnattendedSeparator;

  /// No description provided for @settingsUnattendedPillReady.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get settingsUnattendedPillReady;

  /// No description provided for @settingsUnattendedPillMissing.
  ///
  /// In en, this message translates to:
  /// **'{count} to go'**
  String settingsUnattendedPillMissing(int count);

  /// No description provided for @settingsUnattendedOpen.
  ///
  /// In en, this message translates to:
  /// **'Setup guide…'**
  String get settingsUnattendedOpen;

  /// No description provided for @settingsUnattendedCheck.
  ///
  /// In en, this message translates to:
  /// **'Check'**
  String get settingsUnattendedCheck;

  /// No description provided for @settingsUnattendedSetUp.
  ///
  /// In en, this message translates to:
  /// **'Setup guide'**
  String get settingsUnattendedSetUp;

  /// No description provided for @settingsUnattendedKindFixed.
  ///
  /// In en, this message translates to:
  /// **'fixed password'**
  String get settingsUnattendedKindFixed;

  /// No description provided for @settingsUnattendedKindBackground.
  ///
  /// In en, this message translates to:
  /// **'run in the background'**
  String get settingsUnattendedKindBackground;

  /// No description provided for @settingsUnattendedKindPermissions.
  ///
  /// In en, this message translates to:
  /// **'system permissions'**
  String get settingsUnattendedKindPermissions;

  /// No description provided for @settingsUnattendedKindApproval.
  ///
  /// In en, this message translates to:
  /// **'accept mode'**
  String get settingsUnattendedKindApproval;

  /// No description provided for @settingsUnattendedFixedTitle.
  ///
  /// In en, this message translates to:
  /// **'Fixed password'**
  String get settingsUnattendedFixedTitle;

  /// No description provided for @settingsUnattendedFixedMet.
  ///
  /// In en, this message translates to:
  /// **'Set.'**
  String get settingsUnattendedFixedMet;

  /// No description provided for @settingsUnattendedFixedMissing.
  ///
  /// In en, this message translates to:
  /// **'Not set yet. A fixed password lets you connect without anyone at the computer.'**
  String get settingsUnattendedFixedMissing;

  /// No description provided for @settingsUnattendedFixedAction.
  ///
  /// In en, this message translates to:
  /// **'Set password…'**
  String get settingsUnattendedFixedAction;

  /// No description provided for @settingsUnattendedBackgroundMet.
  ///
  /// In en, this message translates to:
  /// **'Running in the background; the computer can be reached with this window closed.'**
  String get settingsUnattendedBackgroundMet;

  /// No description provided for @settingsUnattendedBackgroundMissing.
  ///
  /// In en, this message translates to:
  /// **'Not turned on. Once this window is closed, the computer can’t be reached.'**
  String get settingsUnattendedBackgroundMissing;

  /// No description provided for @settingsUnattendedBackgroundNeedsApproval.
  ///
  /// In en, this message translates to:
  /// **'One more step: in System Settings › General › Login Items & Extensions, turn on “{name}”, then come back and turn background running on again.'**
  String settingsUnattendedBackgroundNeedsApproval(String name);

  /// No description provided for @settingsUnattendedBackgroundNeedsServer.
  ///
  /// In en, this message translates to:
  /// **'Connect to a trusted server in Settings before turning on background running.'**
  String get settingsUnattendedBackgroundNeedsServer;

  /// Toast when turning on the background item failed; {detail} is what the system or the agent said.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn on background running: {detail}'**
  String settingsUnattendedBackgroundFailed(String detail);

  /// What the background item does, in the wizard row on a Mac while it is off. Same words as the background agent permission note.
  ///
  /// In en, this message translates to:
  /// **'Keeps this Mac reachable when the screen is locked or the {product} window is closed. Without it, nobody can connect then.'**
  String settingsUnattendedBackgroundMacMissing(String product);

  /// No description provided for @settingsUnattendedBackgroundMacMet.
  ///
  /// In en, this message translates to:
  /// **'On. This Mac stays reachable when the screen is locked or the {product} window is closed.'**
  String settingsUnattendedBackgroundMacMet(String product);

  /// No description provided for @settingsUnattendedBackgroundWorking.
  ///
  /// In en, this message translates to:
  /// **'Turning on background running…'**
  String get settingsUnattendedBackgroundWorking;

  /// No description provided for @settingsUnattendedBackgroundDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Background running is on'**
  String get settingsUnattendedBackgroundDoneTitle;

  /// No description provided for @settingsUnattendedBackgroundDoneBody.
  ///
  /// In en, this message translates to:
  /// **'People can still connect after the screen is locked or the {product} window is closed.'**
  String settingsUnattendedBackgroundDoneBody(String product);

  /// No description provided for @settingsUnattendedBackgroundDoneNext.
  ///
  /// In en, this message translates to:
  /// **'Next, turn on Screen Recording and Accessibility for the background agent.'**
  String get settingsUnattendedBackgroundDoneNext;

  /// No description provided for @settingsUnattendedBackgroundApprovalTitle.
  ///
  /// In en, this message translates to:
  /// **'One more step: allow it in System Settings'**
  String get settingsUnattendedBackgroundApprovalTitle;

  /// No description provided for @settingsUnattendedBackgroundApprovalLead.
  ///
  /// In en, this message translates to:
  /// **'macOS needs you to approve this yourself before {product} can run in the background.'**
  String settingsUnattendedBackgroundApprovalLead(String product);

  /// No description provided for @settingsUnattendedBackgroundApprovalStep1.
  ///
  /// In en, this message translates to:
  /// **'Choose “Open Login Items settings” below.'**
  String get settingsUnattendedBackgroundApprovalStep1;

  /// No description provided for @settingsUnattendedBackgroundApprovalStep2.
  ///
  /// In en, this message translates to:
  /// **'Under General › Login Items & Extensions, turn on “{name}”.'**
  String settingsUnattendedBackgroundApprovalStep2(String name);

  /// No description provided for @settingsUnattendedBackgroundApprovalStep3.
  ///
  /// In en, this message translates to:
  /// **'Come back here. It checks again by itself, or choose “I’ve allowed it, check again”.'**
  String get settingsUnattendedBackgroundApprovalStep3;

  /// No description provided for @settingsUnattendedBackgroundApprovalOpen.
  ///
  /// In en, this message translates to:
  /// **'Open Login Items settings'**
  String get settingsUnattendedBackgroundApprovalOpen;

  /// No description provided for @settingsUnattendedBackgroundApprovalRecheck.
  ///
  /// In en, this message translates to:
  /// **'I’ve allowed it, check again'**
  String get settingsUnattendedBackgroundApprovalRecheck;

  /// No description provided for @settingsUnattendedBackgroundApprovalStillWaiting.
  ///
  /// In en, this message translates to:
  /// **'Not allowed yet. Make sure the switch for “{name}” is on, then check again.'**
  String settingsUnattendedBackgroundApprovalStillWaiting(String name);

  /// No description provided for @settingsUnattendedBackgroundServerTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect to a trusted server first'**
  String get settingsUnattendedBackgroundServerTitle;

  /// No description provided for @settingsUnattendedBackgroundServerBody.
  ///
  /// In en, this message translates to:
  /// **'Background running needs the server you set up. In Settings, connect to the server and confirm you trust it, then come back and turn this on.'**
  String get settingsUnattendedBackgroundServerBody;

  /// No description provided for @settingsUnattendedBackgroundFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn on background running'**
  String get settingsUnattendedBackgroundFailedTitle;

  /// No description provided for @settingsUnattendedBackgroundFailedSystem.
  ///
  /// In en, this message translates to:
  /// **'macOS didn’t accept the request, so background running is still off. Try again. If it keeps failing, open the technical details and send us a screenshot.'**
  String get settingsUnattendedBackgroundFailedSystem;

  /// No description provided for @settingsUnattendedBackgroundFailedOther.
  ///
  /// In en, this message translates to:
  /// **'The background agent didn’t start, so background running is still off. Try again. If it keeps failing, open the technical details and send us a screenshot.'**
  String get settingsUnattendedBackgroundFailedOther;

  /// No description provided for @settingsUnattendedDetails.
  ///
  /// In en, this message translates to:
  /// **'Technical details'**
  String get settingsUnattendedDetails;

  /// No description provided for @settingsUnattendedBackgroundStopped.
  ///
  /// In en, this message translates to:
  /// **'The service is installed but not running. Start it in the system’s service manager.'**
  String get settingsUnattendedBackgroundStopped;

  /// No description provided for @settingsUnattendedBackgroundAction.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get settingsUnattendedBackgroundAction;

  /// No description provided for @settingsUnattendedPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'System permissions'**
  String get settingsUnattendedPermissionsTitle;

  /// No description provided for @settingsUnattendedPermissionsMet.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording and Accessibility are both allowed.'**
  String get settingsUnattendedPermissionsMet;

  /// No description provided for @settingsUnattendedPermissionsMissing.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording or Accessibility is missing. Without them the screen can’t be seen or controlled.'**
  String get settingsUnattendedPermissionsMissing;

  /// No description provided for @settingsUnattendedPermissionsAction.
  ///
  /// In en, this message translates to:
  /// **'Allow…'**
  String get settingsUnattendedPermissionsAction;

  /// No description provided for @settingsUnattendedApprovalTitle.
  ///
  /// In en, this message translates to:
  /// **'How to accept connections'**
  String get settingsUnattendedApprovalTitle;

  /// No description provided for @settingsUnattendedApprovalMet.
  ///
  /// In en, this message translates to:
  /// **'Nobody has to be there to click Allow.'**
  String get settingsUnattendedApprovalMet;

  /// No description provided for @settingsUnattendedApprovalMissing.
  ///
  /// In en, this message translates to:
  /// **'It is set to “Always ask me to confirm”, so nobody can get in while you are away.'**
  String get settingsUnattendedApprovalMissing;

  /// No description provided for @settingsUnattendedApprovalManaged.
  ///
  /// In en, this message translates to:
  /// **'Your administrator requires a confirmation every time. It can’t be changed here.'**
  String get settingsUnattendedApprovalManaged;

  /// No description provided for @settingsUnattendedApprovalAction.
  ///
  /// In en, this message translates to:
  /// **'Use recommended'**
  String get settingsUnattendedApprovalAction;

  /// No description provided for @settingsUnattendedSleepTitle.
  ///
  /// In en, this message translates to:
  /// **'A sleeping computer can’t be reached'**
  String get settingsUnattendedSleepTitle;

  /// No description provided for @settingsUnattendedSleepBody.
  ///
  /// In en, this message translates to:
  /// **'In your system settings, turn automatic sleep off or set it much longer. The switch below keeps the computer awake while someone is connected to it.'**
  String get settingsUnattendedSleepBody;

  /// Windows only. Title of the dialog that explains what installing the driver does, before Windows asks for administrator permission
  ///
  /// In en, this message translates to:
  /// **'Install the virtual display driver'**
  String get vddInstallTitle;

  /// No description provided for @vddInstallLead.
  ///
  /// In en, this message translates to:
  /// **'This is KubeDesk’s virtual display driver. It lets this computer have extra screens, which second screens use.'**
  String get vddInstallLead;

  /// No description provided for @vddInstallCertificate.
  ///
  /// In en, this message translates to:
  /// **'To install it, this computer creates a certificate that is only for this driver, and signs the driver with it. The private key is deleted right after, so the certificate can’t sign anything else.'**
  String get vddInstallCertificate;

  /// No description provided for @vddInstallTrust.
  ///
  /// In en, this message translates to:
  /// **'The public part of the certificate goes into the list of certificates this computer trusts, so that Windows accepts the driver.'**
  String get vddInstallTrust;

  /// No description provided for @vddInstallRemoval.
  ///
  /// In en, this message translates to:
  /// **'If you remove the driver in Settings, or uninstall KubeDesk, the driver and the certificate are deleted together.'**
  String get vddInstallRemoval;

  /// No description provided for @vddAdminNext.
  ///
  /// In en, this message translates to:
  /// **'Next, Windows asks for administrator permission.'**
  String get vddAdminNext;

  /// No description provided for @vddInstallAction.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get vddInstallAction;

  /// No description provided for @vddInstalling.
  ///
  /// In en, this message translates to:
  /// **'Installing the virtual display driver…'**
  String get vddInstalling;

  /// No description provided for @vddInstalled.
  ///
  /// In en, this message translates to:
  /// **'Virtual display driver installed'**
  String get vddInstalled;

  /// Windows only. Title of the confirmation before the driver is removed in Settings
  ///
  /// In en, this message translates to:
  /// **'Remove the virtual display driver?'**
  String get vddRemoveTitle;

  /// No description provided for @vddRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'The driver and the certificate made for it are deleted together. Until you install it again, second screens and virtual displays on this computer don’t work.'**
  String get vddRemoveBody;

  /// No description provided for @vddRemoveAction.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get vddRemoveAction;

  /// No description provided for @vddRemoving.
  ///
  /// In en, this message translates to:
  /// **'Removing the virtual display driver…'**
  String get vddRemoving;

  /// No description provided for @vddRemoved.
  ///
  /// In en, this message translates to:
  /// **'Virtual display driver removed'**
  String get vddRemoved;

  /// No description provided for @vddCertificateDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Windows didn’t accept the certificate'**
  String get vddCertificateDeniedTitle;

  /// No description provided for @vddCertificateDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'A policy of your company or organisation may not allow certificates to be added on this computer. Contact your administrator. The rest of KubeDesk is not affected.'**
  String get vddCertificateDeniedBody;

  /// No description provided for @vddInstallFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The driver wasn’t installed'**
  String get vddInstallFailedTitle;

  /// No description provided for @vddInstallFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Setup didn’t succeed. You can try again; if it keeps failing, the log file says what happened.'**
  String get vddInstallFailedBody;

  /// No description provided for @vddRemoveFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The driver wasn’t removed'**
  String get vddRemoveFailedTitle;

  /// No description provided for @vddRemoveFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Removal didn’t succeed. You can try again; if it keeps failing, the log file says what happened.'**
  String get vddRemoveFailedBody;

  /// No description provided for @vddBusyTitle.
  ///
  /// In en, this message translates to:
  /// **'Another driver task is running'**
  String get vddBusyTitle;

  /// No description provided for @vddBusyBody.
  ///
  /// In en, this message translates to:
  /// **'Wait for it to finish, then try again.'**
  String get vddBusyBody;

  /// No description provided for @vddUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'This copy of KubeDesk can’t manage the driver'**
  String get vddUnavailableTitle;

  /// No description provided for @vddUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'Install KubeDesk with its installer first. A portable copy doesn’t include the driver.'**
  String get vddUnavailableBody;

  /// No description provided for @vddUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get vddUnknownBody;

  /// No description provided for @vddLogFile.
  ///
  /// In en, this message translates to:
  /// **'Log file'**
  String get vddLogFile;

  /// No description provided for @vddLogCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy path'**
  String get vddLogCopy;

  /// No description provided for @vddLogCopied.
  ///
  /// In en, this message translates to:
  /// **'Path copied'**
  String get vddLogCopied;

  /// No description provided for @secondSupportInstallDriver.
  ///
  /// In en, this message translates to:
  /// **'Install driver'**
  String get secondSupportInstallDriver;

  /// No description provided for @secondSupportInstallingDriver.
  ///
  /// In en, this message translates to:
  /// **'Installing…'**
  String get secondSupportInstallingDriver;

  /// No description provided for @secondSupportNoDriverUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'This copy of KubeDesk has no driver to install. It may be a portable copy, or its installation is incomplete. Install KubeDesk with its installer first, then come back here.'**
  String get secondSupportNoDriverUnavailableBody;

  /// No description provided for @secondSessionToggleNoDriver.
  ///
  /// In en, this message translates to:
  /// **'This computer has no virtual display driver yet. Install it in Nearby devices › Second screen.'**
  String get secondSessionToggleNoDriver;

  /// Windows only. Row in Settings below the virtual displays switch: whether the driver is installed, with Install and Remove
  ///
  /// In en, this message translates to:
  /// **'Virtual display driver'**
  String get settingsVddTitle;

  /// No description provided for @settingsVddHint.
  ///
  /// In en, this message translates to:
  /// **'Second screens, and controllers that add a virtual display on this computer, need it.'**
  String get settingsVddHint;

  /// No description provided for @settingsVddHintUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This copy of KubeDesk has no driver to install. Install KubeDesk with its installer first.'**
  String get settingsVddHintUnavailable;

  /// No description provided for @settingsVddInstalled.
  ///
  /// In en, this message translates to:
  /// **'Installed'**
  String get settingsVddInstalled;

  /// No description provided for @settingsVddNotInstalled.
  ///
  /// In en, this message translates to:
  /// **'Not installed'**
  String get settingsVddNotInstalled;

  /// No description provided for @settingsVddUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available'**
  String get settingsVddUnavailable;

  /// No description provided for @settingsVddBusy.
  ///
  /// In en, this message translates to:
  /// **'Working…'**
  String get settingsVddBusy;

  /// No description provided for @voiceTooltip.
  ///
  /// In en, this message translates to:
  /// **'Voice call'**
  String get voiceTooltip;

  /// No description provided for @voiceTooltipHint.
  ///
  /// In en, this message translates to:
  /// **'Talk with the other side through your microphone. Separate from Remote audio.'**
  String get voiceTooltipHint;

  /// No description provided for @voiceStart.
  ///
  /// In en, this message translates to:
  /// **'Start a voice call'**
  String get voiceStart;

  /// No description provided for @voiceCalling.
  ///
  /// In en, this message translates to:
  /// **'Calling {name}…'**
  String voiceCalling(String name);

  /// No description provided for @voiceCallingHint.
  ///
  /// In en, this message translates to:
  /// **'Waiting for them to answer. You can keep working meanwhile.'**
  String get voiceCallingHint;

  /// No description provided for @voiceConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting the call…'**
  String get voiceConnecting;

  /// No description provided for @voiceInCall.
  ///
  /// In en, this message translates to:
  /// **'In a call'**
  String get voiceInCall;

  /// No description provided for @voiceInCallWith.
  ///
  /// In en, this message translates to:
  /// **'In a call with {name}'**
  String voiceInCallWith(String name);

  /// No description provided for @voiceBadge.
  ///
  /// In en, this message translates to:
  /// **'In call {time}'**
  String voiceBadge(String time);

  /// Between the parts of the badge that tells a call is on: how long it has lasted, and who is muted
  ///
  /// In en, this message translates to:
  /// **', '**
  String get voiceBadgeSeparator;

  /// No description provided for @voiceBadgeYouMuted.
  ///
  /// In en, this message translates to:
  /// **'you are muted'**
  String get voiceBadgeYouMuted;

  /// No description provided for @voiceBadgePeerMuted.
  ///
  /// In en, this message translates to:
  /// **'other side muted'**
  String get voiceBadgePeerMuted;

  /// No description provided for @voiceBadgeTip.
  ///
  /// In en, this message translates to:
  /// **'A voice call is on. Remote audio is a separate switch.'**
  String get voiceBadgeTip;

  /// No description provided for @voiceYouMuted.
  ///
  /// In en, this message translates to:
  /// **'Your microphone is muted. The other side cannot hear you.'**
  String get voiceYouMuted;

  /// No description provided for @voicePeerMuted.
  ///
  /// In en, this message translates to:
  /// **'The other side has muted their microphone.'**
  String get voicePeerMuted;

  /// No description provided for @voiceNoteYouMuted.
  ///
  /// In en, this message translates to:
  /// **'You are muted'**
  String get voiceNoteYouMuted;

  /// No description provided for @voiceNotePeerMuted.
  ///
  /// In en, this message translates to:
  /// **'The other side is muted'**
  String get voiceNotePeerMuted;

  /// No description provided for @voiceMute.
  ///
  /// In en, this message translates to:
  /// **'Mute microphone'**
  String get voiceMute;

  /// No description provided for @voiceUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute microphone'**
  String get voiceUnmute;

  /// No description provided for @voiceHangUp.
  ///
  /// In en, this message translates to:
  /// **'Hang up'**
  String get voiceHangUp;

  /// No description provided for @voiceCancelCall.
  ///
  /// In en, this message translates to:
  /// **'Cancel call'**
  String get voiceCancelCall;

  /// No description provided for @voiceAnswer.
  ///
  /// In en, this message translates to:
  /// **'Answer'**
  String get voiceAnswer;

  /// No description provided for @voiceDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get voiceDecline;

  /// No description provided for @voiceIncoming.
  ///
  /// In en, this message translates to:
  /// **'{name} is calling you'**
  String voiceIncoming(String name);

  /// No description provided for @voiceIncomingWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming voice call'**
  String get voiceIncomingWindowTitle;

  /// No description provided for @voiceIncomingHint.
  ///
  /// In en, this message translates to:
  /// **'If you answer, your microphone is on for the call. It stays separate from Remote audio.'**
  String get voiceIncomingHint;

  /// No description provided for @voiceIncomingCountdown.
  ///
  /// In en, this message translates to:
  /// **'Stops ringing in {seconds} s'**
  String voiceIncomingCountdown(int seconds);

  /// No description provided for @voiceEndPeerRejected.
  ///
  /// In en, this message translates to:
  /// **'The other side declined the call.'**
  String get voiceEndPeerRejected;

  /// No description provided for @voiceEndNoAnswer.
  ///
  /// In en, this message translates to:
  /// **'The other side did not answer.'**
  String get voiceEndNoAnswer;

  /// No description provided for @voiceEndMissed.
  ///
  /// In en, this message translates to:
  /// **'Missed call.'**
  String get voiceEndMissed;

  /// No description provided for @voiceEndPeerHungUp.
  ///
  /// In en, this message translates to:
  /// **'The other side hung up.'**
  String get voiceEndPeerHungUp;

  /// No description provided for @voiceEndBusy.
  ///
  /// In en, this message translates to:
  /// **'The other side is busy with another call. Try again later.'**
  String get voiceEndBusy;

  /// No description provided for @voiceEndPeerMic.
  ///
  /// In en, this message translates to:
  /// **'The other side has not allowed KubeDesk to use the microphone, so the call could not connect. Ask them to allow it in the system settings.'**
  String get voiceEndPeerMic;

  /// No description provided for @voiceEndRevoked.
  ///
  /// In en, this message translates to:
  /// **'Voice calls were turned off, so the call ended.'**
  String get voiceEndRevoked;

  /// No description provided for @voiceEndUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot take calls right now.'**
  String get voiceEndUnavailable;

  /// No description provided for @voiceEndMedia.
  ///
  /// In en, this message translates to:
  /// **'The audio device failed and the call ended. Check the microphone and speakers, then try again.'**
  String get voiceEndMedia;

  /// No description provided for @voiceEndMicDenied.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone, so the call could not start.'**
  String get voiceEndMicDenied;

  /// No description provided for @voiceErrPermission.
  ///
  /// In en, this message translates to:
  /// **'Voice calls are not allowed in this session.'**
  String get voiceErrPermission;

  /// No description provided for @voiceErrBusy.
  ///
  /// In en, this message translates to:
  /// **'A call is already in progress.'**
  String get voiceErrBusy;

  /// No description provided for @voiceErrUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The other computer cannot take calls right now.'**
  String get voiceErrUnavailable;

  /// No description provided for @voiceErrGeneric.
  ///
  /// In en, this message translates to:
  /// **'The call did not work. Try again.'**
  String get voiceErrGeneric;

  /// No description provided for @voiceMicExplainTitle.
  ///
  /// In en, this message translates to:
  /// **'Use your microphone for calls?'**
  String get voiceMicExplainTitle;

  /// No description provided for @voiceMicExplainBody.
  ///
  /// In en, this message translates to:
  /// **'A call lets the other side hear you, so KubeDesk needs your microphone while the call is on. Next, the system asks you to confirm.'**
  String get voiceMicExplainBody;

  /// No description provided for @voiceMicContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get voiceMicContinue;

  /// No description provided for @voiceMicNotNow.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get voiceMicNotNow;

  /// No description provided for @voiceMicDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Microphone access is off'**
  String get voiceMicDeniedTitle;

  /// No description provided for @voiceMicDeniedBodyMac.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone. Open System Settings > Privacy & Security > Microphone, turn KubeDesk on, then try again.'**
  String get voiceMicDeniedBodyMac;

  /// No description provided for @voiceMicDeniedBodyWindows.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone. Open Settings > Privacy & security > Microphone, allow apps to use it, then try again.'**
  String get voiceMicDeniedBodyWindows;

  /// No description provided for @voiceMicDeniedBodyOther.
  ///
  /// In en, this message translates to:
  /// **'KubeDesk is not allowed to use the microphone. Allow it in the system settings, then try again.'**
  String get voiceMicDeniedBodyOther;

  /// No description provided for @voiceMicOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get voiceMicOpenSettings;

  /// No description provided for @voiceMicSettingsFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the system settings. Open them yourself and allow the microphone for KubeDesk.'**
  String get voiceMicSettingsFailed;

  /// No description provided for @voiceGroupInProgress.
  ///
  /// In en, this message translates to:
  /// **'Voice in progress'**
  String get voiceGroupInProgress;

  /// No description provided for @voiceGroupCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupCount(int count);

  /// No description provided for @voiceGroupJoinTip.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person is} other{{count} people are}} in the voice call. Click to join'**
  String voiceGroupJoinTip(int count);

  /// No description provided for @voiceGroupLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave voice'**
  String get voiceGroupLeave;

  /// No description provided for @voiceGroupJoin.
  ///
  /// In en, this message translates to:
  /// **'Join voice'**
  String get voiceGroupJoin;

  /// No description provided for @voiceGroupPanelActive.
  ///
  /// In en, this message translates to:
  /// **'Voice call in progress, {count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupPanelActive(int count);

  /// No description provided for @voiceGroupPanelJoined.
  ///
  /// In en, this message translates to:
  /// **'You are in the voice call, {count, plural, =1{1 person} other{{count} people}}'**
  String voiceGroupPanelJoined(int count);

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

  /// No description provided for @voiceGroupRowLabel.
  ///
  /// In en, this message translates to:
  /// **'{label}, {state}'**
  String voiceGroupRowLabel(String label, String state);

  /// No description provided for @voiceGroupMutedByLocal.
  ///
  /// In en, this message translates to:
  /// **'This computer muted your microphone'**
  String get voiceGroupMutedByLocal;

  /// No description provided for @voiceGroupUnmute.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get voiceGroupUnmute;

  /// No description provided for @voiceGroupLocalOut.
  ///
  /// In en, this message translates to:
  /// **'This computer has not joined the voice call'**
  String get voiceGroupLocalOut;

  /// No description provided for @tabHome.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get tabHome;

  /// No description provided for @tabCloseOthers.
  ///
  /// In en, this message translates to:
  /// **'Close other tabs'**
  String get tabCloseOthers;

  /// No description provided for @tabMoveToNewWindow.
  ///
  /// In en, this message translates to:
  /// **'Move to new window'**
  String get tabMoveToNewWindow;

  /// No description provided for @tabCloseRight.
  ///
  /// In en, this message translates to:
  /// **'Close tabs to the right'**
  String get tabCloseRight;

  /// No description provided for @tabOpenAnother.
  ///
  /// In en, this message translates to:
  /// **'Open another connection'**
  String get tabOpenAnother;

  /// No description provided for @tabOpenAllDisplays.
  ///
  /// In en, this message translates to:
  /// **'Open all displays'**
  String get tabOpenAllDisplays;

  /// No description provided for @tabCopyDeviceId.
  ///
  /// In en, this message translates to:
  /// **'Copy device ID'**
  String get tabCopyDeviceId;

  /// No description provided for @tabPin.
  ///
  /// In en, this message translates to:
  /// **'Pin tab'**
  String get tabPin;

  /// No description provided for @tabUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin tab'**
  String get tabUnpin;

  /// No description provided for @tabPinned.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get tabPinned;

  /// No description provided for @tabWhyConnecting.
  ///
  /// In en, this message translates to:
  /// **'Available once the connection is made.'**
  String get tabWhyConnecting;

  /// No description provided for @tabWhyBusy.
  ///
  /// In en, this message translates to:
  /// **'Another connection is being made. Try again when it is done.'**
  String get tabWhyBusy;

  /// No description provided for @tabWhyEnded.
  ///
  /// In en, this message translates to:
  /// **'The connection has ended.'**
  String get tabWhyEnded;

  /// No description provided for @tabShowToolbar.
  ///
  /// In en, this message translates to:
  /// **'Show toolbar'**
  String get tabShowToolbar;

  /// No description provided for @tabRenameHint.
  ///
  /// In en, this message translates to:
  /// **'Tab name'**
  String get tabRenameHint;

  /// No description provided for @tabStateConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get tabStateConnecting;

  /// No description provided for @tabStateConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get tabStateConnected;

  /// No description provided for @tabStateClosed.
  ///
  /// In en, this message translates to:
  /// **'Ended'**
  String get tabStateClosed;

  /// No description provided for @dropMoveHere.
  ///
  /// In en, this message translates to:
  /// **'Move to this window'**
  String get dropMoveHere;

  /// No description provided for @dropNewWindow.
  ///
  /// In en, this message translates to:
  /// **'Release to open in a new window'**
  String get dropNewWindow;

  /// No description provided for @windowCloseTitle.
  ///
  /// In en, this message translates to:
  /// **'Close this window?'**
  String get windowCloseTitle;

  /// No description provided for @windowCloseBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 session is still open in this window. Closing it ends that session.} other{{count} sessions are still open in this window. Closing it ends them.}}'**
  String windowCloseBody(int count);

  /// No description provided for @windowCloseConfirm.
  ///
  /// In en, this message translates to:
  /// **'End sessions and close'**
  String get windowCloseConfirm;

  /// No description provided for @quitTitle.
  ///
  /// In en, this message translates to:
  /// **'Quit {product}?'**
  String quitTitle(String product);

  /// No description provided for @quitBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 session is still open. Quitting ends it.} other{{count} sessions are still open. Quitting ends them.}}'**
  String quitBody(int count);

  /// No description provided for @quitConfirm.
  ///
  /// In en, this message translates to:
  /// **'End sessions and quit'**
  String get quitConfirm;

  /// No description provided for @quitHostedBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Someone is controlling this computer. Quitting disconnects them.} other{{count} people are controlling this computer. Quitting disconnects them.}}'**
  String quitHostedBody(int count);

  /// No description provided for @newWindowUnsupported.
  ///
  /// In en, this message translates to:
  /// **'This system cannot open additional windows.'**
  String get newWindowUnsupported;

  /// No description provided for @windowFullscreenHint.
  ///
  /// In en, this message translates to:
  /// **'Press Esc twice to exit full screen'**
  String get windowFullscreenHint;

  /// No description provided for @windowFullscreenHintToolbar.
  ///
  /// In en, this message translates to:
  /// **'Press Esc twice, or use the toolbar button, to exit full screen'**
  String get windowFullscreenHintToolbar;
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
