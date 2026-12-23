import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/line_separator.dart';

/// A round trip from here on is a poor connection.
const int kPoorRttMs = 150;

/// Colour role for the connection quality shown next to the statistics.
///
/// Green: low latency and a smooth picture; amber: usable; red: poor. Before
/// the first measurement (all zero) the tone is neutral.
KdTone qualityTone(SessionStats s) {
  if (s.fps <= 0 && s.rttMs <= 0) return KdTone.neutral;
  if (s.rttMs < 60 && s.fps >= 20) return KdTone.success;
  if (s.rttMs < kPoorRttMs && s.fps >= 10) return KdTone.warning;
  return KdTone.danger;
}

/// Message for the reason a session closed (a [KdErrorCode], `local` or
/// `remote`). [by] is the other controller that ended it, for that reason.
String sessionCloseMessage(AppLocalizations l, String? reason, {String? by}) => switch (reason) {
  null || 'local' => l.sessionEndedLocal,
  'remote' => l.sessionEndedRemote,
  KdErrorCode.offline => l.sessionEndedOffline,
  KdErrorCode.notFound => l.sessionEndedNotFound,
  KdErrorCode.wrongPassword => l.sessionEndedWrongPassword,
  KdErrorCode.rejected => l.sessionEndedRejected,
  KdErrorCode.timeout => l.sessionEndedTimeout,
  KdErrorCode.peerKeyChanged => l.sessionEndedPeerKeyChanged,
  KdErrorCode.serverKeyMismatch => l.sessionEndedServerKeyMismatch,
  KdErrorCode.rateLimited => l.sessionEndedRateLimited,
  KdErrorCode.network => l.sessionEndedNetwork,
  KdErrorCode.permissionDenied => l.sessionEndedPermissionDenied,
  KdErrorCode.disconnectedByHost => l.sessionEndedDisconnectedByHost,
  KdErrorCode.disconnectedByParticipant => l.sessionEndedByParticipant(
    by == null || by.isEmpty ? l.deviceUnnamed : by,
  ),
  KdErrorCode.hostShutdown => l.sessionEndedHostShutdown,
  KdErrorCode.connectionLost => l.sessionEndedConnectionLost,
  KdErrorCode.peerSessionLost => l.sessionEndedPeerSessionLost,
  KdErrorCode.endedByPolicy => l.sessionEndedByPolicy,
  KdErrorCode.windowsSessionEnded => l.sessionEndedWindowsSession,
  _ => l.sessionEndedUnknown,
};

/// What to try next after the session ended for [reason]; null when there is
/// nothing useful to add.
String? sessionCloseHint(AppLocalizations l, String? reason) => switch (reason) {
  'remote' => l.sessionEndedRemoteHint,
  KdErrorCode.offline => l.sessionEndedOfflineHint,
  KdErrorCode.timeout => l.sessionEndedTimeoutHint,
  KdErrorCode.network => l.sessionEndedNetworkHint,
  KdErrorCode.permissionDenied => l.sessionEndedPermissionDeniedHint,
  KdErrorCode.disconnectedByHost => l.sessionEndedDisconnectedByHostHint,
  KdErrorCode.disconnectedByParticipant => l.sessionEndedByParticipantHint,
  KdErrorCode.hostShutdown => l.sessionEndedHostShutdownHint,
  KdErrorCode.endedByPolicy => l.sessionEndedByPolicyHint,
  KdErrorCode.windowsSessionEnded => l.sessionEndedWindowsSessionHint,
  null || 'local' || KdErrorCode.connectionLost || KdErrorCode.peerSessionLost => null,
  KdErrorCode.notFound ||
  KdErrorCode.wrongPassword ||
  KdErrorCode.rejected ||
  KdErrorCode.peerKeyChanged ||
  KdErrorCode.serverKeyMismatch ||
  KdErrorCode.rateLimited => null,
  _ => l.sessionEndedUnknownHint,
};

/// Icon for the card shown when a session ended for [reason].
IconData sessionCloseIcon(String? reason) => switch (reason) {
  null || 'local' => Icons.link_off_rounded,
  'remote' => Icons.logout_rounded,
  KdErrorCode.offline || KdErrorCode.network || KdErrorCode.timeout => Icons.wifi_off_rounded,
  KdErrorCode.permissionDenied || KdErrorCode.rejected => Icons.block_rounded,
  KdErrorCode.peerKeyChanged || KdErrorCode.serverKeyMismatch => Icons.gpp_maybe_outlined,
  KdErrorCode.wrongPassword => Icons.key_off_outlined,
  KdErrorCode.disconnectedByHost ||
  KdErrorCode.disconnectedByParticipant => Icons.person_off_outlined,
  KdErrorCode.hostShutdown => Icons.power_settings_new_rounded,
  KdErrorCode.endedByPolicy => Icons.policy_outlined,
  KdErrorCode.windowsSessionEnded => Icons.person_off_outlined,
  _ => Icons.link_off_rounded,
};

/// Whether the ended card offers to connect again. Not after the user ended
/// the session, nor when the other side cut it on purpose or a rule did: asking
/// again at once would only push at them.
bool sessionCloseOffersReconnect(String? reason) => switch (reason) {
  'local' || KdErrorCode.disconnectedByHost || KdErrorCode.endedByPolicy => false,
  _ => true,
};

