import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../home/home_navigation.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'sign_in_captcha.dart';

/// Opens the sign-in dialog; completes with true once the user is signed in. With [username],
/// the name is filled in and the cursor starts in the password box. Unless [announce] is false, a
/// toast says how adding this computer to My devices went (when there is something to say); a
/// caller that shows its own sign-in toast passes false and calls [announceDeviceClaim] itself.
Future<bool> showSignInDialog(
  BuildContext context, {
  String? username,
  bool announce = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => SignInDialog(username: username),
  );
  if (announce && result == true && context.mounted) announceDeviceClaim(context);
  // A dialog closed while its request was still running can end up signed in.
  return result == true || accountServiceOrNull()?.currentUser != null;
}

/// Length of the verification code.
const int _kCodeLength = 6;

enum _Step { credentials, code }

/// Why the image is on screen.
enum _CaptchaNotice {
  /// The server asked for it.
  needed,

  /// The answer that was sent did not match.
  wrong,
}

/// User name and password, then the verification code when the account needs
/// one. The server address comes from the settings.
class SignInDialog extends StatefulWidget {
  const SignInDialog({super.key, this.username});

  /// A name to start with, for signing in again.
  final String? username;

  @override
  State<SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<SignInDialog> {
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _code = TextEditingController();
  final FocusNode _usernameFocus = FocusNode();
  final FocusNode _passwordFocus = FocusNode();
  final FocusNode _codeFocus = FocusNode();
  final TextEditingController _answer = TextEditingController();
  final FocusNode _answerFocus = FocusNode();

  _Step _step = _Step.credentials;
  bool _busy = false;
  bool _obscure = true;
  KdError? _error;

  // Whether signing in also adds this computer to My devices; every try uses the same choice.
  bool _claim = true;

  // A computer that others cannot control has nothing to add to My devices.
  final bool _canClaim = KubeDeskClient.instance.hostSupport.canHost;

  // After several failed attempts the server wants an image answered with every try.
  bool _captchaOn = false;
  AccountCaptcha? _captcha;
  bool _captchaLoading = false;
  bool _captchaFailed = false;
  int _captchaRound = 0;
  _CaptchaNotice? _captchaNotice;

  // While the server refuses to look at passwords: seconds left, counted down here.
  Timer? _lockTimer;
  int _lockLeft = 0;
  bool _lockEnded = false;

  String get _address => SettingsController.instance.value.serverAddress.trim();
  bool get _hasServer => _address.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _username.text = widget.username ?? '';
    for (final controller in [_username, _password, _answer]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _code.dispose();
    _answer.dispose();
    _lockTimer?.cancel();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    _codeFocus.dispose();
    _answerFocus.dispose();
    super.dispose();
  }

  bool get _locked => _lockLeft > 0;

  /// With an image on screen, it has to be answered before anything is sent.
  bool get _captchaReady => !_captchaOn || (_captcha != null && _answer.text.trim().isNotEmpty);

  bool get _canSubmit {
    if (_busy || !_hasServer || _locked || !_captchaReady) return false;
    return switch (_step) {
      _Step.credentials => _username.text.trim().isNotEmpty && _password.text.isNotEmpty,
      _Step.code => _code.text.length == _kCodeLength,
    };
  }

  /// Gets a new image and empties the answer; only the latest request is allowed to land.
  Future<void> _loadCaptcha() async {
    final account = accountServiceOrNull();
    if (account == null) return;
    final round = ++_captchaRound;
    setState(() {
      _captchaOn = true;
      _captcha = null;
      _captchaLoading = true;
      _captchaFailed = false;
      _answer.clear();
    });
    try {
      final next = await account.loginCaptcha();
      if (!mounted || round != _captchaRound) return;
      setState(() {
        _captcha = next;
        _captchaLoading = false;
      });
      if (_step == _Step.credentials) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _answerFocus.requestFocus();
        });
      }
    } on Object {
      if (!mounted || round != _captchaRound) return;
      setState(() {
        _captchaLoading = false;
        _captchaFailed = true;
      });
    }
  }

  void _startLock(int seconds) {
    _lockTimer?.cancel();
    setState(() {
      _busy = false;
      _lockLeft = seconds < 1 ? 1 : seconds;
      _lockEnded = false;
      _error = null;
    });
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _lockLeft -= 1;
        if (_lockLeft <= 0) {
          _lockLeft = 0;
          _lockEnded = true;
          timer.cancel();
        }
      });
    });
  }

  Future<void> _submit() async {
    final account = accountServiceOrNull();
    if (account == null || !_canSubmit) return;
    final verifying = _step == _Step.code;
    final image = _captchaOn ? _captcha : null;
    setState(() {
      _busy = true;
      _error = null;
      _captchaNotice = null;
      _lockEnded = false;
    });
    try {
      await account.signIn(
        username: _username.text.trim(),
        password: _password.text,
        totp: verifying ? _code.text : null,
        captchaId: image?.captchaId,
        captchaAnswer: image == null ? null : _answer.text.trim(),
        claimThisDevice: _claim && _canClaim,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (!mounted) return;
      final error = e is KdError ? e : KdError('unknown', '$e');
      if (error.code == KdErrorCode.loginLocked) {
        // The wait does not use up the image, so the one on screen stays.
        _startLock(error.retryAfter ?? 60);
        return;
      }
      if (error.code == KdErrorCode.captchaRequired) {
        // Either nothing was answered yet, or the answer was wrong or too late.
        setState(() {
          _busy = false;
          _captchaNotice = image == null ? _CaptchaNotice.needed : _CaptchaNotice.wrong;
        });
        await _loadCaptcha();
        return;
      }
      if (!verifying && error.code == AccountErrorCode.totpRequired) {
        setState(() {
          _busy = false;
          _step = _Step.code;
          _code.clear();
        });
        // The image was used up by this request; the code needs a fresh one next to it.
        if (image != null) unawaited(_loadCaptcha());
        return;
      }
      setState(() {
        _busy = false;
        _error = error;
      });
      if (error.code == AccountErrorCode.invalidCredentials) {
        if (verifying) {
          _code.clear();
          _codeFocus.requestFocus();
        } else {
          _password.clear();
          _passwordFocus.requestFocus();
        }
      }
      // An answer is good for one try only, right or wrong.
      if (image != null) unawaited(_loadCaptcha());
    }
  }

  void _back() {
    setState(() {
      _step = _Step.credentials;
      _error = null;
      _captchaNotice = null;
      _code.clear();
    });
    // Whatever image was on screen has been spent by now.
    if (_captchaOn) unawaited(_loadCaptcha());
  }

  void _openSettings() {
    HomeNavigation.openSettings();
    Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final verifying = _step == _Step.code;
    final label = verifying
        ? (_busy ? l.signInCodeBusy : l.signInCodeVerify)
        : (_busy ? l.signInBusy : l.signInAction);
    return KdDialog(
      title: verifying ? l.signInCodeTitle : l.signInTitle,
      icon: verifying ? Icons.shield_outlined : Icons.person_outline_rounded,
      maxWidth: 440,
      actions: [
        if (verifying)
          TextButton(onPressed: _busy ? null : _back, child: Text(l.actionBack))
        else
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.actionCancel),
          ),
        FilledButton(
          onPressed: _canSubmit ? () => unawaited(_submit()) : null,
          child: BusyLabel(busy: _busy, label: label),
        ),
      ],
      child: AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          switchOutCurve: KdTokens.curve,
          child: KeyedSubtree(
            key: ValueKey(_step),
            child: verifying ? _buildCode(context) : _buildCredentials(context),
          ),
        ),
      ),
    );
  }

  Widget _buildCredentials(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_hasServer)
          KdBanner(
            tone: KdTone.warning,
            title: l.signInNoServerTitle,
            message: l.signInNoServerBody,
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, KdTokens.compactControlHeight),
                ),
                onPressed: _openSettings,
                child: Text(l.signInOpenSettings),
              ),
            ],
          )
        else ...[
          _ServerRow(address: _address),
          const SizedBox(height: KdTokens.s4),
          Text(l.signInServerNote, style: text.bodySmall!.copyWith(color: t.textTertiary)),
          if (isPlainHttp(_address)) ...[
            const SizedBox(height: KdTokens.s16),
            KdBanner(
              tone: KdTone.warning,
              title: l.signInHttpTitle,
              message: l.signInHttpBody,
              icon: Icons.lock_open_rounded,
            ),
          ],
          const SizedBox(height: KdTokens.s20),
          TextField(
            key: const ValueKey('sign-in-username'),
            controller: _username,
            focusNode: _usernameFocus,
            autofocus: _username.text.isEmpty,
            readOnly: _busy,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => _clearError(),
            onSubmitted: (_) => _passwordFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: l.signInUsername,
              prefixIcon: Icon(Icons.person_outline_rounded, size: 18, color: t.textTertiary),
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            key: const ValueKey('sign-in-password'),
            controller: _password,
            focusNode: _passwordFocus,
            autofocus: _username.text.isNotEmpty,
            readOnly: _busy,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => _clearError(),
            onSubmitted: (_) => unawaited(_submit()),
            decoration: InputDecoration(
              labelText: l.signInPassword,
              prefixIcon: Icon(Icons.lock_outline_rounded, size: 18, color: t.textTertiary),
              suffixIcon: IconButton(
                tooltip: _obscure ? l.actionShow : l.actionHide,
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(
                  _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                  size: 20,
                ),
              ),
            ),
          ),
          if (_captchaOn) ...[
            const SizedBox(height: KdTokens.s16),
            _captchaField(),
          ],
          if (_canClaim) ...[
            const SizedBox(height: KdTokens.s8),
            _claimOption(context),
          ],
        ],
        _errorBanner(context),
        if (_hasServer) ...[const SizedBox(height: KdTokens.s16), _noAccountNote(context)],
      ],
    );
  }

  /// Under the form: there is no sign-up here, and signing in is not needed to connect.
  Widget _noAccountNote(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(Icons.info_outline_rounded, size: 16, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            context.l10n.signInNoAccountNote,
            key: const ValueKey('sign-in-no-account-note'),
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }

  /// The choice to add this computer to My devices; on unless the user turns it off.
  Widget _claimOption(BuildContext context) => CheckboxListTile(
    key: const ValueKey('sign-in-claim'),
    value: _claim,
    onChanged: _busy ? null : (value) => setState(() => _claim = value ?? true),
    title: Text(context.l10n.deviceClaimAction),
    controlAffinity: ListTileControlAffinity.leading,
    contentPadding: EdgeInsets.zero,
    dense: true,
    visualDensity: VisualDensity.compact,
  );

  Widget _captchaField() => SignInCaptchaField(
    controller: _answer,
    focusNode: _answerFocus,
    captcha: _captcha,
    loading: _captchaLoading,
    failed: _captchaFailed,
    enabled: !_busy,
    onRefresh: () => unawaited(_loadCaptcha()),
    onSubmitted: () => unawaited(_submit()),
  );

  Widget _buildCode(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final user = _username.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l.signInCodeBody(user), style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        const SizedBox(height: KdTokens.s20),
        TextField(
          key: const ValueKey('sign-in-code'),
          controller: _code,
          focusNode: _codeFocus,
          autofocus: true,
          readOnly: _busy,
          maxLength: _kCodeLength,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          textAlign: TextAlign.center,
          autocorrect: false,
          enableSuggestions: false,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: monoStyle(context, size: 26, weight: FontWeight.w600, letterSpacing: 10),
          onChanged: (value) {
            _clearError();
            setState(() {});
            // With an image to answer too, the sixth digit is not the last thing to fill in.
            if (value.length == _kCodeLength && !_captchaOn) unawaited(_submit());
          },
          onSubmitted: (_) => unawaited(_submit()),
          decoration: InputDecoration(
            labelText: l.signInCodeLabel,
            counterText: '',
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          ),
        ),
        if (_captchaOn) ...[
          const SizedBox(height: KdTokens.s16),
          _captchaField(),
        ],
        _errorBanner(context),
      ],
    );
  }

  /// Editing a field takes the last error away.
  void _clearError() {
    if (_error != null && !_busy) setState(() => _error = null);
  }

  Widget _errorBanner(BuildContext context) {
    final l = context.l10n;
    final notices = <Widget>[
      if (_captchaNotice case final notice?)
        KdBanner(
          tone: notice == _CaptchaNotice.wrong ? KdTone.danger : KdTone.warning,
          title: notice == _CaptchaNotice.wrong
              ? l.signInCaptchaWrongTitle
              : l.signInCaptchaNeededTitle,
          message: notice == _CaptchaNotice.wrong
              ? l.signInCaptchaWrongBody
              : l.signInCaptchaNeededBody,
          icon: Icons.shield_outlined,
        ),
      if (_error case final error?) _signInErrorBanner(context, error),
      if (_locked)
        // The seconds change every moment, so a screen reader gets one steady sentence instead.
        Semantics(
          container: true,
          label: '${l.signInLockedTitle}. ${l.signInLockedStatus}',
          child: ExcludeSemantics(
            child: KdBanner(
              tone: KdTone.warning,
              title: l.signInLockedTitle,
              message: l.signInLockedBody(waitLabel(l, _lockLeft)),
              icon: Icons.lock_clock_rounded,
            ),
          ),
        )
      else if (_lockEnded)
        Semantics(
          liveRegion: true,
          child: Text(
            l.signInLockEnded,
            key: const ValueKey('sign-in-lock-ended'),
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.textTertiary),
          ),
        ),
    ];
    if (notices.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < notices.length; i++) ...[
            if (i > 0) const SizedBox(height: KdTokens.s8),
            notices[i],
          ],
        ],
      ),
    );
  }

  Widget _signInErrorBanner(BuildContext context, KdError error) {
    final l = context.l10n;
    final verifying = _step == _Step.code;
    final KdBanner banner = switch (error.code) {
      AccountErrorCode.invalidCredentials => KdBanner(
        tone: KdTone.danger,
        title: verifying ? l.signInErrorCodeTitle : l.signInErrorCredentialsTitle,
        message: verifying ? l.signInErrorCodeBody : l.signInErrorCredentialsBody,
      ),
      KdErrorCode.network => KdBanner(
        tone: KdTone.warning,
        title: l.signInErrorNetworkTitle,
        message: l.signInErrorNetworkBody,
        icon: Icons.wifi_off_rounded,
      ),
      AccountErrorCode.insecureTransport => KdBanner(
        tone: KdTone.danger,
        title: l.signInErrorInsecureTitle,
        message: l.signInErrorInsecureBody,
        icon: Icons.lock_open_rounded,
        actions: [
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(64, KdTokens.compactControlHeight),
            ),
            onPressed: _openSettings,
            child: Text(l.signInChangeServer),
          ),
        ],
      ),
      AccountErrorCode.forbidden => KdBanner(
        tone: KdTone.danger,
        title: l.signInErrorForbiddenTitle,
        message: l.signInErrorForbiddenBody,
        icon: Icons.block_rounded,
      ),
      _ => KdBanner(
        tone: KdTone.danger,
        title: l.signInErrorUnknownTitle,
        message: l.signInErrorUnknownBody(error.code),
      ),
    };
    return Semantics(liveRegion: true, container: true, child: banner);
  }
}

/// The server the account belongs to, read only.
class _ServerRow extends StatelessWidget {
  const _ServerRow({required this.address});

  final String address;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        children: [
          Icon(Icons.dns_outlined, size: 18, color: t.textTertiary),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.signInServerLabel,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
                SelectableText(
                  address,
                  maxLines: 1,
                  key: const ValueKey('sign-in-server'),
                  style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class BusyLabel extends StatelessWidget {
  const BusyLabel({super.key, required this.busy, required this.label});

  final bool busy;
  final String label;

  @override
  Widget build(BuildContext context) {
    if (!busy) return Text(label);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: context.kd.onAccent),
        ),
        const SizedBox(width: KdTokens.s8),
        Text(label),
      ],
    );
  }
}
