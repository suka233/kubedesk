import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'sign_in_captcha.dart';

/// Length of the verification code.
const int kVerificationCodeLength = 6;

/// Why the image is on screen.
enum _CaptchaNotice {
  /// The server asked for it.
  needed,

  /// The answer that was sent did not match.
  wrong,
}

/// Opens the sign-in sheet; completes with true once the user is signed in,
/// after a short confirmation on [context] that also says how adding this phone to My devices
/// went. With [username], the name is filled in and the
/// cursor starts in the password box.
Future<bool> showSignInSheet(BuildContext context, {String? username}) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final user = await showKdSheet<AccountUser>(
    context,
    title: l.signInTitle,
    builder: (_) => SignInForm(username: username),
  );
  if (user == null) return false;
  // One toast: who signed in, and how adding this phone to My devices went.
  final account = accountServiceOrNull();
  announceClaimResult(
    messenger,
    l,
    account?.lastDeviceClaimResult,
    lead: l.signInDone(accountLabel(user)),
    retry: account == null ? null : () => unawaited(retryDeviceClaim(messenger, l, account)),
  );
  return true;
}

/// User name and password, then the verification code when the account asks
/// for one. Pops with the signed-in [AccountUser].
class SignInForm extends StatefulWidget {
  const SignInForm({super.key, this.username});

  /// A name to start with, for signing in again.
  final String? username;

  @override
  State<SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<SignInForm> {
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _code = TextEditingController();
  final FocusNode _passwordFocus = FocusNode();
  final FocusNode _codeFocus = FocusNode();
  final TextEditingController _answer = TextEditingController();
  final FocusNode _answerFocus = FocusNode();
  bool _obscure = true;

  /// Whether to add this phone to My devices; the same answer for every try of one sign-in.
  bool _claim = true;
  bool _codeStep = false;
  bool _busy = false;
  KdError? _error;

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

  String get _server => SettingsController.instance.value.serverAddress.trim();

  @override
  void initState() {
    super.initState();
    _username.text = widget.username ?? '';
    _username.addListener(_changed);
    _password.addListener(_changed);
    _answer.addListener(_changed);
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _code.dispose();
    _answer.dispose();
    _lockTimer?.cancel();
    _passwordFocus.dispose();
    _codeFocus.dispose();
    _answerFocus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _locked => _lockLeft > 0;

  /// With an image on screen, it has to be answered before anything is sent.
  bool get _captchaReady => !_captchaOn || (_captcha != null && _answer.text.trim().isNotEmpty);

  bool get _canSubmit =>
      !_busy &&
      !_locked &&
      _captchaReady &&
      _server.isNotEmpty &&
      _username.text.trim().isNotEmpty &&
      _password.text.isNotEmpty;

  bool get _codeComplete =>
      _code.text.length == kVerificationCodeLength && !_locked && _captchaReady;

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
      if (!_codeStep) {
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
    if (_busy || account == null) return;
    if (_codeStep ? !_codeComplete : !_canSubmit) return;
    final image = _captchaOn ? _captcha : null;
    setState(() {
      _busy = true;
      _error = null;
      _captchaNotice = null;
      _lockEnded = false;
    });
    try {
      final user = await account.signIn(
        username: _username.text.trim(),
        password: _password.text,
        totp: _codeStep ? _code.text : null,
        captchaId: image?.captchaId,
        captchaAnswer: image == null ? null : _answer.text.trim(),
        claimThisDevice: _claim,
      );
      if (mounted) Navigator.of(context).pop(user);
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
      if (!_codeStep && error.code == AccountErrorCode.totpRequired) {
        setState(() {
          _busy = false;
          _codeStep = true;
        });
        _codeFocus.requestFocus();
        // The image was used up by this request; the code needs a fresh one next to it.
        if (image != null) unawaited(_loadCaptcha());
        return;
      }
      setState(() {
        _busy = false;
        _error = error;
        if (_codeStep) _code.clear();
      });
      if (_codeStep) _codeFocus.requestFocus();
      // An answer is good for one try only, right or wrong.
      if (image != null) unawaited(_loadCaptcha());
    }
  }

  void _back() {
    setState(() {
      _codeStep = false;
      _error = null;
      _captchaNotice = null;
      _code.clear();
    });
    // Whatever image was on screen has been spent by now.
    if (_captchaOn) unawaited(_loadCaptcha());
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
        child: AnimatedSwitcher(
          duration: KdTokens.fast,
          switchInCurve: KdTokens.curve,
          child: _codeStep
              ? KeyedSubtree(key: const ValueKey('step-code'), child: _codeView(context))
              : KeyedSubtree(key: const ValueKey('step-password'), child: _passwordView(context)),
        ),
      ),
    );
  }

