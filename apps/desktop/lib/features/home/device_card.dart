import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../host/share_dialog.dart';
import '../install/install_entries.dart';
import '../onboarding/permission_guide.dart';
import '../settings/fixed_password_dialog.dart';
import '../settings/settings_read_only.dart';
import '../settings/unattended_status.dart' show UnattendedReadiness;
import '../settings/unattended_wizard.dart';
import 'device_card_service.dart';
import 'device_identity.dart';
import 'home_styles.dart';
import 'host_support.dart';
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
  StreamSubscription<HostServiceConnection>? _connectionSub;
  StreamSubscription<WindowsHostStatus?>? _serviceStatusSub;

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
    // The card follows the background service: which sign-in it serves in full
    // changes without the app restarting, and what it shows with it.
    final panel = _client.hostPanel;
    _connectionSub = panel?.hostServiceConnectionChanges.listen((_) => _serviceChanged());
    _serviceStatusSub = panel?.hostServiceStatusChanges.listen((_) => _serviceChanged());
  }

  void _serviceChanged() {
    if (!mounted) return;
    setState(() {
      // Without the full panel there is no password on the card. One shown
      // before must not come back showing when the full panel does.
      if (_connection.controllerOnly) _otpVisible = false;
    });
  }

  HostServiceConnection get _connection =>
      _client.hostPanel?.hostServiceConnection ?? HostServiceConnection.notRunning;

  @override
  void dispose() {
    unawaited(_permissionSub?.cancel());
    unawaited(_connectionSub?.cancel());
    unawaited(_serviceStatusSub?.cancel());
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
  Widget build(BuildContext context) => _card(context, _connection);

  Widget _card(BuildContext context, HostServiceConnection connection) {
    final support = _client.hostSupport;
    // This computer only controls others: no ID, password or sharing to show,
    // only who it is, the state of the server and why it cannot be controlled.
    if (!support.canHost) return _controlOnlyCard(support);
    // While the service gives this sign-in less than the full panel, the ID and
    // password are not this app's to show; each case says what it can.
    if (connection.controllerOnly) {
      final status = _client.hostPanel?.hostServiceStatus;
      return KdCard(
        padding: const EdgeInsets.all(KdTokens.s24),
        child: connection == HostServiceConnection.readOnly && status != null
            ? ReadOnlyDeviceBody(client: _client, status: status, onCopyId: _copy)
            : Column(
                key: const ValueKey('device-card-service-elsewhere'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DeviceHeader(
                    client: _client,
                    canRename: connection != HostServiceConnection.readOnly,
                    onRenamed: () => setState(() {}),
                  ),
                  const SizedBox(height: KdTokens.s16),
                  if (connection == HostServiceConnection.otherSession)
                    const ServiceElsewhereNote()
                  else
                    // Starting, or read-only while the first public status is on its way.
                    const ServiceStarting(),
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
                    support: support,
                    onCopyId: _copy,
                    onRenamed: () => setState(() {}),
                  ),
                  const SizedBox(height: KdTokens.s24),
                  ServiceReadOnlyBuilder(
                    builder: (context, readOnly) => _OtpBlock(
                      password: _client.oneTimePassword,
                      visible: _otpVisible,
                      spin: _spin,
                      onToggle: () => setState(() => _otpVisible = !_otpVisible),
                      // A new password is the service's to make, for an administrator only.
                      onRefresh: readOnly ? null : _refreshOtp,
                      onCopy: () => _copy(_client.oneTimePassword, context.l10n.homeOtpCopied),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: KdTokens.s8),
          const Divider(),
          ServiceReadOnlyBuilder(
            builder: (context, readOnly) {
              final l = context.l10n;
              final state = _client.hasFixedPassword
                  ? l.homeFixedPasswordSet
                  : l.homeFixedPasswordNotSet;
              return KdSettingRow(
                title: l.homeFixedPassword,
                leading: Icon(
                  _client.hasFixedPassword ? Icons.lock_rounded : Icons.lock_open_rounded,
                  size: 18,
                  color: _client.hasFixedPassword ? context.kd.success : context.kd.textTertiary,
                ),
                // Where the service lets only administrators change it, there is no button.
                subtitle: readOnly ? '$state ${l.homeAdminOnly}' : state,
                trailing: readOnly
                    ? const SizedBox.shrink()
                    : OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(64, KdTokens.compactControlHeight),
                        ),
                        onPressed: _editFixedPassword,
                        child: Text(
                          _client.hasFixedPassword
                              ? l.homeFixedPasswordChange
                              : l.homeFixedPasswordSetUp,
                        ),
                      ),
              );
            },
          ),
          const Divider(),
          // Unattended access is for the desktops that keep hosting with the window closed.
          if (_client is ConnectTargets && UnattendedReadiness.availableTo(_client))
            const UnattendedHomeRow(),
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

  /// The card of a computer that cannot be controlled: it keeps the name, the
  /// state of the server connection and the notes about that connection.
  Widget _controlOnlyCard(HostPlatformSupport support) => KdCard(
    padding: const EdgeInsets.all(KdTokens.s24),
    child: StreamBuilder<ServerStatus>(
      initialData: _client.currentServerStatus,
      stream: _client.serverStatus,
      builder: (context, snapshot) => _Identity(
        client: _client,
        status: snapshot.data ?? const ServerStatus.offline(),
        support: support,
        onCopyId: _copy,
        onRenamed: () => setState(() {}),
      ),
    ),
  );
}

/// Device name, platform, server status pill and the big ID. Where this
/// computer cannot be controlled there is no ID, and a note says why.
class _Identity extends StatelessWidget {
  const _Identity({
    required this.client,
    required this.status,
    required this.support,
    required this.onCopyId,
    required this.onRenamed,
  });

  final KubeDeskClient client;
  final ServerStatus status;
  final HostPlatformSupport support;
  final Future<void> Function(String text, String message) onCopyId;
  final VoidCallback onRenamed;

  @override
  Widget build(BuildContext context) {
    final id = client.localDevice.id ?? status.deviceId;
    final hasServer = SettingsController.instance.value.serverAddress.isNotEmpty;
    final registering = id == null && status.kind == ServerStatusKind.connecting;
    final retryReason = hasServer ? serverRetryReason(status) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DeviceHeader(client: client, onRenamed: onRenamed),
        const SizedBox(height: KdTokens.s12),
        ServerStatusLine(
          kind: status.kind,
          hasServer: hasServer,
          retryScheduled: status.retryAt != null,
        ),
        // The Linux note says what the service does there, in its own words.
        if (client.hostPanel case final panel? when !isLinuxDesktop(client))
          _HostBackendNote(panel: panel),
        if (support.level == HostSupportLevel.experimental) ...[
          const SizedBox(height: KdTokens.s12),
          ExperimentalHostNote(support: support),
        ],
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
        if (support.canHost) ...[
          const SizedBox(height: KdTokens.s24),
          DeviceIdBlock(id: id, registering: registering, onCopy: onCopyId),
        ] else ...[
          const SizedBox(height: KdTokens.s20),
          HostUnavailableNote(support: support),
        ],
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

  /// Null where this sign-in may not make a new password: the button is left out.
  final VoidCallback? onRefresh;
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
              if (onRefresh != null)
                RotationTransition(
                  turns: Tween<double>(begin: 0, end: 1).animate(
                    CurvedAnimation(parent: spin, curve: Curves.easeOutCubic),
                  ),
                  child: KdIconButton(
                    icon: Icons.refresh_rounded,
                    tooltip: l.homeOtpRefresh,
                    onPressed: onRefresh!,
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
