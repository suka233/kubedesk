import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/format.dart';
import '../../util/labels.dart';
import '../host/share_dialog.dart';
import '../install/install_entries.dart';
import '../onboarding/permission_guide.dart';
import '../settings/device_name_editor.dart';
import '../settings/fixed_password_dialog.dart';
import '../settings/unattended_wizard.dart';
import 'home_navigation.dart';
import 'home_styles.dart';
import 'server_error_note.dart';
import 'server_retry_note.dart';

/// "This device": identity, server status and the host-side credentials.
class DeviceCard extends StatefulWidget {
  const DeviceCard({super.key});

  @override
  State<DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<DeviceCard> with SingleTickerProviderStateMixin {
  final KubeDeskClient _client = KubeDeskClient.instance;
  late final AnimationController _spin;
  bool _otpVisible = false;
  SystemPermissionStatus? _permissions;
  StreamSubscription<SystemPermissionStatus>? _permissionSub;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));
    _permissionSub = _client.systemPermissions.listen((p) {
      if (mounted) setState(() => _permissions = p);
    });
    unawaited(
      _client.checkSystemPermissions().then((p) {
        if (mounted) setState(() => _permissions = p);
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_permissionSub?.cancel());
    _spin.dispose();
    super.dispose();
  }

  Future<void> _refreshOtp() async {
    unawaited(_spin.forward(from: 0));
    await _client.refreshOneTimePassword();
    if (mounted) setState(() {});
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showKdToast(context, message);
  }

  Future<void> _editFixedPassword() async {
    await showFixedPasswordDialog(context);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final panel = _client.hostPanel;
    if (panel == null) return _card(context, HostServiceConnection.notRunning);
    // The card follows the background service: while it serves another login the
    // ID and password are not this app's to show.
    return StreamBuilder<HostServiceConnection>(
      initialData: panel.hostServiceConnection,
      stream: panel.hostServiceConnectionChanges,
      builder: (context, snapshot) => _card(context, snapshot.data ?? panel.hostServiceConnection),
    );
  }

  Widget _card(BuildContext context, HostServiceConnection connection) {
    if (connection.controllerOnly) {
      return KdCard(
        padding: const EdgeInsets.all(KdTokens.s24),
        child: Column(
          key: const ValueKey('device-card-service-elsewhere'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DeviceHeader(client: _client, onRenamed: () => setState(() {})),
            const SizedBox(height: KdTokens.s16),
            if (connection == HostServiceConnection.starting)
              const _ServiceStarting()
            else
              const _ServiceElsewhereNote(),
          ],
        ),
      );
    }
    final permissions = _permissions;
    final missing = permissions != null && !permissions.allGranted;
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (missing) ...[
            KdBanner(
              tone: KdTone.warning,
              title: context.l10n.homePermissionTitle,
              message: context.l10n.homePermissionBody,
              actions: [
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(64, KdTokens.compactControlHeight),
                  ),
                  onPressed: () => showPermissionGuideDialog(context),
                  child: Text(context.l10n.homePermissionAction),
                ),
              ],
            ),
            const SizedBox(height: KdTokens.s20),
          ],
          // The background registration publishes the ID and the one-time
          // password together, so both follow the status.
          StreamBuilder<ServerStatus>(
            initialData: _client.currentServerStatus,
            stream: _client.serverStatus,
            builder: (context, snapshot) {
              final status = snapshot.data ?? const ServerStatus.offline();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Identity(
                    client: _client,
                    status: status,
                    onCopyId: _copy,
                    onRenamed: () => setState(() {}),
                  ),
                  const SizedBox(height: KdTokens.s24),
                  _OtpBlock(
                    password: _client.oneTimePassword,
                    visible: _otpVisible,
                    spin: _spin,
                    onToggle: () => setState(() => _otpVisible = !_otpVisible),
                    onRefresh: _refreshOtp,
                    onCopy: () => _copy(_client.oneTimePassword, context.l10n.homeOtpCopied),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: KdTokens.s8),
          const Divider(),
          KdSettingRow(
            title: context.l10n.homeFixedPassword,
            leading: Icon(
              _client.hasFixedPassword ? Icons.lock_rounded : Icons.lock_open_rounded,
              size: 18,
              color: _client.hasFixedPassword ? context.kd.success : context.kd.textTertiary,
            ),
            subtitle: _client.hasFixedPassword
                ? context.l10n.homeFixedPasswordSet
                : context.l10n.homeFixedPasswordNotSet,
            trailing: OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(64, KdTokens.compactControlHeight),
              ),
              onPressed: _editFixedPassword,
              child: Text(
                _client.hasFixedPassword
                    ? context.l10n.homeFixedPasswordChange
                    : context.l10n.homeFixedPasswordSetUp,
              ),
            ),
          ),
          const Divider(),
          if (_client is ConnectTargets) const UnattendedHomeRow(),
          if (_client is ClientAssistance) ...[
            KdSettingRow(
              title: context.l10n.hostShareRowTitle,
              leading: Icon(
                Icons.person_add_alt_1_outlined,
                size: 18,
                color: context.kd.textTertiary,
              ),
              subtitle: context.l10n.hostShareRowHint,
              trailing: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(64, KdTokens.compactControlHeight),
                ),
                onPressed: () => unawaited(showGuestShareDialog(context)),
                child: Text(context.l10n.hostShareRowButton),
              ),
            ),
            const Divider(),
          ],
          _FingerprintRow(fingerprint: _client.localDevice.fingerprint),
        ],
      ),
    );
  }
}

