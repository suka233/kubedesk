import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../account/account_support.dart';
import 'cast_texts.dart';
import 'second_screen_hub.dart';
import 'second_screen_texts.dart';

/// Opens the dialog that makes the device [target] a second screen of this computer: on which
/// side of the main screen it sits, the cast code, and then the progress of connecting.
Future<void> showUseAsSecondScreenDialog(
  BuildContext context, {
  required CastTarget target,
  SecondScreenHub? hub,
}) {
  final shared = hub ?? SecondScreenHub.current;
  return showDialog<void>(
    context: context,
    builder: (_) => UseAsSecondScreenDialog(hub: shared, target: target),
  );
}

/// Opens the dialog that makes this computer the second screen of another computer.
Future<void> showBecomeSecondScreenDialog(BuildContext context, {SecondScreenHub? hub}) {
  final shared = hub ?? SecondScreenHub.current;
  return showDialog<void>(
    context: context,
    builder: (_) => BecomeSecondScreenDialog(hub: shared),
  );
}

/// [ended] is where the dialog that made a second screen goes when that screen ends while the
/// dialog is still open.
enum _Step { form, working, live, ended, failed }

/// A round icon with a title and a sentence, centred: what the dialogs say while they work, when
/// it worked and when it did not.
class _Status extends StatelessWidget {
  const _Status({
    required this.icon,
    required this.tone,
    required this.title,
    this.body,
    this.progress,
    this.sas,
    this.sasHint,
  });

  final IconData icon;
  final KdTone tone;
  final String title;
  final String? body;
  final KdTone? progress;

