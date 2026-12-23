import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'host_rejection_notice.dart';

/// What ended an incoming session, as far as this phone can tell.
enum HostEndCause {
  /// The controller closed the session normally.
  controllerLeft,

  /// The person holding the phone disconnected it.
  endedHere,

  /// Another controller disconnected it.
  participant,

  /// The app or the phone shut down.
  hostShutdown,

  /// The controller did nothing for longer than the idle limit.
  idle,

  /// An administrator or a policy change ended it.
  policy,

  /// The link broke.
  network,

  /// The two sides disagreed about the session protocol.
  protocolError,

  /// The session closed with an authentication failure.
  authFailed,

  /// A permission the session needed was refused.
  permissionDenied,

  /// One side failed internally.
  internalError,

  /// No code, or a code this version does not know.
  other,
}

/// Maps the stable reason code of a [HostSessionEnd].
HostEndCause hostEndCauseOf(String reason) => switch (reason) {
  HostSessionEndReason.normal => HostEndCause.controllerLeft,
  HostSessionEndReason.disconnectedByHost => HostEndCause.endedHere,
  HostSessionEndReason.disconnectedByParticipant => HostEndCause.participant,
  HostSessionEndReason.hostShutdown => HostEndCause.hostShutdown,
  HostSessionEndReason.idleTimeout => HostEndCause.idle,
  HostSessionEndReason.endedByPolicy => HostEndCause.policy,
  HostSessionEndReason.network => HostEndCause.network,
  HostSessionEndReason.protocolError => HostEndCause.protocolError,
  HostSessionEndReason.authFailed => HostEndCause.authFailed,
  HostSessionEndReason.permissionDenied => HostEndCause.permissionDenied,
  HostSessionEndReason.internalError => HostEndCause.internalError,
  _ => HostEndCause.other,
};

/// The sentence for an ending. [idleMinutes] is the idle limit in force for an
/// idle ending (0 when it is not known); [by] is the controller that disconnected this one.
String hostEndText(
  AppLocalizations l,
  HostEndCause cause,
  String name, {
  int idleMinutes = 0,
  String? by,
}) => switch (cause) {
  HostEndCause.participant => l.hostEndByParticipant(
    by == null || by.isEmpty ? l.deviceUnnamed : by,
    name,
  ),
  HostEndCause.idle =>
    idleMinutes > 0 ? l.hostEndIdleMinutes(name, idleMinutes) : l.hostEndIdle(name),
  HostEndCause.policy => l.hostEndPolicy(name),
  HostEndCause.endedHere => l.hostEndEndedHere(name),
  HostEndCause.hostShutdown => l.hostEndShutdown(name),
  HostEndCause.controllerLeft => l.hostEndControllerLeft(name),
  HostEndCause.network => l.hostEndNetwork(name),
  HostEndCause.protocolError => l.hostEndProtocol(name),
  HostEndCause.authFailed => l.hostEndAuth(name),
  HostEndCause.permissionDenied => l.hostEndPermission(name),
  HostEndCause.internalError => l.hostEndInternal(name),
  HostEndCause.other => l.hostEndOther(name),
};

/// Tells the person holding the phone why an incoming session ended and which
/// connection attempts were refused. A routine ending (they disconnected, the
/// controller left) is a toast; the others stay as a banner until dismissed or
/// replaced. Failed authentications that follow each other share one banner
/// with a count. Does nothing without a host panel.
class HostEndWatcher extends StatefulWidget {
  const HostEndWatcher({super.key, required this.child});

  final Widget child;

  @override
  State<HostEndWatcher> createState() => _HostEndWatcherState();
}

class _HostEndWatcherState extends State<HostEndWatcher> {
  final Map<String, HostSessionInfo> _known = {};
  StreamSubscription<List<HostSessionInfo>>? _sessions;
  StreamSubscription<HostSessionEnd>? _ends;
  StreamSubscription<HostRejection>? _rejections;

  /// The refusal the banner shows, null while no refusal banner is up. The
  /// banner follows it, so a merged run counts up in place.
  final ValueNotifier<HostRejectionNotice?> _rejection = ValueNotifier(null);
  ScaffoldFeatureController<MaterialBanner, MaterialBannerClosedReason>? _rejectionBanner;

  @override
  void initState() {
    super.initState();
    final client = KubeDeskClient.instance;
    final panel = client.hostPanel;
    if (panel == null) return;
    // The controller is learned from the session list: the end event only
    // carries the session ID.
    void remember(List<HostSessionInfo> list) {
      for (final s in list) {
        _known[s.sessionId] = s;
      }
    }

    remember(client.currentHostSessions);
    _sessions = client.hostSessions.listen(remember);
    _ends = panel.hostSessionEnds.listen(_onEnd);
    _rejections = panel.hostRejections.listen(_onRejection);
  }

