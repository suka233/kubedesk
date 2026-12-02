import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_session_widgets.dart';

/// The sessions among [sessions] whose controller has marks on this screen, in
/// their order.
List<HostSessionInfo> annotatingAmong(Iterable<HostSessionInfo> sessions) => [
  for (final s in sessions)
    if (s.annotation?.active ?? false) s,
];

/// Says that somebody draws on this screen, and offers the two things that can
/// be done about it: clear the whiteboard (they can go on drawing) or close
/// annotation (they cannot, until they connect again). Both act on every
/// controller at once, as the whiteboard is shared. With [slim] it is one line
/// for the bar.
class HostAnnotationNote extends StatefulWidget {
  const HostAnnotationNote({
    super.key,
    required this.access,
    required this.sessions,
    this.height,
    this.slim = false,
  });

  final HostAnnotationAccess access;

  /// The controllers that are drawing; at least one.
  final List<HostSessionInfo> sessions;

  /// A fixed height, where the window around it is sized by it.
  final double? height;
  final bool slim;

  @override
  State<HostAnnotationNote> createState() => _HostAnnotationNoteState();
}

class _HostAnnotationNoteState extends State<HostAnnotationNote> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostAnnotationFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final slim = widget.slim;
    final first = hostControllerName(l, widget.sessions.first);
    final others = widget.sessions.length - 1;
    final title = others == 0
        ? l.hostAnnotationTitle(first)
        : l.hostAnnotationTitleMany(first, others);
    final clear = Tooltip(
      message: l.hostAnnotationClearHint,
      child: OutlinedButton(
        key: const ValueKey('host-annotation-clear'),
        style: OutlinedButton.styleFrom(
          foregroundColor: t.accent,
          side: BorderSide(color: t.accent.withValues(alpha: 0.5)),
          minimumSize: Size(0, slim ? 26 : 32),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: text.labelMedium!.copyWith(fontWeight: FontWeight.w600),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: _busy ? null : () => unawaited(_run(widget.access.clearHostAnnotations)),
        child: Text(
          slim ? l.hostAnnotationClearShort : l.hostAnnotationClear,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
    final close = Tooltip(
      message: l.hostAnnotationCloseHint,
      child: TextButton(
        key: const ValueKey('host-annotation-close'),
        style: TextButton.styleFrom(
          foregroundColor: t.danger,
          minimumSize: Size(0, slim ? 26 : 32),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: text.labelMedium!.copyWith(fontWeight: FontWeight.w600),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: _busy ? null : () => unawaited(_run(widget.access.closeHostAnnotations)),
        child: Text(
          slim ? l.hostAnnotationCloseShort : l.hostAnnotationClose,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
    if (slim) {
      return Semantics(
        container: true,
        liveRegion: true,
        label: title,
        child: Row(
          key: const ValueKey('host-annotation-note'),
          children: [
            Icon(Icons.draw_rounded, size: 15, color: t.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: l.hostAnnotationHint,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelMedium!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            clear,
            const SizedBox(width: 2),
            close,
          ],
        ),
      );
    }
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$title. ${l.hostAnnotationHint}',
      child: Container(
        key: const ValueKey('host-annotation-note'),
        height: widget.height,
        padding: const EdgeInsets.fromLTRB(KdTokens.s12, 10, KdTokens.s12, 10),
        decoration: BoxDecoration(
          color: t.accentSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.accent.withValues(alpha: 0.4)),
        ),
        child: Column(
          mainAxisSize: widget.height == null ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const KdStatusDot(tone: KdTone.accent, pulse: true, size: 9),
                const SizedBox(width: KdTokens.s8),
                Icon(Icons.draw_rounded, size: 18, color: t.accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 33),
              child: Text(
                l.hostAnnotationHint,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
              ),
            ),
            if (widget.height != null) const Spacer() else const SizedBox(height: KdTokens.s8),
            Row(
              children: [
                Expanded(child: clear),
                const SizedBox(width: KdTokens.s8),
                Expanded(child: close),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
