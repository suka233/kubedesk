import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../util/labels.dart';
import '../../host/host_request_widgets.dart';
import 'kvm_hub.dart';
import 'kvm_texts.dart';

/// Content of the confirmation window for an invitation to share keyboard and mouse: who
/// invites, what agreeing means, and the way to agree or to decline.
///
/// Agree and Decline (or the countdown running out) answer [request] and call [onClose]; the
/// window host decides what closing means. [incoming] tells what the invitation is about.
class KvmInvitePage extends StatefulWidget {
  const KvmInvitePage({
    super.key,
    required this.request,
    required this.incoming,
    required this.onClose,
    this.now = DateTime.now,
  });

  final IncomingRequest request;
  final KvmIncomingRequest incoming;
  final VoidCallback onClose;

  /// Clock used for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<KvmInvitePage> createState() => _KvmInvitePageState();
}

class _KvmInvitePageState extends State<KvmInvitePage> {
  late final Duration _total;
  Timer? _timer;
  bool _decided = false;
  late int _remaining;

  @override
  void initState() {
    super.initState();
    final left = widget.incoming.expiresAt.difference(widget.now());
    _total = left > const Duration(seconds: 1) ? left : const Duration(seconds: 1);
    _remaining = _secondsLeft();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int _secondsLeft() {
    final ms = widget.incoming.expiresAt.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _tick() {
    if (!mounted) return;
    final left = _secondsLeft();
    setState(() => _remaining = left);
    if (left <= 0) unawaited(_decide(agree: false));
  }

  Future<void> _decide({required bool agree}) async {
    if (_decided) return;
    _decided = true;
    _timer?.cancel();
    if (agree) {
      final hub = KvmHub.current;
      hub.incomingError = null;
      try {
        await widget.request.approve(widget.incoming.requestedPermissions);
      } on KdError catch (error) {
        hub.incomingError = error;
      }
    } else {
      await widget.request.reject();
    }
    if (mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final invite = widget.incoming.invite;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);
    final platform = kvmPlatform(invite.platform);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _decide(agree: false)},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: t.canvas,
          body: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s24,
                    KdTokens.s20,
                    KdTokens.s24,
                    KdTokens.s16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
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
                              child: Icon(Icons.mouse_outlined, color: t.accent, size: 24),
                            ),
                            const SizedBox(width: KdTokens.s16),
                            Expanded(
                              child: Text(
                                l.kvmInviteHeadline(invite.fromName),
                                key: const ValueKey('kvm-invite-headline'),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleLarge!.copyWith(fontSize: 19),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s16),
                      KdCard(
                        key: const ValueKey('kvm-invite-explain'),
                        color: t.accentSoft,
                        padding: const EdgeInsets.all(KdTokens.s16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.swap_horiz_rounded, size: 20, color: t.accent),
                                const SizedBox(width: KdTokens.s12),
                                Expanded(
                                  child: Text(
                                    l.kvmInviteExplain,
                                    style: text.bodyLarge!.copyWith(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: t.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: KdTokens.s8),
                            Padding(
                              padding: const EdgeInsets.only(left: 32),
                              child: Text(
                                l.kvmInviteClipboard,
                                style: text.bodySmall!.copyWith(color: t.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      KdCard(
                        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            HostRequestField(
                              label: l.hostFieldName,
                              child: Text(
                                invite.fromName,
                                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(height: 10),
                            HostRequestField(
                              label: l.kvmInviteSystem,
                              child: Row(
                                children: [
                                  Icon(platformIcon(platform), size: 16, color: t.textSecondary),
                                  const SizedBox(width: 6),
                                  Text(platformLabel(context, platform), style: text.bodyMedium),
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),
                            HostRequestField(
                              label: l.hostFieldId,
                              child: HostRequestMono(invite.fromId),
                            ),
                            const SizedBox(height: 10),
                            HostRequestField(
                              label: l.hostFieldFingerprint,
                              child: HostRequestFingerprint(widget.incoming.fingerprint),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      Row(
                        children: [
                          Icon(Icons.info_outline_rounded, size: 15, color: t.textTertiary),
                          const SizedBox(width: KdTokens.s8),
                          Expanded(
                            child: Text(
                              l.kvmInviteCareful,
                              style: text.bodySmall!.copyWith(color: t.textSecondary),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(KdTokens.s24, 14, KdTokens.s24, KdTokens.s16),
                decoration: BoxDecoration(
                  color: t.surface,
                  border: Border(top: BorderSide(color: t.outline)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.timer_outlined,
                          size: 15,
                          color: urgent ? t.warning : t.textTertiary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          l.hostCountdown(_remaining),
                          style: text.bodySmall!.copyWith(
                            color: urgent ? t.warning : t.textSecondary,
                            fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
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
                            key: const ValueKey('kvm-invite-reject'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: () => _decide(agree: false),
                            child: Text(l.hostReject),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('kvm-invite-allow'),
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: () => _decide(agree: true),
                            child: Text(l.kvmInviteAllow),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
