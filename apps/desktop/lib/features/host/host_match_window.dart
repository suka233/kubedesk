import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_display_note.dart';
import 'host_session_widgets.dart';

/// The sessions among [sessions] whose controller has the screen of this
/// computer match its window, in their order.
List<HostSessionInfo> matchWindowSessionsAmong(Iterable<HostSessionInfo> sessions) => [
  for (final s in sessions)
    if (s.matchedDisplay != null) s,
];

/// Says that a controller has a virtual main screen of this computer match its
/// window, so that the windows here were moved onto it, and ends it with one
/// press. It stays for as long as the screen exists, wherever the controller's
/// window is shown. With [slim] it is one line for the bar.
class HostMatchWindowNote extends StatefulWidget {
  const HostMatchWindowNote({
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
  State<HostMatchWindowNote> createState() => _HostMatchWindowNoteState();
}

class _HostMatchWindowNoteState extends State<HostMatchWindowNote> {
  bool _ending = false;

  Future<void> _end() async {
    final access = widget.client.hostMatchWindowAccess;
    if (_ending || access == null) return;
    setState(() => _ending = true);
    try {
      await access.endHostMatchWindow(widget.info.sessionId);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostMatchWindowEndFailed);
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final display = widget.info.matchedDisplay;
    if (display == null) return const SizedBox.shrink();
    final l = context.l10n;
    final name = hostControllerName(l, widget.info);
    final sessionId = widget.info.sessionId;
    return HostDisplayNote(
      noteKey: ValueKey('host-match-window-note-$sessionId'),
      title: l.hostMatchWindowTitle(display.width, display.height),
      body: l.hostMatchWindowBody(name),
      slimLine: l.hostMatchWindowSlim(display.width, display.height, name),
      icon: Icons.aspect_ratio_rounded,
      endKey: ValueKey('host-match-window-end-$sessionId'),
      endLabel: widget.client.hostMatchWindowAccess == null ? null : l.hostMatchWindowEnd,
      onEnd: _ending ? null : () => unawaited(_end()),
      height: widget.height,
      slim: widget.slim,
    );
  }
}
