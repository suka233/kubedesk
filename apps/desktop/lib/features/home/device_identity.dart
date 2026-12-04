import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import '../../util/labels.dart';
import '../settings/device_name_editor.dart';
import 'home_navigation.dart';
import 'home_styles.dart';

/// The icon, name and platform of this computer, with the rename button.
class DeviceHeader extends StatelessWidget {
  const DeviceHeader({
    super.key,
    required this.client,
    this.name,
    this.canRename = true,
    this.onRenamed,
  });

  final KubeDeskClient client;

  /// Shown instead of the name the client has, e.g. the name the background
  /// service gives this computer.
  final String? name;

  /// Whether the rename button is there at all.
  final bool canRename;
  final VoidCallback? onRenamed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final device = client.localDevice;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: t.accentSoft,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
          ),
          child: Icon(platformIcon(device.platform), size: 20, color: t.accent),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name ?? device.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium,
              ),
              Text(
                platformLabel(context, device.platform),
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
          ),
        ),
        if (canRename && client is ConnectTargets)
          KdIconButton(
            key: const ValueKey('home-rename-device'),
            icon: Icons.edit_outlined,
            tooltip: l.settingsDeviceNameEditTip,
            onPressed: () async {
              if (await showDeviceNameDialog(context)) onRenamed?.call();
            },
          ),
      ],
    );
  }
}

/// The label and the big, copyable ID; or what stands in for it while there
/// is none yet.
class DeviceIdBlock extends StatelessWidget {
  const DeviceIdBlock({
    super.key,
    required this.id,
    required this.registering,
    required this.onCopy,
    this.missingHint = true,
  });

  final String? id;

  /// Whether the ID is on its way, which reads differently from "none".
  final bool registering;
  final Future<void> Function(String text, String message) onCopy;

  /// Whether, without an ID, a line says how to get one.
  final bool missingHint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final id = this.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.homeYourId.toUpperCase(),
          style: text.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
        ),
        const SizedBox(height: KdTokens.s4),
        if (id != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  label: '${l.homeYourId}: $id',
                  child: SelectableText(
                    groupDigits(id),
                    maxLines: 1,
                    onTap: () => onCopy(id, l.homeIdCopied),
                    style: monoStyle(
                      context,
                      size: 34,
                      weight: FontWeight.w600,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
              KdCopyButton(
                text: () => id,
                tooltip: l.homeIdCopy,
                copiedTooltip: l.actionCopied,
              ),
            ],
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                registering ? l.homeIdRegistering : l.homeIdMissing,
                style: text.headlineSmall!.copyWith(color: t.textTertiary),
              ),
              if (missingHint) ...[
                const SizedBox(height: KdTokens.s4),
                Text(
                  l.homeIdMissingHint,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

/// The state of the connection to the server as one short line: a pill, and
/// the small buttons that fit the state. Every state has the same height, so
/// the card does not move when the state changes.
class ServerStatusLine extends StatelessWidget {
  const ServerStatusLine({
    super.key,
    required this.kind,
    required this.hasServer,
    this.retryScheduled = false,
    this.actions = true,
  });

  final ServerStatusKind kind;
  final bool hasServer;

  /// While connecting: whether the next automatic try is already scheduled.
  final bool retryScheduled;

  /// Whether the buttons that act on this app's own server connection are
  /// there. Off where the line only reports what the background service sees.
  final bool actions;

  static const _buttonHeight = 28.0;

  ButtonStyle _buttonStyle(KdTokens t, {Color? color}) => TextButton.styleFrom(
    minimumSize: const Size(0, _buttonHeight),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    foregroundColor: color,
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final client = KubeDeskClient.instance;
    final reconnect = hasServer && kind == ServerStatusKind.connecting;
    final failed = hasServer && kind == ServerStatusKind.error;
    final needsSettings = !hasServer || kind == ServerStatusKind.offline || failed;
    return ConstrainedBox(
      key: const ValueKey('home-server-status'),
      constraints: const BoxConstraints(minHeight: _buttonHeight),
      child: Wrap(
        spacing: KdTokens.s8,
        runSpacing: KdTokens.s4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _pill(l, t),
          // Only while waiting for the next automatic try: a quiet way to go now.
          if (actions && reconnect && retryScheduled)
            TextButton(
              key: const ValueKey('home-server-retry-now'),
              style: _buttonStyle(t, color: t.textSecondary),
              onPressed: () => unawaited(client.reconnectServer()),
              child: Text(l.homeServerRetryNow),
            ),
          if (actions && failed)
            TextButton(
              key: const ValueKey('home-server-retry'),
              style: _buttonStyle(t),
              onPressed: () => unawaited(client.reconnectServer()),
              child: Text(l.actionRetry),
            ),
          if (actions && needsSettings)
            TextButton(
              style: _buttonStyle(t),
              onPressed: HomeNavigation.openSettings,
              child: Text(l.homeServerSettings),
            ),
        ],
      ),
    );
  }

  Widget _pill(AppLocalizations l, KdTokens t) {
    if (!hasServer) {
      return KdStatusPill(label: l.homeServerNotSet, tone: KdTone.neutral);
    }
    return switch (kind) {
      ServerStatusKind.online => KdStatusPill(label: l.homeServerOnline, tone: KdTone.success),
      ServerStatusKind.connecting => _ReconnectingPill(label: l.homeServerConnecting),
      ServerStatusKind.offline => KdStatusPill(label: l.homeServerOffline, tone: KdTone.neutral),
      ServerStatusKind.error => KdStatusPill(label: l.homeServerError, tone: KdTone.danger),
    };
  }
}

/// Shaped like [KdStatusPill], with a small spinner where the dot is.
class _ReconnectingPill extends StatelessWidget {
  const _ReconnectingPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = KdTone.warning.foreground(t);
    return Container(
      key: const ValueKey('home-server-reconnecting'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: KdTone.warning.background(t),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 12,
            child: CircularProgressIndicator(strokeWidth: 1.5, color: fg),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}
