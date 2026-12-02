import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_display_note.dart';
import 'host_session_widgets.dart';

/// The sessions among [sessions] that own a virtual display, in their order.
List<HostSessionInfo> virtualDisplaySessionsAmong(Iterable<HostSessionInfo> sessions) => [
  for (final s in sessions)
    if (s.virtualDisplay != null) s,
];

/// Says that a controller works on a virtual display of this computer, which
/// the person sitting here cannot see, and removes it with one press. It stays
/// for as long as the display exists, wherever the controller's window is
/// shown. With [slim] it is one line for the bar.
class HostVirtualDisplayNote extends StatefulWidget {
  const HostVirtualDisplayNote({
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
  State<HostVirtualDisplayNote> createState() => _HostVirtualDisplayNoteState();
}

class _HostVirtualDisplayNoteState extends State<HostVirtualDisplayNote> {
  bool _removing = false;

  Future<void> _remove() async {
    final display = widget.info.virtualDisplay;
    final access = widget.client.hostVirtualDisplayAccess;
    if (_removing || display == null || access == null) return;
    setState(() => _removing = true);
    try {
      await access.removeHostVirtualDisplay(widget.info.sessionId, display.id);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostVirtualDisplayRemoveFailed);
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final display = widget.info.virtualDisplay;
    if (display == null) return const SizedBox.shrink();
    final l = context.l10n;
    final name = hostControllerName(l, widget.info);
    final sessionId = widget.info.sessionId;
    return HostDisplayNote(
      noteKey: ValueKey('host-virtual-display-note-$sessionId'),
      title: l.hostVirtualDisplayTitle(display.width, display.height),
      body: l.hostVirtualDisplayBody(name),
      slimLine: l.hostVirtualDisplaySlim(display.width, display.height, name),
      endKey: ValueKey('host-virtual-display-remove-$sessionId'),
      endLabel: widget.client.hostVirtualDisplayAccess == null ? null : l.hostVirtualDisplayRemove,
      onEnd: _removing ? null : () => unawaited(_remove()),
      height: widget.height,
      slim: widget.slim,
    );
  }
}
