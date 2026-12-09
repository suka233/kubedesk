import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart' show Reveal;
import 'account_support.dart';
import 'devices_widgets.dart';

/// The line above the device list while this computer is not in it: a button
/// to add it, or the reason it is not (waiting for the server, owned by
/// another account, ...) with a retry where trying again can help. Draws
/// nothing while this computer is listed, and nothing while the background
/// service serves another login, which cannot add it.
class DeviceClaimRow extends StatefulWidget {
  const DeviceClaimRow({super.key, required this.devices, required this.onReload});

  /// The list on screen.
  final List<AccountDevice> devices;

  /// Reads the list again quietly.
  final VoidCallback onReload;

  @override
  State<DeviceClaimRow> createState() => _DeviceClaimRowState();
}

class _DeviceClaimRowState extends State<DeviceClaimRow> {
  AccountService? _account;
  StreamSubscription<DeviceClaimResult>? _results;
  StreamSubscription<HostServiceConnection>? _connection;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _account = accountServiceOrNull();
    _results = _account?.deviceClaimResults.listen((_) {
      if (mounted) setState(() {});
    });
    _connection = KubeDeskClient.instance.hostPanel?.hostServiceConnectionChanges.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_results?.cancel());
    unawaited(_connection?.cancel());
    super.dispose();
  }

  /// A computer that only controls others has no ID that others could connect to.
  bool get _cannotClaim =>
      !KubeDeskClient.instance.hostSupport.canHost ||
      (KubeDeskClient.instance.hostPanel?.hostServiceConnection.controllerOnly ?? false);

  Future<void> _add() async {
    final account = _account;
    if (account == null || _busy || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    setState(() => _busy = true);
    DeviceClaimResult result;
    try {
      result = await account.claimThisDevice();
    } on KdError {
      result = DeviceClaimResult.failed;
    }
    if (!mounted) {
      announceClaimResult(messenger, l, result);
      return;
    }
    setState(() => _busy = false);
    announceClaimResult(messenger, l, result, retry: () => unawaited(_add()));
    // The list is read again when the add finishes later; an account that
    // already owns this computer needs the list read now.
    if (result == DeviceClaimResult.alreadyOwned) widget.onReload();
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final listed = widget.devices.any((d) => d.isLocal);
    final result = account?.lastDeviceClaimResult;
    final show = account != null && !listed && !_cannotClaim;
    return Reveal(show: show, child: _row(context, result));
  }

  Widget _row(BuildContext context, DeviceClaimResult? result) {
    final l = context.l10n;
    final t = context.kd;
    // A service result that no longer applies (the user is at the computer now)
    // falls back to the plain button.
    final notice = result == DeviceClaimResult.serviceUnavailable
        ? null
        : claimNoticeFor(l, result);
    final hint = notice != null && result != DeviceClaimResult.added ? notice : null;
    if (hint == null) {
      return Padding(
        key: const ValueKey('device-claim-row'),
        padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('device-claim-add'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
            ),
            onPressed: _busy ? null : () => unawaited(_add()),
            icon: _busy ? const ButtonSpinner() : const Icon(Icons.add_rounded, size: 18),
            label: Text(l.deviceClaimAction),
          ),
        ),
      );
    }
    final waiting = result == DeviceClaimResult.pending;
    return Padding(
      key: const ValueKey('device-claim-row'),
      padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
      child: Semantics(
        liveRegion: true,
        container: true,
        child: Row(
          children: [
            Icon(
              waiting ? Icons.hourglass_empty_rounded : Icons.info_outline_rounded,
              size: 16,
              color: waiting ? t.textTertiary : t.warning,
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                hint.text,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
              ),
            ),
            if (hint.retry)
              TextButton(
                key: const ValueKey('device-claim-retry'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _busy ? null : () => unawaited(_add()),
                child: _busy ? const ButtonSpinner() : Text(l.actionRetry),
              ),
          ],
        ),
      ),
    );
  }
}