  @override
  void dispose() {
    unawaited(_sessions?.cancel());
    unawaited(_ends?.cancel());
    unawaited(_rejections?.cancel());
    _rejection.dispose();
    super.dispose();
  }

  MaterialBanner _banner({
    required Key key,
    required Widget leading,
    required Widget content,
    required ScaffoldMessengerState messenger,
  }) {
    final t = context.kd;
    return MaterialBanner(
      key: key,
      backgroundColor: t.accentSoft,
      dividerColor: t.outline,
      elevation: 0,
      leading: leading,
      content: content,
      actions: [
        TextButton(
          onPressed: messenger.hideCurrentMaterialBanner,
          child: Text(context.l10n.hostEndDismiss),
        ),
      ],
    );
  }

  void _onEnd(HostSessionEnd end) {
    if (!mounted) return;
    final l = context.l10n;
    final t = context.kd;
    final info = _known.remove(end.sessionId);
    final name = info == null
        ? l.deviceUnnamed
        : deviceDisplayName(
            l,
            name: info.controllerName,
            id: info.controllerId,
            platform: info.controllerPlatform,
          );
    final cause = hostEndCauseOf(end.reason);
    final security = KubeDeskClient.instance.hostSecurityAccess?.hostSecurity;
    final limits = [
      security?.idleDisconnectMinutes ?? 0,
      security?.serverIdleDisconnectMinutes ?? 0,
    ].where((m) => m > 0);
    final text = hostEndText(
      l,
      cause,
      name,
      idleMinutes: cause == HostEndCause.idle && limits.isNotEmpty
          ? limits.reduce((a, b) => a < b ? a : b)
          : 0,
      by: end.disconnectedBy,
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    if (cause == HostEndCause.endedHere || cause == HostEndCause.controllerLeft) {
      showKdToast(context, text);
      return;
    }
    final (icon, color) = switch (cause) {
      HostEndCause.idle => (Icons.timer_off_outlined, t.accent),
      HostEndCause.participant => (Icons.person_off_outlined, t.accent),
      HostEndCause.policy => (Icons.admin_panel_settings_outlined, t.accent),
      HostEndCause.hostShutdown => (Icons.power_settings_new_rounded, t.warning),
      HostEndCause.network => (Icons.wifi_off_rounded, t.warning),
      HostEndCause.protocolError || HostEndCause.internalError => (
        Icons.error_outline_rounded,
        t.warning,
      ),
      HostEndCause.authFailed => (Icons.key_off_outlined, t.warning),
      HostEndCause.permissionDenied => (Icons.block_rounded, t.warning),
      _ => (Icons.info_outline_rounded, t.textSecondary),
    };
    // The ending takes the place of a refusal banner.
    _rejectionBanner = null;
    _rejection.value = null;
    messenger
      ..removeCurrentMaterialBanner()
      ..showMaterialBanner(
        _banner(
          key: const ValueKey('host-end-banner'),
          messenger: messenger,
          leading: Icon(icon, color: color),
          content: Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textPrimary),
            ),
          ),
        ),
      );
  }

  void _onRejection(HostRejection rejection) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final shown = _rejection.value;
    if (_rejectionBanner != null && shown != null) {
      // The banner is up: it follows the notice, so nothing flickers.
      _rejection.value = shown.absorbs(rejection)
          ? shown.merged(rejection)
          : HostRejectionNotice.of(rejection);
      return;
    }
    _rejection.value = HostRejectionNotice.of(rejection);
    final t = context.kd;
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textPrimary);
    final l = context.l10n;
    messenger.removeCurrentMaterialBanner();
    final controller = messenger.showMaterialBanner(
      _banner(
        key: const ValueKey('host-rejection-banner'),
        messenger: messenger,
        leading: ValueListenableBuilder<HostRejectionNotice?>(
          valueListenable: _rejection,
          builder: (context, notice, _) => Icon(
            hostRejectionIcon(notice?.code ?? ''),
            color: t.warning,
          ),
        ),
        content: ValueListenableBuilder<HostRejectionNotice?>(
          valueListenable: _rejection,
          builder: (context, notice, _) => Semantics(
            liveRegion: true,
            child: Text(notice == null ? '' : hostRejectionText(l, notice), style: text),
          ),
        ),
      ),
    );
    _rejectionBanner = controller;
    // Closed by the person or pushed out by another banner: either way the
    // next refusal starts a new one.
    unawaited(
      controller.closed.then((_) {
        if (!mounted || !identical(_rejectionBanner, controller)) return;
        _rejectionBanner = null;
        _rejection.value = null;
      }),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
