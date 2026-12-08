import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_display_note.dart';
import 'host_session_widgets.dart';

/// The sessions among [sessions] whose controller uses one app of this computer
/// in a window of its own (a remote app), in their order.
List<HostSessionInfo> appViewSessionsAmong(Iterable<HostSessionInfo> sessions) => [
  for (final s in sessions)
    if (s.appView != null) s,
];

/// Says that a controller uses one app of this computer in a window of its own,
/// so that the windows of the app were moved onto a screen nobody here looks at,
/// and ends it with one press. It stays for as long as the app is in use,
/// wherever the controller's window is shown. With [slim] it is one line for the
/// bar.
class HostAppViewNote extends StatefulWidget {
  const HostAppViewNote({
    super.key,
    required this.client,
    required this.info,
    this.height,
    this.slim = false,
  });

  final KubeDeskClient client;
  final HostSessionInfo info;

  /// A fixed height, where the window around it is sized by it.
  final double? height;
  final bool slim;

  @override
  State<HostAppViewNote> createState() => _HostAppViewNoteState();
}

class _HostAppViewNoteState extends State<HostAppViewNote> {
  bool _ending = false;

  Future<void> _end() async {
    final access = widget.client.hostAppViewAccess;
    if (_ending || access == null) return;
    setState(() => _ending = true);
    try {
      await access.endHostAppView(widget.info.sessionId);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostAppViewEndFailed);
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.info.appView;
    if (shown == null) return const SizedBox.shrink();
    final l = context.l10n;
    final name = hostControllerName(l, widget.info);
    final sessionId = widget.info.sessionId;
    return HostDisplayNote(
      noteKey: ValueKey('host-app-view-note-$sessionId'),
      title: l.hostAppViewTitle(shown.appName),
      body: l.hostAppViewBody(name, shown.width, shown.height),
      slimLine: l.hostAppViewSlim(shown.appName, shown.width, shown.height, name),
      icon: Icons.web_asset_rounded,
      endKey: ValueKey('host-app-view-end-$sessionId'),
      endLabel: widget.client.hostAppViewAccess == null ? null : l.hostAppViewEnd,
      onEnd: _ending ? null : () => unawaited(_end()),
      height: widget.height,
      slim: widget.slim,
    );
  }
}