  /// The security code to compare with the other device, and what to do with it.
  final String? sas;
  final String? sasHint;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: tone.background(t), shape: BoxShape.circle),
              child: Icon(icon, size: 28, color: tone.foreground(t)),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: text.titleMedium!.copyWith(color: t.textPrimary),
            ),
            if (body != null) ...[
              const SizedBox(height: KdTokens.s8),
              Text(
                body!,
                textAlign: TextAlign.center,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ],
            if (sas != null) ...[
              const SizedBox(height: KdTokens.s16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: KdSafetyCode(
                  code: sas!,
                  title: context.l10n.nearbySasTitle,
                  hint: sasHint,
                ),
              ),
            ],
            if (progress != null) ...[
              const SizedBox(height: KdTokens.s20),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: KdProgressBar(value: null, tone: progress!, height: 4),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The picker of the side, with what it means under it.
class _SideBlock extends StatelessWidget {
  const _SideBlock({
    required this.prompt,
    required this.value,
    required this.onChanged,
    required this.enabled,
  });

  final String prompt;
  final KdSide value;
  final ValueChanged<KdSide> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(prompt.toUpperCase()),
        Center(
          child: KdSidePicker(
            value: value,
            onChanged: onChanged,
            enabled: enabled,
            labels: sideLabels(l),
            centerLabel: l.secondSideMain,
            width: 264,
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        Text(
          l.secondSideHint,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// This computer hosts: another device becomes its second screen.

class UseAsSecondScreenDialog extends StatefulWidget {
  const UseAsSecondScreenDialog({super.key, required this.hub, required this.target});

  final SecondScreenHub hub;
  final CastTarget target;

  @override
  State<UseAsSecondScreenDialog> createState() => _UseAsSecondScreenDialogState();
}

class _UseAsSecondScreenDialogState extends State<UseAsSecondScreenDialog> {
  final TextEditingController _code = TextEditingController();
  final FocusNode _codeFocus = FocusNode();
  KdSide _side = KdSide.right;
  bool _sideChosen = false;
  bool _useCode = false;
  bool _codeInvalid = false;

  _Step _step = _Step.form;
  SecondScreenPhase _phase = SecondScreenPhase.connecting;

  /// The security code to compare with the other device while it is asked to allow.
  String? _sas;
  Object? _error;
  ClientAttempt<SecondScreenSession>? _attempt;
  SecondScreenSession? _session;
  StreamSubscription<SecondScreenPhase>? _sessionPhase;
  Set<String> _before = const {};

  SecondScreenApi get _api => widget.hub.api;
  CastTarget get _target => widget.target;
  bool get _codeShown => !_target.trusted || _useCode;

  @override
  void initState() {
    super.initState();
    final fingerprint = _target.fingerprint;
    if (fingerprint != null) unawaited(_loadSavedSide(fingerprint));
  }

  /// The side it had last time, unless the person has chosen one since.
  Future<void> _loadSavedSide(String fingerprint) async {
    try {
      final saved = await _api.preferredSide(fingerprint);
      if (mounted && !_sideChosen) setState(() => _side = kdSideOf(saved));
    } on Object {
      // The default side stays.
    }
  }

  @override
  void dispose() {
    final attempt = _attempt;
    // Leaving while the other device has not answered is giving up on it.
    if (attempt != null && _step == _Step.working) {
      unawaited(attempt.cancel().catchError((Object _) {}));
    }
    widget.hub.removeListener(_onHub);
    unawaited(_sessionPhase?.cancel());
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (_step != _Step.form) return;
    final code = _code.text.trim();
    if (_codeShown && code.isNotEmpty && code.length != 6) {
      setState(() => _codeInvalid = true);
      return;
    }
    _before = {for (final s in widget.hub.sessions) s.id};
    setState(() {
      _step = _Step.working;
      _phase = SecondScreenPhase.connecting;
      _sas = null;
      _error = null;
      _codeInvalid = false;
    });
    widget.hub.addListener(_onHub);
    final attempt = _api.useAsSecondScreen(
      _target,
      side: secondSideOf(_side),
      code: _codeShown && code.isNotEmpty ? code : null,
    );
    _attempt = attempt;
    try {
      final session = await attempt.result;
      if (!mounted || !identical(_attempt, attempt)) return;
      _session = session;
      setState(() => _step = _Step.live);
      // The phase stream starts with where the session is now, so a session that already ended
      // by the time its start was answered is seen as well.
      _sessionPhase = session.phase.listen(_onSessionPhase);
    } on Object catch (error) {
      if (!mounted || !identical(_attempt, attempt)) return;
      if (error is KdError && error.code == KdErrorCode.cancelled) {
        setState(() => _step = _Step.form);
        return;
      }
      setState(() {
        _error = error;
        _step = _Step.failed;
      });
    } finally {
      widget.hub.removeListener(_onHub);
    }
  }

  void _onHub() {
    if (!mounted || _step != _Step.working) return;
    final mine = widget.hub.sessions
        .where((s) => !_before.contains(s.id) && s.peerId == _target.id)
        .firstOrNull;
    if (mine == null) return;
    final phase = widget.hub.phaseOf(mine);
    final sas = phase == SecondScreenPhase.waitingApproval ? mine.sas : null;
    if (phase == SecondScreenPhase.ended || (phase == _phase && sas == _sas)) return;
    setState(() {
      _phase = phase;
      _sas = sas;
    });
  }

  /// The second screen this dialog made is over, for whatever reason: the dialog says so rather
  /// than go on telling it is live.
  void _onSessionPhase(SecondScreenPhase phase) {
    if (!mounted || phase != SecondScreenPhase.ended || _step != _Step.live) return;
    setState(() => _step = _Step.ended);
  }

  Future<void> _giveUp() async {
    final attempt = _attempt;
    _attempt = null;
    setState(() => _step = _Step.form);
    if (attempt != null) await attempt.cancel().catchError((Object _) {});
  }

  void _typeCodeAgain() {
    setState(() {
      _step = _Step.form;
      _useCode = true;
      _code.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _codeFocus.requestFocus();
    });
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final name = _target.name;
    final (actions, body) = switch (_step) {
      _Step.form => (
        <Widget>[
          TextButton(onPressed: _close, child: Text(l.actionCancel)),
          FilledButton(
            key: const ValueKey('second-use-start'),
            onPressed: () => unawaited(_start()),
            child: Text(l.secondUseStart),
          ),
        ],
        _form(context),
      ),
      _Step.working => (
        <Widget>[TextButton(onPressed: _giveUp, child: Text(l.actionCancel))],
        _Status(
          icon: _phase == SecondScreenPhase.waitingApproval
              ? Icons.hourglass_top_rounded
              : Icons.add_to_queue_rounded,
          tone: _phase == SecondScreenPhase.waitingApproval ? KdTone.warning : KdTone.accent,
          title: _phase == SecondScreenPhase.waitingApproval
              ? l.secondUseWaiting(name)
              : l.secondUseConnecting(name),
          body: _phase == SecondScreenPhase.waitingApproval ? l.castPhaseWaitingBody : null,
          progress: _phase == SecondScreenPhase.waitingApproval ? KdTone.warning : KdTone.accent,
          sas: _phase == SecondScreenPhase.waitingApproval ? _sas : null,
          sasHint: l.nearbySasSenderHint(name),
        ),
      ),
      _Step.live => (
        <Widget>[
          TextButton(
            key: const ValueKey('second-live-stop'),
            style: TextButton.styleFrom(foregroundColor: context.kd.danger),
            onPressed: () {
              // Stopping it is the person's own doing: the dialog is leaving, not reporting an end.
              unawaited(_sessionPhase?.cancel());
              _sessionPhase = null;
              final session = _session;
              if (session != null) unawaited(session.stop().catchError((Object _) {}));
              _close();
            },
            child: Text(l.secondStop),
          ),
          FilledButton(
            key: const ValueKey('second-live-done'),
            autofocus: true,
            onPressed: _close,
            child: Text(l.actionDone),
          ),
        ],
        _Status(
          icon: Icons.cast_connected_rounded,
          tone: KdTone.success,
          title: l.secondUseLive(name),
          body: l.secondUseLiveBody,
        ),
      ),
      // The card behind the dialog tells how it ended too, and the hub has the reason once it
      // has the final snapshot, which can be a moment after the phase.
      _Step.ended => (
        <Widget>[TextButton(autofocus: true, onPressed: _close, child: Text(l.actionClose))],
        ListenableBuilder(
          listenable: widget.hub,
          builder: (context, _) => _Status(
            icon: Icons.add_to_queue_rounded,
            tone: KdTone.neutral,
            title: l.secondViewerEnded,
            body: secondEndedText(l, widget.hub.lastEnd?.reason),
          ),
        ),
      ),
      _Step.failed => (_failureActions(context), _failure(context)),
    };
    return KdDialog(
      title: l.secondUseDialogTitle(name),
      icon: Icons.add_to_queue_rounded,
      maxWidth: 560,
      actions: actions,
      child: AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          layoutBuilder: (current, previous) =>
              Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
          child: KeyedSubtree(
            key: ValueKey(_step),
            // Every step is as wide as the dialog, so that what is short sits in its middle.
            child: SizedBox(width: double.infinity, child: body),
          ),
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_target.acceptsCasts) ...[
          KdBanner(
            key: const ValueKey('second-not-receiving'),
            tone: KdTone.neutral,
            title: l.castTargetNotReady,
            message: l.castTargetNotReadyTip,
          ),
          const SizedBox(height: KdTokens.s16),
        ],
        _SideBlock(
          prompt: l.secondSideHostPrompt,
          value: _side,
          enabled: true,
          onChanged: (side) => setState(() {
            _side = side;
            _sideChosen = true;
          }),
        ),
        const SizedBox(height: KdTokens.s20),
        KdSectionHeader(l.castCodeTitle.toUpperCase()),
        if (!_codeShown)
          Container(
            key: const ValueKey('second-code-trusted'),
            padding: const EdgeInsets.all(KdTokens.s12),
            decoration: BoxDecoration(
              color: t.successSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            ),
            child: Row(
              children: [
                Icon(Icons.verified_user_outlined, size: 20, color: t.success),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Text(
                    l.castCodeTrusted,
                    style: text.bodyMedium!.copyWith(color: t.textPrimary),
                  ),
                ),
                TextButton(
                  key: const ValueKey('second-code-use'),
                  onPressed: () {
                    setState(() => _useCode = true);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _codeFocus.requestFocus();
                    });
                  },
                  child: Text(l.castCodeUse),
                ),
              ],
            ),
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              KdCodeInput(
                key: const ValueKey('second-code-input'),
                controller: _code,
                focusNode: _codeFocus,
                error: _codeInvalid,
                semanticsLabel: l.castCodeSemantics,
                onChanged: (_) {
                  if (_codeInvalid) setState(() => _codeInvalid = false);
                },
                onSubmitted: (_) => unawaited(_start()),
              ),
              const SizedBox(height: KdTokens.s8),
              Text(
                _codeInvalid ? l.castCodeInvalid : l.secondUseCodeHint,
                style: text.bodySmall!.copyWith(color: _codeInvalid ? t.danger : t.textTertiary),
              ),
            ],
          ),
        const SizedBox(height: KdTokens.s8),
      ],
    );
  }

  /// A second screen is made with the cast's authentication, so a cast's reasons count as well as
  /// the second screen's own.
  _Shown _shown(AppLocalizations l) {
    final error = _error ?? '';
    final code = error is KdError ? error.code : '';
    if (code.startsWith('cast') || code == KdErrorCode.network) {
      final info = describeCastError(l, error);
      return _Shown(info.icon, info.tone, info.title, info.body, info.codeRelated, true);
    }
    final info = describeSecondError(l, error, peer: _target.name);
    return _Shown(info.icon, info.tone, info.title, info.body, false, info.retryable);
  }

  Widget _failure(BuildContext context) {
    final shown = _shown(context.l10n);
    return _Status(icon: shown.icon, tone: shown.tone, title: shown.title, body: shown.body);
  }

  List<Widget> _failureActions(BuildContext context) {
    final l = context.l10n;
    final shown = _shown(l);
    return [
      TextButton(onPressed: _close, child: Text(l.actionClose)),
      if (shown.codeRelated)
        FilledButton(
          key: const ValueKey('second-change-code'),
          onPressed: _typeCodeAgain,
          child: Text(l.castChangeCode),
        )
      else if (shown.retryable)
        FilledButton(
          key: const ValueKey('second-retry'),
          onPressed: () => setState(() => _step = _Step.form),
          child: Text(l.castRetry),
        ),
    ];
  }
}