/// Device name, platform, server status pill and the big ID.
class _Identity extends StatelessWidget {
  const _Identity({
    required this.client,
    required this.status,
    required this.onCopyId,
    required this.onRenamed,
  });

  final KubeDeskClient client;
  final ServerStatus status;
  final Future<void> Function(String text, String message) onCopyId;
  final VoidCallback onRenamed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final device = client.localDevice;
    final id = device.id ?? status.deviceId;
    final hasServer = SettingsController.instance.value.serverAddress.isNotEmpty;
    final registering = id == null && status.kind == ServerStatusKind.connecting;
    final retryReason = hasServer ? serverRetryReason(status) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DeviceHeader(client: client, onRenamed: onRenamed),
        const SizedBox(height: KdTokens.s12),
        _ServerStatusLine(status: status, hasServer: hasServer),
        if (client.hostPanel case final panel?) _HostBackendNote(panel: panel),
        const PortableInstallNote(),
        if (hasServer && status.kind == ServerStatusKind.error) ...[
          const SizedBox(height: KdTokens.s8),
          ServerErrorNote(status: status),
        ] else if (retryReason != null) ...[
          // Still trying, but the server keeps turning this computer away: say so, not just
          // "reconnecting".
          const SizedBox(height: KdTokens.s8),
          ServerRetryNote(reason: retryReason),
        ],
        const SizedBox(height: KdTokens.s24),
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
                    onTap: () => onCopyId(id, l.homeIdCopied),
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
              const SizedBox(height: KdTokens.s4),
              Text(
                l.homeIdMissingHint,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
          ),
      ],
    );
  }
}

/// The icon, name and platform of this computer, with the rename button.
class _DeviceHeader extends StatelessWidget {
  const _DeviceHeader({required this.client, required this.onRenamed});

  final KubeDeskClient client;
  final VoidCallback onRenamed;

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
                device.name,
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
        if (client is ConnectTargets)
          KdIconButton(
            key: const ValueKey('home-rename-device'),
            icon: Icons.edit_outlined,
            tooltip: l.settingsDeviceNameEditTip,
            onPressed: () async {
              if (await showDeviceNameDialog(context)) onRenamed();
            },
          ),
      ],
    );
  }
}

/// The state of the connection to the server as one short line: a pill, and
/// the small buttons that fit the state. Every state has the same height, so
/// the card does not move when the state changes.
class _ServerStatusLine extends StatelessWidget {
  const _ServerStatusLine({required this.status, required this.hasServer});

