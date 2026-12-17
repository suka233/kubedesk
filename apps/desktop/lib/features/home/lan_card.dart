import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../connect/connect_flow.dart';
import 'home_navigation.dart';
import 'home_styles.dart';

/// A fingerprint shortened for a hint line: the first two groups, or the first
/// eight characters when it is not grouped.
String shortFingerprint(String fingerprint) {
  final groups = fingerprint.trim().split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
  if (groups.length > 1) {
    final head = groups.take(2).join(' ');
    return groups.length > 2 ? '$head…' : head;
  }
  final single = groups.isEmpty ? '' : groups.first;
  return single.length > 8 ? '${single.substring(0, 8)}…' : single;
}

/// Devices found on the local network, with a scan button. Hidden when the
/// client has no network discovery.
class LanDevicesCard extends StatefulWidget {
  const LanDevicesCard({super.key, required this.gap});

  /// Space above the card, drawn only while the card shows something.
  final double gap;

  @override
  State<LanDevicesCard> createState() => LanDevicesCardState();
}

enum _Phase { idle, scanning, done, failed }

/// State of [LanDevicesCard]; [scan] is public so previews can start a scan.
class LanDevicesCardState extends State<LanDevicesCard> {
  _Phase _phase = _Phase.idle;
  List<LanDevice> _devices = const [];
  KdError? _error;

  /// Looks for devices (about two seconds). Does nothing while one runs.
  Future<void> scan() async {
    final client = KubeDeskClient.instance;
    if (_phase == _Phase.scanning || client is! ClientAssistance) return;
    setState(() {
      _phase = _Phase.scanning;
      _error = null;
    });
    try {
      final found = await client.assistance.discoverLan();
      if (!mounted) return;
      setState(() {
        _devices = found;
        _phase = _Phase.done;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is KdError ? e : KdError('unknown', '$e');
        _phase = _Phase.failed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (KubeDeskClient.instance is! ClientAssistance) return const SizedBox.shrink();
    final l = context.l10n;
    final scanning = _phase == _Phase.scanning;
    return Padding(
      padding: EdgeInsets.only(top: widget.gap),
      child: KdCard(
        padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s16, KdTokens.s8, KdTokens.s8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: KdTokens.s16, right: KdTokens.s8),
              child: KdSectionHeader(
                l.homeLanTitle.toUpperCase(),
                trailing: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: scanning ? null : scan,
                  icon: scanning
                      ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.radar_rounded, size: 16),
                  label: Text(
                    scanning
                        ? l.homeLanScanning
                        : (_phase == _Phase.idle ? l.homeLanScan : l.homeLanScanAgain),
                  ),
                ),
              ),
            ),
            _body(context),
            const _NearbyLink(),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    switch (_phase) {
      case _Phase.idle:
        return _Note(icon: Icons.wifi_find_rounded, text: l.homeLanIdleHint);
      case _Phase.scanning when _devices.isEmpty:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Note(icon: Icons.wifi_find_rounded, text: l.homeLanScanningHint),
            const Padding(
              padding: EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s12),
              child: KdProgressBar(value: null, height: 4),
            ),
          ],
        );
      case _Phase.failed:
        final unsupported = _error?.code == 'unsupported';
        return Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
          child: KdBanner(
            tone: KdTone.warning,
            title: l.homeLanErrorTitle,
            message: unsupported ? l.homeLanUnsupportedBody : l.homeLanErrorBody,
            actions: [
              if (!unsupported)
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                  ),
                  onPressed: scan,
                  child: Text(l.actionRetry),
                ),
            ],
          ),
        );
      case _Phase.done when _devices.isEmpty:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
          child: KdEmptyState(
            icon: Icons.devices_other_rounded,
            title: l.homeLanEmptyTitle,
            message: l.homeLanEmptyBody,
          ),
        );
      case _Phase.scanning || _Phase.done:
        return FocusTraversalGroup(
          child: Column(
            children: [
              for (final device in _devices)
                _LanRow(
                  key: ValueKey(device.id),
                  device: device,
                  onConnect: () => unawaited(ConnectFlow.runLan(context, device)),
                ),
            ],
          ),
        );
    }
  }
}

/// A line under the list that leads to casting, which is the other thing to do with a device
/// on this network.
class _NearbyLink extends StatelessWidget {
  const _NearbyLink();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s8, KdTokens.s4),
      child: Row(
        children: [
          Icon(Icons.cast_rounded, size: 16, color: t.textTertiary),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              l.nearbyLanHint,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ),
          TextButton(
            key: const ValueKey('lan-nearby-link'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: HomeNavigation.openNearby,
            child: Text(l.nearbyLanAction),
          ),
        ],
      ),
    );
  }
}

/// One quiet line with an icon, for the states without a list.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: t.textTertiary),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectIntent extends Intent {
  const _ConnectIntent();
}

class _LanRow extends StatefulWidget {
  const _LanRow({super.key, required this.device, required this.onConnect});

  final LanDevice device;
  final VoidCallback onConnect;

  @override
  State<_LanRow> createState() => _LanRowState();
}

class _LanRowState extends State<_LanRow> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final device = widget.device;
    final address = device.addresses.isEmpty ? '' : device.addresses.first;
    final more = device.addresses.length - 1;
    final active = _hovered || _focused;

    return ValueListenableBuilder<bool>(
      valueListenable: ConnectFlow.running,
      builder: (context, busy, _) => MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: FocusableActionDetector(
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          mouseCursor: busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter): _ConnectIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter): _ConnectIntent(),
            SingleActivator(LogicalKeyboardKey.space): _ConnectIntent(),
          },
          actions: {
            _ConnectIntent: CallbackAction<_ConnectIntent>(
              onInvoke: (_) {
                if (!busy) widget.onConnect();
                return null;
              },
            ),
          },
          child: Semantics(
            button: true,
            label: [device.name, address].where((s) => s.isNotEmpty).join(', '),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: busy ? null : widget.onConnect,
              child: AnimatedContainer(
                duration: KdTokens.fast,
                constraints: const BoxConstraints(minHeight: 60),
                padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 10),
                decoration: BoxDecoration(
                  color: active ? t.surfaceSunken : Colors.transparent,
                  borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                  border: Border.all(color: _focused ? t.accent : Colors.transparent, width: 1.5),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: t.accentSoft,
                        borderRadius: BorderRadius.circular(KdTokens.rControl),
                      ),
                      child: Icon(Icons.lan_outlined, size: 19, color: t.accent),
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
                            style: text.bodyLarge!.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Wrap(
                            spacing: KdTokens.s12,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (address.isNotEmpty)
                                Text(
                                  address,
                                  style: monoStyle(
                                    context,
                                    size: 12,
                                    weight: FontWeight.w400,
                                    color: t.textTertiary,
                                  ),
                                ),
                              if (more > 0)
                                Text(
                                  l.homeLanMoreAddresses(more),
                                  style: text.bodySmall!.copyWith(
                                    color: t.textTertiary,
                                    fontSize: 11.5,
                                  ),
                                ),
                              Tooltip(
                                message: l.homeLanFingerprintTip,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.fingerprint_rounded,
                                      size: 13,
                                      color: t.textTertiary,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      shortFingerprint(device.fingerprint),
                                      style: monoStyle(
                                        context,
                                        size: 11,
                                        weight: FontWeight.w400,
                                        color: t.textTertiary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      onPressed: busy ? null : widget.onConnect,
                      child: Text(l.homeLanConnect),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
