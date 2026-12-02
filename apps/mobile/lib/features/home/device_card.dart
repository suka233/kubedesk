import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import '../../util/format.dart';
import '../../util/labels.dart';
import '../settings/device_name_sheet.dart';
import 'home_styles.dart';

/// "This device": its ID, the one-time password and the way into the
/// experimental host side. Shown on Android only (iOS cannot be controlled).
class DeviceCard extends StatefulWidget {
  const DeviceCard({super.key});

  @override
  State<DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<DeviceCard> with SingleTickerProviderStateMixin {
  final KubeDeskClient _client = KubeDeskClient.instance;
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  bool _otpVisible = false;

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _refreshOtp() async {
    unawaited(_spin.forward(from: 0));
    await _client.refreshOneTimePassword();
    if (mounted) setState(() {});
  }

  Future<void> _rename() async {
    await showDeviceNameSheet(context);
    if (mounted) setState(() {});
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showKdToast(context, message);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<ServerStatus>(
    initialData: _client.currentServerStatus,
    stream: _client.serverStatus,
    // The background registration changes the ID and the password after the
    // card was built, so everything is read again with each status.
    builder: (context, snapshot) =>
        _content(context, snapshot.data ?? const ServerStatus.offline()),
  );

  Widget _content(BuildContext context, ServerStatus status) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final device = _client.localDevice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(l.homeThisDevice),
        KdListGroup(
          children: [
            Padding(
              padding: const EdgeInsets.all(KdTokens.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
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
                      if (_client is ConnectTargets)
                        KdIconButton(
                          key: const ValueKey('device-rename'),
                          icon: Icons.edit_outlined,
                          tooltip: l.settingsDeviceNameEdit,
                          size: kdMinTouchTarget,
                          iconSize: 20,
                          onPressed: () => unawaited(_rename()),
                        ),
                    ],
                  ),
                  const SizedBox(height: KdTokens.s16),
                  _IdBlock(
                    id: device.id ?? status.deviceId,
                    registering: status.kind == ServerStatusKind.connecting,
                    onCopy: (id) => _copy(id, l.homeIdCopied),
                  ),
                  const SizedBox(height: KdTokens.s16),
                  _OtpBlock(
                    password: _client.oneTimePassword,
                    visible: _otpVisible,
                    spin: _spin,
                    onToggle: () => setState(() => _otpVisible = !_otpVisible),
                    onRefresh: _refreshOtp,
                    onCopy: () => _copy(_client.oneTimePassword, l.homeOtpCopied),
                  ),
                ],
              ),
            ),
            _HostEntryRow(onTap: () => unawaited(AppRoutes.openHostEntry(context))),
          ],
        ),
      ],
    );
  }
}

class _IdBlock extends StatelessWidget {
  const _IdBlock({required this.id, required this.registering, required this.onCopy});

  final String? id;
  final bool registering;
  final ValueChanged<String> onCopy;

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
            children: [
              Expanded(
                child: Semantics(
                  label: '${l.homeYourId}: $id',
                  excludeSemantics: true,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      groupDigits(id),
                      maxLines: 1,
                      style: monoStyle(
                        context,
                        size: 28,
                        weight: FontWeight.w600,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ),
              KdIconButton(
                icon: Icons.copy_rounded,
                tooltip: l.homeIdCopy,
                size: kdMinTouchTarget,
                iconSize: 20,
                onPressed: () => onCopy(id),
              ),
            ],
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                registering ? l.homeIdRegistering : l.homeIdMissing,
                style: text.titleLarge!.copyWith(color: t.textTertiary),
              ),
              const SizedBox(height: KdTokens.s4),
              Text(l.homeIdMissingHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
            ],
          ),
      ],
    );
  }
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
          padding: const EdgeInsets.only(left: KdTokens.s16, right: KdTokens.s4),
          constraints: const BoxConstraints(minHeight: 56),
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
                  excludeSemantics: true,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      visible ? password : '•' * password.length,
                      maxLines: 1,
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
                size: kdMinTouchTarget,
                iconSize: 20,
                onPressed: onToggle,
              ),
              RotationTransition(
                turns: Tween<double>(
                  begin: 0,
                  end: 1,
                ).animate(CurvedAnimation(parent: spin, curve: Curves.easeOutCubic)),
                child: KdIconButton(
                  icon: Icons.refresh_rounded,
                  tooltip: l.homeOtpRefresh,
                  size: kdMinTouchTarget,
                  iconSize: 20,
                  onPressed: onRefresh,
                ),
              ),
              KdIconButton(
                icon: Icons.copy_rounded,
                tooltip: l.homeOtpCopy,
                size: kdMinTouchTarget,
                iconSize: 20,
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

/// Row that opens the experimental host page; the badge sits next to the title
/// so a narrow row can wrap it instead of overflowing.
class _HostEntryRow extends StatelessWidget {
  const _HostEntryRow({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    // The group paints a solid surface; this Material keeps the ripple above it.
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: const ValueKey('host-entry'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
                  ),
                  child: Icon(Icons.screen_share_outlined, size: 20, color: t.textSecondary),
                ),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: KdTokens.s8,
                        runSpacing: KdTokens.s4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            l.homeHostEntryTitle,
                            style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w500),
                          ),
                          KdStatusPill(label: l.homeExperimental, tone: KdTone.warning, dot: false),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.homeHostEntrySubtitle,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s8),
                Icon(Icons.chevron_right_rounded, color: t.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