  final ServerStatus status;
  final bool hasServer;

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
    final reconnect = hasServer && status.kind == ServerStatusKind.connecting;
    final failed = hasServer && status.kind == ServerStatusKind.error;
    final needsSettings = !hasServer || status.kind == ServerStatusKind.offline || failed;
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
          if (reconnect && status.retryAt != null)
            TextButton(
              key: const ValueKey('home-server-retry-now'),
              style: _buttonStyle(t, color: t.textSecondary),
              onPressed: () => unawaited(client.reconnectServer()),
              child: Text(l.homeServerRetryNow),
            ),
          if (failed)
            TextButton(
              key: const ValueKey('home-server-retry'),
              style: _buttonStyle(t),
              onPressed: () => unawaited(client.reconnectServer()),
              child: Text(l.actionRetry),
            ),
          if (needsSettings)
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
    return switch (status.kind) {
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

/// While the background service starts: a spinner and one short line.
class _ServiceStarting extends StatelessWidget {
  const _ServiceStarting();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      key: const ValueKey('device-card-service-starting'),
      children: [
        SizedBox.square(
          dimension: 14,
          child: CircularProgressIndicator(strokeWidth: 1.5, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            context.l10n.hostServiceStarting,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// Says why the ID and password are not here: the background service hosts this
/// computer for whoever is signed in at it, and this is another login. "Learn
/// more" unfolds a second paragraph in place.
class _ServiceElsewhereNote extends StatefulWidget {
  const _ServiceElsewhereNote();

  @override
  State<_ServiceElsewhereNote> createState() => _ServiceElsewhereNoteState();
}

class _ServiceElsewhereNoteState extends State<_ServiceElsewhereNote> {
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Row(
      key: const ValueKey('device-card-service-note-elsewhere'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.verified_user_outlined, size: 18, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l.hostServiceOtherSessionTitle,
                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              const SizedBox(height: 2),
              Text(
                l.hostServiceOtherSessionBody,
                style: text.bodySmall!.copyWith(color: t.textSecondary),
              ),
              Reveal(
                show: _more,
                child: Padding(
                  padding: const EdgeInsets.only(top: KdTokens.s8),
                  child: Text(
                    l.hostServiceOtherSessionMore,
                    key: const ValueKey('device-card-service-more'),
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('device-card-service-toggle'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.only(right: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() => _more = !_more),
                icon: Icon(
                  _more ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 18,
                ),
                label: Text(_more ? l.hostServiceLearnLess : l.hostServiceLearnMore),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A quiet line saying that the background service hosts this computer, so
/// the sign-in screen and administrator windows can be controlled too. Shown
/// only while the service does the hosting.
class _HostBackendNote extends StatelessWidget {
  const _HostBackendNote({required this.panel});

  final HostPanel panel;

  @override
  Widget build(BuildContext context) => StreamBuilder<HostBackend>(
    initialData: panel.hostBackend,
    stream: panel.hostBackendChanges,
    builder: (context, snapshot) {
      if ((snapshot.data ?? panel.hostBackend) != HostBackend.service) {
        return const SizedBox.shrink();
      }
      final t = context.kd;
      return Padding(
        padding: const EdgeInsets.only(top: KdTokens.s8),
        child: Row(
          key: const ValueKey('device-card-service-note'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.verified_user_outlined, size: 14, color: t.textTertiary),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                context.l10n.hostBackendService,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall!.copyWith(color: t.textTertiary, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// One-time password with show/hide, refresh and copy.
class _OtpBlock extends StatelessWidget {
  const _OtpBlock({
    required this.password,
    required this.visible,
    required this.spin,
    required this.onToggle,
    required this.onRefresh,
    required this.onCopy,
  });

  final String password;
  final bool visible;
  final Animation<double> spin;
  final VoidCallback onToggle;
  final VoidCallback onRefresh;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.homeOtpLabel.toUpperCase(),
          style: text.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
        ),
        const SizedBox(height: KdTokens.s8),
        Container(
          padding: const EdgeInsets.only(left: KdTokens.s16, right: KdTokens.s8),
          height: 52,
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            border: Border.all(color: t.outline),
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  label: l.homeOtpLabel,
                  value: visible ? password : null,
                  child: ExcludeSemantics(
                    excluding: !visible,
                    child: Text(
                      visible ? password : '•' * password.length,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(
                        context,
                        size: visible ? 22 : 20,
                        weight: FontWeight.w600,
                        letterSpacing: visible ? 3 : 4,
                      ),
                    ),
                  ),
                ),
              ),
              KdIconButton(
                icon: visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                tooltip: visible ? l.homeOtpHide : l.homeOtpShow,
                onPressed: onToggle,
              ),
              RotationTransition(
                turns: Tween<double>(begin: 0, end: 1).animate(
                  CurvedAnimation(parent: spin, curve: Curves.easeOutCubic),
                ),
                child: KdIconButton(
                  icon: Icons.refresh_rounded,
                  tooltip: l.homeOtpRefresh,
                  onPressed: onRefresh,
                ),
              ),
              KdIconButton(
                icon: Icons.copy_rounded,
                tooltip: l.homeOtpCopy,
                onPressed: onCopy,
              ),
            ],
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        Text(l.homeOtpHelp, style: text.bodySmall!.copyWith(color: t.textTertiary)),
      ],
    );
  }
}

/// The device fingerprint, for comparing with what the other side shows.
class _FingerprintRow extends StatelessWidget {
  const _FingerprintRow({required this.fingerprint});

  final String fingerprint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final groups = fingerprint.split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
    final half = (groups.length / 2).ceil();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.fingerprint_rounded, size: 18, color: t.textTertiary),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.homeFingerprint,
                  style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                for (final row in [groups.take(half).join('  '), groups.skip(half).join('  ')])
                  if (row.isNotEmpty)
                    SelectableText(
                      row,
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textTertiary,
                      ),
                    ),
              ],
            ),
          ),
          KdCopyButton(
            text: () => fingerprint,
            tooltip: l.homeFingerprintCopy,
            copiedTooltip: l.actionCopied,
          ),
        ],
      ),
    );
  }
}
