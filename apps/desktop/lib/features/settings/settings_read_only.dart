import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/host_support.dart';

// On a Linux desktop the background service keeps the settings for being
// controlled, and it lets only an administrator of the computer change them
// (a member of sudo, admin or wheel). Anybody else signed in at the computer
// sees them as they are, and is told why they do not respond.

/// Builds with whether the Linux service, which hosts this computer now, lets
/// this sign-in only look. False everywhere else, and until the service has
/// answered. Rebuilds when the service starts or stops, so what it shows also
/// follows that.
class ServiceReadOnlyBuilder extends StatefulWidget {
  const ServiceReadOnlyBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, bool readOnly) builder;

  @override
  State<ServiceReadOnlyBuilder> createState() => _ServiceReadOnlyBuilderState();
}

class _ServiceReadOnlyBuilderState extends State<ServiceReadOnlyBuilder> {
  StreamSubscription<HostBackend>? _backend;
  bool _readOnly = false;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void initState() {
    super.initState();
    if (!isLinuxDesktop(_client)) return;
    _backend = _client.hostPanel?.hostBackendChanges.listen((_) {
      if (mounted) setState(() {});
      unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_backend?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    var readOnly = false;
    // Only the service that hosts the computer keeps settings this app cannot change.
    if (linuxServiceOf(_client) == LinuxService.running) {
      try {
        readOnly = (await _client.desktopMaintenance?.hostServiceStatus())?.readOnly ?? false;
      } on Object {
        // Without an answer everything stays as it is; a refused change says why.
      }
    }
    if (mounted && readOnly != _readOnly) setState(() => _readOnly = readOnly);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _readOnly);
}

/// Settings that live in the service, as they look to a sign-in that may only
/// look: the values stay readable, nothing responds to a click or the keyboard.
/// Passes [child] through when [readOnly] is off.
class ReadOnlyScope extends StatelessWidget {
  const ReadOnlyScope({super.key, required this.readOnly, required this.child});

  final bool readOnly;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!readOnly) return child;
    return Opacity(
      opacity: 0.6,
      child: IgnorePointer(child: ExcludeFocus(child: child)),
    );
  }
}

/// The line that says why the settings under it cannot be changed here. Stands
/// at the top of the first section the service owns.
class ServiceReadOnlyNote extends StatelessWidget {
  const ServiceReadOnlyNote({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      key: const ValueKey('settings-service-read-only'),
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.lock_outline_rounded, size: 18, color: t.textTertiary),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              context.l10n.settingsServiceReadOnlyNote,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
