import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import '../home/home_styles.dart';
import 'host_approval_widgets.dart';

/// How long Allow stays locked when the controller has never connected before, so that the
/// warning is read before anything is pressed.
const int kFirstContactAllowDelaySeconds = 5;

/// The full-screen page that asks the person holding the phone whether to let a controller in.
///
/// Allow, Reject, the back button and the countdown running out all answer the request and then
/// call [onClose]; so does the request ending by itself (the controller gave up, or it expired),
/// without an answer. For a controller this phone has never seen
/// ([IncomingRequest.firstContact]) the page opens with a scam warning, and Allow cannot be
/// pressed for the first [kFirstContactAllowDelaySeconds] seconds, counted again each time the
/// app comes back from the background. Reject can always be pressed.
class HostApprovalPage extends StatefulWidget {
  const HostApprovalPage({
    super.key,
    required this.request,
    required this.onClose,
    this.now = DateTime.now,
  });

  final IncomingRequest request;
  final VoidCallback onClose;

  /// Clock used for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<HostApprovalPage> createState() => _HostApprovalPageState();
}

class _HostApprovalPageState extends State<HostApprovalPage> with WidgetsBindingObserver {
  late final List<Permission> _listed;
  late final Set<Permission> _granted;
  late final Duration _total;
  Timer? _timer;
  bool _decided = false;
  bool _away = false;
  late int _remaining;

  /// Seconds before Allow can be pressed; 0 once it can (always 0 without the warning).
  late int _allowLocked;