/// Colour role of the icon on the ended card: calm for an ending somebody
/// chose, a warning for one nobody chose.
KdTone sessionCloseTone(String? reason) => switch (reason) {
  null || 'local' || 'remote' => KdTone.neutral,
  KdErrorCode.disconnectedByHost ||
  KdErrorCode.disconnectedByParticipant ||
  KdErrorCode.hostShutdown => KdTone.neutral,
  KdErrorCode.endedByPolicy || KdErrorCode.windowsSessionEnded => KdTone.warning,
  _ => KdTone.danger,
};

/// One-line summary: quality dot, path, latency, frame rate.
class SessionStatChip extends StatelessWidget {
  const SessionStatChip({
    super.key,
    required this.stats,
    this.onTap,
    this.tooltip,
  });

  final ValueListenable<SessionStats> stats;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: stats,
    builder: (context, _) {
      final s = stats.value;
      final l = context.l10n;
      final t = context.kd;
      final tone = qualityTone(s);
      final text = Theme.of(
        context,
      ).textTheme.labelMedium!.copyWith(color: t.textSecondary);
      final chip = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            KdStatusDot(tone: tone, size: 7),
            const SizedBox(width: 7),
            Text.rich(
              TextSpan(
                children: joinFacts(context, [
                  TextSpan(text: linkPathShortLabel(l, s.path, route: s.directRoute)),
                  TextSpan(text: l.sessionUnitMs(s.rttMs)),
                  TextSpan(text: l.sessionUnitFps(s.fps.round())),
                ]),
              ),
              style: text.copyWith(fontFeatures: KdTheme.tabularFigures),
            ),
          ],
        ),
      );
      final content = onTap == null
          ? chip
          : MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(onTap: onTap, child: chip),
            );
      return tooltip == null ? content : Tooltip(message: tooltip, child: content);
    },
  );
}

/// Detailed numbers of the connection, as rows of label and value.
///
/// With [pathHint] the row of the path is followed by a sentence on what that
/// path means; leave it off where there is little room.
class SessionStatsTable extends StatelessWidget {
  const SessionStatsTable({
    super.key,
    required this.stats,
    required this.sas,
    this.peer,
    this.pathHint = false,
  });

  final ValueListenable<SessionStats> stats;
  final String sas;
  final String? peer;
  final bool pathHint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: stats,
      builder: (context, _) {
        final s = stats.value;
        // Label left, value right. A [wide] value (the traffic, two figures
        // with their units) shares a short row with its label by two to three,
        // and each goes on to a second line, the traffic between sent and
        // received, instead of pushing the row out of its box.
        Widget row(
          String label,
          String value, {
          Color? color,
          String? spoken,
          bool wide = false,
        }) {
          final labelText = Text(label, style: text.bodySmall!.copyWith(color: t.textTertiary));
          final valueText = Semantics(
            container: spoken != null,
            label: spoken,
            excludeSemantics: spoken != null,
            child: Text(
              value,
              maxLines: wide ? 2 : null,
              overflow: wide ? TextOverflow.ellipsis : null,
              textAlign: TextAlign.end,
              style: text.bodySmall!.copyWith(
                color: color ?? t.textPrimary,
                fontWeight: FontWeight.w600,
                fontFeatures: KdTheme.tabularFigures,
              ),
            ),
          );
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: wide
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(
                        flex: 2,
                        child: Padding(padding: const EdgeInsets.only(right: 12), child: labelText),
                      ),
                      Flexible(flex: 3, child: valueText),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: labelText),
                      valueText,
                    ],
                  ),
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (peer != null) row(l.sessionInfoPeer, peer!),
            row(l.sessionInfoPath, linkPathLabel(l, s.path, route: s.directRoute)),
            if (pathHint)
              Padding(
                padding: const EdgeInsets.only(top: 1, bottom: 5),
                child: Text(
                  linkPathHint(l, s.path, route: s.directRoute),
                  key: const ValueKey('session-path-hint'),
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ),
            row(
              l.sessionInfoRtt,
              l.sessionUnitMs(s.rttMs),
              color: qualityTone(s).foreground(t),
            ),
            row(l.sessionInfoFps, l.sessionUnitFps(s.fps.round())),
            row(l.sessionInfoBitrate, l.sessionUnitKbps(s.bitrateKbps)),
            Tooltip(
              message: l.sessionTrafficHint,
              child: row(
                l.sessionInfoTraffic,
                trafficText(l, sent: s.bytesSent, received: s.bytesReceived),
                spoken: trafficSpoken(l, sent: s.bytesSent, received: s.bytesReceived),
                wide: true,
              ),
            ),
            row(l.sessionInfoCodec, s.codec.isEmpty ? '-' : s.codec),
            row(
              l.sessionInfoDecode,
              l.sessionUnitDecodeMs(s.decodeMs.toStringAsFixed(1)),
            ),
            const SizedBox(height: 4),
            Tooltip(
              message: l.sessionSasHint,
              child: row(l.sessionInfoSas, sas),
            ),
          ],
        );
      },
    );
  }
}

/// Statistics card drawn on a corner of the picture.
class SessionStatsOverlay extends StatelessWidget {
  const SessionStatsOverlay({
    super.key,
    required this.stats,
    required this.sas,
  });

  final ValueListenable<SessionStats> stats;
  final String sas;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return IgnorePointer(
      child: Container(
        width: 240,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          border: Border.all(color: t.outline),
        ),
        child: SessionStatsTable(stats: stats, sas: sas),
      ),
    );
  }
}