class _Shown {
  const _Shown(this.icon, this.tone, this.title, this.body, this.codeRelated, this.retryable);

  final IconData icon;
  final KdTone tone;
  final String title;
  final String body;
  final bool codeRelated;
  final bool retryable;
}

// ---------------------------------------------------------------------------------------------
// This computer is the display: it becomes a second screen of another computer.

/// A computer to connect to.
class _Host {
  const _Host({
    required this.name,
    required this.peerId,
    required this.lan,
    this.fingerprint,
    this.platform,
  });

  final String name;

  /// What the connection is made to: a device ID, or the address of a device on this network.
  final String peerId;
  final bool lan;
  final String? fingerprint;
  final DevicePlatform? platform;
}

class BecomeSecondScreenDialog extends StatefulWidget {
  const BecomeSecondScreenDialog({super.key, required this.hub});

  final SecondScreenHub hub;

  @override
  State<BecomeSecondScreenDialog> createState() => _BecomeSecondScreenDialogState();
}

class _BecomeSecondScreenDialogState extends State<BecomeSecondScreenDialog> {
  final TextEditingController _id = TextEditingController();
  final TextEditingController _password = TextEditingController();
  List<_Host>? _lan;
  List<_Host> _book = const [];
  _Host? _picked;
  KdSide _side = KdSide.right;
  bool _sideChosen = false;
  bool _noHost = false;

