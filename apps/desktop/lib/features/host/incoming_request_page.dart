import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import '../home/home_styles.dart';
import 'host_collaboration.dart';
import 'host_request_widgets.dart';

/// How long Allow stays locked when the controller has never connected before, so that the
/// warning is read before anything is pressed.
const int kFirstContactAllowDelaySeconds = 5;

/// Content of the confirmation window for an incoming connection.
///
/// Allow/Reject (or the countdown running out) answer the request and call
/// [onClose]; the window host decides what closing means. For a controller this computer has
/// never seen ([IncomingRequest.firstContact]) the window opens with a scam warning, and Allow
/// cannot be pressed for the first [kFirstContactAllowDelaySeconds] seconds; Reject always can.
class IncomingRequestPage extends StatefulWidget {
  const IncomingRequestPage({
    super.key,
    required this.request,
    required this.onClose,
    this.cast,
    this.now = DateTime.now,
  });

  final IncomingRequest request;
  final CastOffer? cast;
  final VoidCallback onClose;

  /// Clock used for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<IncomingRequestPage> createState() => _IncomingRequestPageState();
}

class _IncomingRequestPageState extends State<IncomingRequestPage> {
  late final List<Permission> _listed;
  late final Set<Permission> _granted;
  late final Duration _total;
  Timer? _timer;
  bool _decided = false;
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
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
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

  Future<void> _decide({required bool approve}) async {
    if (_decided || (approve && _allowLocked > 0)) return;
    _decided = true;
    _timer?.cancel();
    if (approve) {
      await widget.request.approve(Set.unmodifiable(_granted));
    } else {
      await widget.request.reject();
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

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _decide(approve: false)},
      // Gives the page keyboard focus so that Escape works at once.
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
                      if (r.firstContact) ...[
                        const HostScamWarning(),
                        const SizedBox(height: KdTokens.s16),
                      ],
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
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
                          const SizedBox(width: KdTokens.s16),
                          Expanded(
                            child: Text(
                              widget.cast != null
                                  ? (Localizations.localeOf(context).languageCode == 'zh'
                                        ? '${widget.cast!.fromName} 请求投屏 · ${widget.cast!.sourceName}'
                                        : '${widget.cast!.fromName} wants to cast ${widget.cast!.sourceName}')
                                  : l.hostRequestHeadline(
                                      deviceDisplayName(
                                        l,
                                        name: r.controllerName,
                                        id: r.controllerId,
                                      ),
                                    ),
                              style: text.titleLarge!.copyWith(fontSize: 19),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: KdTokens.s16),
                      // Others are already in: whoever is let in joins them.
                      if (r.onlineParticipants.isNotEmpty) ...[
                        HostOnlineNote(online: r.onlineParticipants),
                        const SizedBox(height: KdTokens.s12),
                      ],
                      KdCard(
                        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            HostRequestField(
                              label: l.hostFieldId,
                              child: HostRequestMono(r.controllerId),
                            ),
                            const SizedBox(height: 10),
                            HostRequestField(
                              label: l.hostFieldFingerprint,
                              child: HostRequestFingerprint(r.fingerprint),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      KdCard(
                        color: t.accentSoft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s16,
                          vertical: 14,
                        ),
                        child: Column(
                          children: [
                            Text(
                              l.hostSasLabel.toUpperCase(),
                              style: text.labelSmall!.copyWith(color: t.accent, letterSpacing: 0.8),
                            ),
                            const SizedBox(height: 4),
                            Semantics(
                              label: '${l.hostSasLabel}: ${r.sas}',
                              child: SelectableText(
                                r.sas,
                                textAlign: TextAlign.center,
                                style: monoStyle(
                                  context,
                                  size: 30,
                                  weight: FontWeight.w700,
                                  color: t.textPrimary,
                                  letterSpacing: 7,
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
                      ),
                      const SizedBox(height: KdTokens.s16),
                      KdSectionHeader(l.hostPermissionsTitle.toUpperCase()),
                      LayoutBuilder(
                        builder: (context, c) {
                          final w = (c.maxWidth - KdTokens.s8) / 2;
                          return Wrap(
                            spacing: KdTokens.s8,
                            runSpacing: KdTokens.s8,
                            children: [
                              for (final p in _listed)
                                SizedBox(
                                  width: w,
                                  child: _PermissionTile(
                                    permission: p,
                                    value: _granted.contains(p),
                                    locked: p == Permission.view,
                                    onChanged: (v) => setState(() {
                                      if (v) {
                                        _granted.add(p);
                                      } else {
                                        _granted.remove(p);
                                      }
                                    }),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s24,
                  14,
                  KdTokens.s24,
                  KdTokens.s16,
                ),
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
                            key: const ValueKey('host-reject'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: () => _decide(approve: false),
                            child: Text(l.hostReject),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('host-allow'),
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: _allowLocked > 0 ? null : () => _decide(approve: true),
                            child: Text(
                              _allowLocked > 0 ? l.hostAllowLocked(_allowLocked) : l.hostAllow,
                            ),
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

class _PermissionTile extends StatelessWidget {
  const _PermissionTile({
    required this.permission,
    required this.value,
    required this.locked,
    required this.onChanged,
  });

  final Permission permission;
  final bool value;

  /// Cannot be switched off (viewing is part of every connection).
  final bool locked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final label = permissionLabel(context, permission);
    final tile = Material(
      color: value ? t.accentSoft : t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        side: BorderSide(color: value ? t.accent.withValues(alpha: 0.5) : t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: locked ? null : () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
          child: Row(
            children: [
              Icon(permissionIcon(permission), size: 18, color: value ? t.accent : t.textTertiary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                    fontSize: 13,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: value ? t.textPrimary : t.textSecondary,
                  ),
                ),
              ),
              Transform.scale(
                scale: 0.75,
                child: Semantics(
                  label: label,
                  child: Switch(value: value, onChanged: locked ? null : onChanged),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return locked ? Tooltip(message: l.hostPermissionLocked, child: tile) : tile;
  }
}
