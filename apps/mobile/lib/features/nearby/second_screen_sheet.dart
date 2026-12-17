import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../account/account_support.dart';
import 'second_screen_texts.dart';

/// Opens the sheet that makes this device the second screen of a computer: which computer, its
/// password if it has one, on which side of that computer's main screen this device sits, and
/// then the progress of connecting. The sheet closes by itself when the second screen is up: from
/// there the screen is the second screen.
Future<void> showSecondScreenSheet(BuildContext context, {required SecondScreenApi api}) {
  return showKdSheet<void>(
    context,
    title: context.l10n.secondBecomeDialogTitle,
    builder: (_) => SecondScreenSheet(api: api),
  );
}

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

enum _Step { form, working, failed }

/// The content of the sheet of [showSecondScreenSheet].
class SecondScreenSheet extends StatefulWidget {
  const SecondScreenSheet({super.key, required this.api});

  final SecondScreenApi api;

  @override
  State<SecondScreenSheet> createState() => _SecondScreenSheetState();
}

class _SecondScreenSheetState extends State<SecondScreenSheet> {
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

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    final attempt = _attempt;
    // Leaving while the computer has not answered is giving up on it.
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
              _Host(
                name: d.name,
                peerId: d.addresses.first,
                lan: true,
                fingerprint: d.fingerprint,
              ),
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
    // The side it had last time, unless the person has chosen one since.
    final saved = await widget.api.preferredSide(fingerprint);
    if (mounted && identical(_picked, host) && !_sideChosen) {
      setState(() => _side = kdSideOf(saved));
    }
  }

  Future<void> _connect() async {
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
    final attempt = widget.api.becomeSecondScreen(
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
      // The second screen is up and takes the whole screen; the sheet has nothing left to say.
      _attempt = null;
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

  @override
  Widget build(BuildContext context) {
    final body = switch (_step) {
      _Step.form => _form(context),
      _Step.working => _progress(context),
      _Step.failed => _failure(context),
    };
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          child: KeyedSubtree(
            key: ValueKey(_step),
            child: _step == _Step.form ? body : SingleChildScrollView(child: body),
          ),
        ),
      ),
    );
  }

  // The form ------------------------------------------------------------------------------

  Widget _form(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s8),
            child: Column(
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
                ),
                const SizedBox(height: KdTokens.s20),
                KdSectionHeader(l.secondSideDisplayPrompt.toUpperCase()),
                Center(
                  child: KdSidePicker(
                    value: _side,
                    labels: sideLabels(l),
                    centerLabel: l.secondSideMain,
                    width: 264,
                    onChanged: (side) => setState(() {
                      _side = side;
                      _sideChosen = true;
                    }),
                  ),
                ),
                const SizedBox(height: KdTokens.s8),
                Text(
                  l.secondSideHint,
                  textAlign: TextAlign.center,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
                const SizedBox(height: KdTokens.s8),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
          child: FilledButton(
            key: const ValueKey('second-connect'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => unawaited(_connect()),
            child: Text(l.secondBecomeStart),
          ),
        ),
      ],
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
        KdListGroup(
          children: [
            for (final h in hosts)
              _HostRow(
                key: ValueKey('second-host-${h.peerId}'),
                host: h,
                selected: identical(_picked, h),
                onTap: () => unawaited(_pick(h)),
              ),
          ],
        ),
        const SizedBox(height: KdTokens.s12),
      ],
    );
    return [
      if (lan == null)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s8),
          child: Row(
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.secondBecomeSearching,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
                ),
              ),
            ],
          ),
        )
      else if (lan.isNotEmpty)
        group(l.secondBecomeNearby, lan)
      else if (_book.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s4),
          child: Text(
            l.secondBecomeNoneFound,
            key: const ValueKey('second-none-found'),
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
        ),
      if (_book.isNotEmpty) group(l.secondBecomeBook, _book),
    ];
  }

  // Connecting ----------------------------------------------------------------------------

  Widget _progress(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final waiting = _stage == SessionStateKind.waitingApproval;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: waiting
                      ? DecoratedBox(
                          decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
                          child: Icon(Icons.hourglass_top_rounded, size: 28, color: t.accent),
                        )
                      : const Padding(
                          padding: EdgeInsets.all(12),
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  key: const ValueKey('second-phase'),
                  waiting ? l.secondBecomeWaiting(_peer) : l.secondBecomeConnecting(_peer),
                  textAlign: TextAlign.center,
                  style: text.titleLarge!.copyWith(color: t.textPrimary),
                ),
                if (waiting) ...[
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.castPhaseWaitingBody,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                  if (_sas != null) ...[
                    const SizedBox(height: KdTokens.s16),
                    KdSafetyCode(
                      key: const ValueKey('second-sas'),
                      code: _sas!,
                      title: l.nearbySasTitle,
                      hint: l.nearbySasSenderHint(_peer),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(height: KdTokens.s24),
          OutlinedButton(
            key: const ValueKey('second-cancel'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => unawaited(_giveUp()),
            child: Text(l.secondBecomeCancel),
          ),
        ],
      ),
    );
  }

  Widget _failure(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final info = describeSecondError(l, _error ?? const KdError('unknown'), peer: _peer);
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(color: info.tone.background(t), shape: BoxShape.circle),
                  child: Icon(info.icon, size: 28, color: info.tone.foreground(t)),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  key: const ValueKey('second-error-title'),
                  info.title,
                  textAlign: TextAlign.center,
                  style: text.titleLarge!.copyWith(color: t.textPrimary),
                ),
                const SizedBox(height: KdTokens.s8),
                Text(
                  info.body,
                  textAlign: TextAlign.center,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
                if (info.hint != null && info.hint!.isNotEmpty) ...[
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    info.hint!,
                    textAlign: TextAlign.center,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: KdTokens.s24),
          if (info.retryable)
            FilledButton(
              key: const ValueKey('second-retry'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => setState(() => _step = _Step.form),
              child: Text(l.secondRetry),
            ),
          if (info.retryable) const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            key: const ValueKey('second-close'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.actionClose),
          ),
        ],
      ),
    );
  }
}

/// A computer in the list of those that can be connected to.
class _HostRow extends StatelessWidget {
  const _HostRow({super.key, required this.host, required this.selected, required this.onTap});

  final _Host host;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final platform = host.platform;
    return KdNavRow(
      icon: host.lan ? Icons.lan_outlined : platformIcon(platform ?? DevicePlatform.unknown),
      title: host.name,
      subtitle: host.lan
          ? host.peerId
          : (platform == null ? null : platformLabel(context, platform)),
      tone: selected ? KdTone.accent : KdTone.neutral,
      minHeight: 60,
      semanticsLabel: selected ? '${host.name}, ${l.secondBecomeSelected}' : host.name,
      trailing: Icon(
        selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
        size: 22,
        color: selected ? t.accent : t.outlineStrong,
      ),
      onTap: onTap,
    );
  }
}