  _Step _step = _Step.form;
  SessionStateKind _stage = SessionStateKind.connecting;

  /// The security code to compare with the one the computer shows in its approval window.
  String? _sas;
  Object? _error;
  String _peer = '';
  ClientAttempt<SecondScreenSession>? _attempt;

  SecondScreenApi get _api => widget.hub.api;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    final attempt = _attempt;
    if (attempt != null && _step == _Step.working) {
      unawaited(attempt.cancel().catchError((Object _) {}));
    }
    _id.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = KubeDeskClient.instance;
    final lan = client is ClientAssistance
        ? () async {
            try {
              return await (client as ClientAssistance).discoverLan();
            } on Object {
              return const <LanDevice>[];
            }
          }()
        : Future.value(const <LanDevice>[]);
    final book = () async {
      try {
        final devices = await accountServiceOrNull()?.devices() ?? const <AccountDevice>[];
        return [
          for (final d in devices)
            if (!d.isLocal && d.online && _isComputer(d.platform))
              _Host(
                name: d.alias ?? d.name,
                peerId: d.id,
                lan: false,
                platform: DevicePlatform.fromName(d.platform),
              ),
        ];
      } on Object {
        return const <_Host>[];
      }
    }();
    final found = await lan;
    if (mounted) {
      setState(() {
        _lan = [
          for (final d in found)
            if (d.addresses.isNotEmpty)
              _Host(name: d.name, peerId: d.addresses.first, lan: true, fingerprint: d.fingerprint),
        ];
      });
    }
    final devices = await book;
    if (mounted) setState(() => _book = devices);
  }

  static bool _isComputer(String platform) =>
      platform == 'windows' || platform == 'macos' || platform == 'linux';

  Future<void> _pick(_Host host) async {
    setState(() {
      _picked = host;
      _noHost = false;
      _id.clear();
    });
    final fingerprint = host.fingerprint;
    if (fingerprint == null) return;
    final saved = await _api.preferredSide(fingerprint);
    if (mounted && identical(_picked, host) && !_sideChosen) {
      setState(() => _side = kdSideOf(saved));
    }
  }

  Future<void> _connect() async {
    if (_step != _Step.form) return;
    final host = _picked;
    final typed = _id.text.trim();
    final peer = host?.peerId ?? typed;
    if (peer.isEmpty) {
      setState(() => _noHost = true);
      return;
    }
    final password = _password.text;
    _peer = host?.name ?? peer;
    setState(() {
      _step = _Step.working;
      _stage = SessionStateKind.connecting;
      _sas = null;
      _error = null;
      _noHost = false;
    });
    final attempt = _api.becomeSecondScreen(
      ConnectRequest(
        peerId: peer,
        password: password.isEmpty ? null : password,
        path: host?.lan ?? false ? ConnectPath.direct : ConnectPath.auto,
        onStage: (stage) {
          if (mounted && _step == _Step.working) setState(() => _stage = stage);
        },
        onSas: (code) {
          if (mounted && _step == _Step.working) setState(() => _sas = code);
        },
      ),
      side: secondSideOf(_side),
    );
    _attempt = attempt;
    try {
      await attempt.result;
      if (!mounted || !identical(_attempt, attempt)) return;
      // The second screen is up and takes a screen of its own; the dialog has nothing left to say.
      _attempt = null;
      setState(() => _step = _Step.live);
      Navigator.of(context).pop();
    } on Object catch (error) {
      if (!mounted || !identical(_attempt, attempt)) return;
      _attempt = null;
      if (error is KdError && error.code == KdErrorCode.cancelled) {
        setState(() => _step = _Step.form);
        return;
      }
      setState(() {
        _error = error;
        _step = _Step.failed;
      });
    }
  }

  Future<void> _giveUp() async {
    final attempt = _attempt;
    _attempt = null;
    setState(() => _step = _Step.form);
    if (attempt != null) await attempt.cancel().catchError((Object _) {});
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (actions, body) = switch (_step) {
      _Step.form || _Step.live || _Step.ended => (
        <Widget>[
          TextButton(onPressed: _close, child: Text(l.actionCancel)),
          FilledButton(
            key: const ValueKey('second-connect'),
            onPressed: () => unawaited(_connect()),
            child: Text(l.secondBecomeStart),
          ),
        ],
        _form(context),
      ),
      _Step.working => (
        <Widget>[TextButton(onPressed: _giveUp, child: Text(l.actionCancel))],
        _Status(
          icon: _stage == SessionStateKind.waitingApproval
              ? Icons.hourglass_top_rounded
              : Icons.add_to_queue_rounded,
          tone: _stage == SessionStateKind.waitingApproval ? KdTone.warning : KdTone.accent,
          title: _stage == SessionStateKind.waitingApproval
              ? l.secondBecomeWaiting(_peer)
              : l.secondBecomeConnecting(_peer),
          body: _stage == SessionStateKind.waitingApproval ? l.castPhaseWaitingBody : null,
          progress: _stage == SessionStateKind.waitingApproval ? KdTone.warning : KdTone.accent,
          sas: _stage == SessionStateKind.waitingApproval ? _sas : null,
          sasHint: l.nearbySasSenderHint(_peer),
        ),
      ),
      _Step.failed => (_failureActions(context), _failure(context)),
    };
    return KdDialog(
      title: l.secondBecomeDialogTitle,
      icon: Icons.add_to_queue_rounded,
      maxWidth: 760,
      actions: actions,
      child: AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          layoutBuilder: (current, previous) =>
              Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
          child: KeyedSubtree(
            key: ValueKey(_step),
            // Every step is as wide as the dialog, so that what is short sits in its middle.
            child: SizedBox(width: double.infinity, child: body),
          ),
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final l = context.l10n;
    final computer = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(l.secondBecomeComputer.toUpperCase()),
        ..._computers(context),
        const SizedBox(height: KdTokens.s12),
        TextField(
          key: const ValueKey('second-id'),
          controller: _id,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: l.secondBecomeIdLabel,
            errorText: _noHost ? l.secondBecomeNoHost : null,
          ),
          onChanged: (_) => setState(() {
            _picked = null;
            _noHost = false;
          }),
        ),
        const SizedBox(height: KdTokens.s12),
        TextField(
          key: const ValueKey('second-password'),
          controller: _password,
          obscureText: true,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: l.secondBecomePassword,
            helperText: l.secondBecomePasswordHint,
            helperMaxLines: 3,
          ),
          onSubmitted: (_) => unawaited(_connect()),
        ),
      ],
    );
    final side = _SideBlock(
      prompt: l.secondSideDisplayPrompt,
      value: _side,
      enabled: true,
      onChanged: (side) => setState(() {
        _side = side;
        _sideChosen = true;
      }),
    );
    // Two columns where the dialog is wide enough, so that the side is in sight without scrolling.
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 640
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: computer),
                const SizedBox(width: KdTokens.s24),
                SizedBox(width: 280, child: side),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                computer,
                const SizedBox(height: KdTokens.s20),
                side,
              ],
            ),
    );
  }

  List<Widget> _computers(BuildContext context) {
    final l = context.l10n;
    final lan = _lan;
    Widget group(String title, List<_Host> hosts) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s8),
          child: Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.labelMedium!.copyWith(color: context.kd.textTertiary),
          ),
        ),
        for (final host in hosts)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: _HostTile(
              key: ValueKey('second-host-${host.peerId}'),
              host: host,
              selected: identical(_picked, host),
              onTap: () => unawaited(_pick(host)),
            ),
          ),
      ],
    );
    return [
      if (lan == null)
        Row(
          children: [
            const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                l.homeLanScanningHint,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
              ),
            ),
          ],
        ),
      if (lan != null && lan.isNotEmpty) group(l.secondBecomeNearby, lan),
      if (_book.isNotEmpty) group(l.secondBecomeBook, _book),
    ];
  }

  Widget _failure(BuildContext context) {
    final info = describeSecondError(context.l10n, _error ?? '', peer: _peer);
    return _Status(
      icon: info.icon,
      tone: info.tone,
      title: info.title,
      body: [info.body, if (info.hint != null && info.hint!.isNotEmpty) info.hint!].join('\n'),
    );
  }

  List<Widget> _failureActions(BuildContext context) {
    final l = context.l10n;
    final info = describeSecondError(l, _error ?? '', peer: _peer);
    return [
      TextButton(onPressed: _close, child: Text(l.actionClose)),
      if (info.retryable)
        FilledButton(
          key: const ValueKey('second-retry'),
          onPressed: () => setState(() => _step = _Step.form),
          child: Text(l.castRetry),
        ),
    ];
  }
}

class _HostTile extends StatelessWidget {
  const _HostTile({super.key, required this.host, required this.selected, required this.onTap});

  final _Host host;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: selected,
      label: host.name,
      child: KdHover(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Material(
          color: selected ? t.accentSoft : (hovered ? t.surfaceSunken : t.surface),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            side: BorderSide(color: selected ? t.accent : t.outline, width: selected ? 1.5 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    platformIcon(host.platform ?? DevicePlatform.unknown),
                    size: 20,
                    color: selected ? t.accent : t.textSecondary,
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Text(
                      host.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Icon(
                    selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    size: 20,
                    color: selected ? t.accent : t.outlineStrong,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