  @override
  void initState() {
    super.initState();
    final requested = widget.request.requestedPermissions;
    final defaults = SettingsController.instance.value.defaultPermissions;
    _listed = [
      for (final p in Permission.values)
        if (p == Permission.view || requested.contains(p)) p,
    ];
    _granted = {
      for (final p in _listed)
        if (p == Permission.view || defaults.contains(p)) p,
    };
    final left = widget.request.expiresAt.difference(widget.now());
    _total = left > const Duration(seconds: 1) ? left : const Duration(seconds: 1);
    _remaining = _secondsLeft();
    _allowLocked = widget.request.firstContact ? kFirstContactAllowDelaySeconds : 0;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    WidgetsBinding.instance.addObserver(this);
    unawaited(widget.request.closed.then((_) => _end()));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _away = true;
      case AppLifecycleState.resumed:
        // Nobody read the warning while the app was away: the wait starts over.
        if (_away && !_decided && widget.request.firstContact) {
          setState(() => _allowLocked = kFirstContactAllowDelaySeconds);
        }
        _away = false;
      default:
    }
  }

  int _secondsLeft() {
    final ms = widget.request.expiresAt.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _tick() {
    if (!mounted) return;
    final left = _secondsLeft();
    setState(() {
      _remaining = left;
      if (_allowLocked > 0) _allowLocked--;
    });
    if (left <= 0) unawaited(_decide(approve: false));
  }

  /// The request ended without this page's answer: close the page and leave it alone.
  void _end() {
    if (!mounted || _decided) return;
    _decided = true;
    _timer?.cancel();
    widget.onClose();
  }

  Future<void> _decide({required bool approve}) async {
    if (_decided || (approve && _allowLocked > 0)) return;
    _decided = true;
    _timer?.cancel();
    try {
      if (approve) {
        await widget.request.approve(Set.unmodifiable(_granted));
      } else {
        await widget.request.reject();
      }
    } on KdError {
      // The request ended before the answer arrived; there is nothing left to decide.
    }
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final r = widget.request;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);
    final headline = r is CastOffer
        ? (Localizations.localeOf(context).languageCode == 'zh'
              ? '${r.fromName} 请求投屏 · ${r.sourceName}'
              : '${r.fromName} wants to cast ${r.sourceName}')
        : l.hostApprovalHeadline(
            deviceDisplayName(l, name: r.controllerName, id: r.controllerId),
          );

    return PopScope(
      // Going back is an answer: nobody gets in by accident.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_decide(approve: false));
      },
      child: Scaffold(
        key: const ValueKey('host-approval-page'),
        backgroundColor: t.canvas,
        body: Column(
          children: [
            Expanded(
              child: SafeArea(
                bottom: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    KdTokens.s16,
                    KdTokens.s16,
                    KdTokens.s16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (r.firstContact) ...[
                        const HostScamWarning(),
                        const SizedBox(height: KdTokens.s16),
                      ],
                      Semantics(
                        header: true,
                        child: Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: t.accentSoft,
                                borderRadius: BorderRadius.circular(KdTokens.rCard),
                              ),
                              child: Icon(Icons.cast_connected_rounded, color: t.accent, size: 24),
                            ),
                            const SizedBox(width: KdTokens.s12),
                            Expanded(
                              child: Text(
                                headline,
                                key: const ValueKey('host-approval-headline'),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleLarge!.copyWith(fontSize: 19),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s16),
                      _SecurityCode(sas: r.sas),
                      const SizedBox(height: KdTokens.s12),
                      KdCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s16,
                          vertical: 14,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            HostApprovalField(
                              label: l.hostFieldId,
                              child: SelectableText(
                                r.controllerId,
                                style: monoStyle(context, size: 14.5, weight: FontWeight.w500),
                              ),
                            ),
                            const SizedBox(height: KdTokens.s12),
                            HostApprovalField(
                              label: l.hostFieldFingerprint,
                              child: HostApprovalFingerprint(r.fingerprint),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      HostPermissionsCard(
                        listed: _listed,
                        granted: _granted,
                        onChanged: (p, on) => setState(() {
                          if (on) {
                            _granted.add(p);
                          } else {
                            _granted.remove(p);
                          }
                        }),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Material(
              color: t.surface,
              shape: Border(top: BorderSide(color: t.outline)),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    14,
                    KdTokens.s16,
                    KdTokens.s16,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.timer_outlined,
                            size: 16,
                            color: urgent ? t.warning : t.textTertiary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              l.hostCountdown(_remaining),
                              key: const ValueKey('host-countdown'),
                              style: text.bodySmall!.copyWith(
                                color: urgent ? t.warning : t.textSecondary,
                                fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: KdTokens.s8),
                      KdProgressBar(
                        value: progress,
                        tone: urgent ? KdTone.warning : KdTone.accent,
                        height: 4,
                      ),
                      const SizedBox(height: KdTokens.s16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              key: const ValueKey('host-reject'),
                              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                              onPressed: () => unawaited(_decide(approve: false)),
                              child: Text(l.hostReject),
                            ),
                          ),
                          const SizedBox(width: KdTokens.s12),
                          Expanded(
                            child: FilledButton(
                              key: const ValueKey('host-allow'),
                              style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                              onPressed: _allowLocked > 0
                                  ? null
                                  : () => unawaited(_decide(approve: true)),
                              child: Text(
                                _allowLocked > 0 ? l.hostAllowLocked(_allowLocked) : l.hostAllow,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The short authentication string, big: the person compares it with the one the other side shows.
class _SecurityCode extends StatelessWidget {
  const _SecurityCode({required this.sas});

  final String sas;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdCard(
      color: t.accentSoft,
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.hostSasLabel.toUpperCase(),
            textAlign: TextAlign.center,
            style: text.labelSmall!.copyWith(color: t.accent, letterSpacing: 0.8),
          ),
          const SizedBox(height: 4),
          Semantics(
            label: '${l.hostSasLabel}: $sas',
            excludeSemantics: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                sas,
                key: const ValueKey('host-sas'),
                softWrap: false,
                textAlign: TextAlign.center,
                style: monoStyle(
                  context,
                  size: 32,
                  weight: FontWeight.w700,
                  color: t.textPrimary,
                  letterSpacing: 7,
                ),
              ),
            ),
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            l.hostSasHint,
            textAlign: TextAlign.center,
            style: text.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ],
      ),
    );
  }
}