  Widget _passwordView(BuildContext context) {
    final l = context.l10n;
    final hasServer = _server.isNotEmpty;
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!hasServer)
            KdBanner(
              key: const ValueKey('sign-in-no-server'),
              tone: KdTone.warning,
              title: l.signInNoServerTitle,
              message: l.signInNoServerBody,
              icon: Icons.dns_outlined,
            )
          else ...[
            _ServerBox(address: _server),
            if (isPlainHttp(_server)) ...[
              const SizedBox(height: KdTokens.s12),
              KdBanner(
                key: const ValueKey('sign-in-http'),
                tone: KdTone.warning,
                title: l.signInHttpNotice,
                icon: Icons.lock_open_rounded,
              ),
            ],
            const SizedBox(height: KdTokens.s16),
            TextField(
              key: const ValueKey('sign-in-username'),
              controller: _username,
              enabled: !_busy,
              autofocus: _username.text.isEmpty,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.username],
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => _passwordFocus.requestFocus(),
              decoration: InputDecoration(
                labelText: l.signInUsername,
                prefixIcon: const Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: KdTokens.s12),
            TextField(
              key: const ValueKey('sign-in-password'),
              controller: _password,
              focusNode: _passwordFocus,
              autofocus: _username.text.isNotEmpty,
              enabled: !_busy,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => unawaited(_submit()),
              decoration: InputDecoration(
                labelText: l.signInPassword,
                prefixIcon: const Icon(Icons.lock_outline_rounded),
                suffixIcon: IconButton(
                  tooltip: _obscure ? l.actionShow : l.actionHide,
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                ),
              ),
            ),
            if (_captchaOn) ...[
              const SizedBox(height: KdTokens.s16),
              _captchaField(),
            ],
            const SizedBox(height: KdTokens.s8),
            _claimOption(context),
          ],
          _errorBanner(context),
          const SizedBox(height: KdTokens.s20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(l.actionCancel),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('sign-in-submit'),
                  onPressed: _canSubmit ? () => unawaited(_submit()) : null,
                  child: BusyLabel(busy: _busy, label: l.signInAction, busyLabel: l.signInBusy),
                ),
              ),
            ],
          ),
          if (hasServer) ...[const SizedBox(height: KdTokens.s16), _noAccountNote(context)],
        ],
      ),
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

  Widget _codeView(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: t.accentSoft,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Icon(Icons.verified_user_outlined, size: 22, color: t.accent),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(l.signInCodeTitle, style: text.titleMedium),
              ),
            ),
          ],
        ),
        const SizedBox(height: KdTokens.s12),
        Text(
          l.signInCodeBody(_username.text.trim()),
          style: text.bodyMedium!.copyWith(color: t.textSecondary),
        ),
        const SizedBox(height: KdTokens.s16),
        TextField(
          key: const ValueKey('sign-in-code'),
          controller: _code,
          focusNode: _codeFocus,
          enabled: !_busy,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          textAlign: TextAlign.center,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(kVerificationCodeLength),
          ],
          style: monoStyle(context, size: 28, weight: FontWeight.w600, letterSpacing: 10),
          autofillHints: const [AutofillHints.oneTimeCode],
          onChanged: (value) {
            setState(() => _error = null);
            // With an image to answer too, the sixth digit is not the last thing to fill in.
            if (value.length == kVerificationCodeLength && !_captchaOn) unawaited(_submit());
          },
          onSubmitted: (_) => unawaited(_submit()),
          decoration: InputDecoration(
            labelText: l.signInCodeLabel,
            hintText: '000000',
            hintStyle: monoStyle(
              context,
              size: 28,
              weight: FontWeight.w600,
              letterSpacing: 10,
              color: t.textTertiary.withValues(alpha: 0.5),
            ),
          ),
        ),
        if (_captchaOn) ...[
          const SizedBox(height: KdTokens.s16),
          _captchaField(),
        ],
        _errorBanner(context),
        const SizedBox(height: KdTokens.s20),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('sign-in-back'),
                onPressed: _busy ? null : _back,
                child: Text(l.actionBack),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: FilledButton(
                key: const ValueKey('sign-in-verify'),
                onPressed: !_busy && _codeComplete ? () => unawaited(_submit()) : null,
                child: BusyLabel(busy: _busy, label: l.signInVerify, busyLabel: l.signInVerifying),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The tick box that adds this phone to My devices; on unless the user turns it off.
  Widget _claimOption(BuildContext context) {
    final l = context.l10n;
    return CheckboxListTile(
      key: const ValueKey('sign-in-claim'),
      value: _claim,
      onChanged: _busy ? null : (value) => setState(() => _claim = value ?? true),
      title: Text(l.deviceClaimAction, style: Theme.of(context).textTheme.bodyMedium),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      dense: true,
    );
  }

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

  Widget _errorBanner(BuildContext context) {
    final l = context.l10n;
    final notices = <Widget>[
      if (_captchaNotice case final notice?)
        KdBanner(
          key: const ValueKey('sign-in-captcha-notice'),
          tone: notice == _CaptchaNotice.wrong ? KdTone.danger : KdTone.warning,
          title: notice == _CaptchaNotice.wrong
              ? l.signInCaptchaWrongTitle
              : l.signInCaptchaNeededTitle,
          message: notice == _CaptchaNotice.wrong
              ? l.signInCaptchaWrongBody
              : l.signInCaptchaNeededBody,
          icon: Icons.shield_outlined,
        ),
      if (_error case final error?)
        Semantics(
          liveRegion: true,
          child: KdBanner(
            key: const ValueKey('sign-in-error'),
            tone: KdTone.danger,
            title: l.signInErrorTitle,
            message: signInErrorText(l, error, codeStep: _codeStep),
          ),
        ),
      if (_locked)
        // The seconds change every moment, so a screen reader gets one steady sentence instead.
        Semantics(
          container: true,
          label: '${l.signInLockedTitle}. ${l.signInLockedStatus}',
          child: ExcludeSemantics(
            child: KdBanner(
              key: const ValueKey('sign-in-locked'),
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
}

/// The address the user signs in to, read-only: it comes from the settings.
class _ServerBox extends StatelessWidget {
  const _ServerBox({required this.address});

  final String address;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s12),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        children: [
          Icon(Icons.dns_outlined, size: 20, color: t.textTertiary),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.signInServerLabel, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                const SizedBox(height: 2),
                Text(
                  address,
                  key: const ValueKey('sign-in-server'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Button label that shows a small spinner while the work runs.
class BusyLabel extends StatelessWidget {
  const BusyLabel({super.key, required this.busy, required this.label, required this.busyLabel});

  final bool busy;
  final String label;
  final String busyLabel;

  @override
  Widget build(BuildContext context) {
    if (!busy) return Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: DefaultTextStyle.of(context).style.color,
          ),
        ),
        const SizedBox(width: KdTokens.s8),
        Flexible(child: Text(busyLabel, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    );
  }
}
