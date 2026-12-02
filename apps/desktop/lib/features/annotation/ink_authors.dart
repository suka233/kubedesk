import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../collaboration/collaboration_overlay.dart';
import '../collaboration/participant_style.dart';
import '../session/video_geometry.dart';
import 'shared_ink.dart';

/// How visible a name is, [since] the mark it belongs to ended (null while the
/// mark is still being drawn). It stays at full strength for a moment after the
/// last point and then fades. Where the system asks for less motion it does not
/// fade, it is gone when its time is up.
double inkNameOpacity(Duration? since, {required bool calm}) {
  if (since == null || since < SharedInkLive.nameStays) return 1;
  if (calm) return 0;
  final over = since - SharedInkLive.nameStays;
  if (over >= SharedInkLive.nameFade) return 0;
  return 1 - over.inMicroseconds / SharedInkLive.nameFade.inMicroseconds;
}

/// The name of whoever is drawing, next to the tip of their mark, in their
/// colour. It follows the mark while it is drawn, stays a moment after, and fades
/// away: it says who is drawing without hanging about over the picture. A mark
/// that was already there when this viewer joined has no name.
class InkAuthorTags extends StatefulWidget {
  const InkAuthorTags({
    super.key,
    required this.live,
    required this.layout,
    required this.displayId,
  });

  final SharedInkLive live;

  /// Where the picture of the display lies in this layer.
  final VideoLayout layout;

  /// The display this picture shows.
  final int? displayId;

  @override
  State<InkAuthorTags> createState() => _InkAuthorTagsState();
}

class _InkAuthorTagsState extends State<InkAuthorTags> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _tick());

  @override
  void initState() {
    super.initState();
    widget.live.authorChanges.addListener(_onAuthors);
    _sync();
  }

  @override
  void didUpdateWidget(InkAuthorTags old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) {
      old.live.authorChanges.removeListener(_onAuthors);
      widget.live.authorChanges.addListener(_onAuthors);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.live.authorChanges.removeListener(_onAuthors);
    _ticker.dispose();
    super.dispose();
  }

  void _onAuthors() {
    if (!mounted) return;
    _sync();
    setState(() {});
  }

  /// Runs the clock only while a name is waiting to fade or is fading.
  void _sync() {
    final waiting = widget.live.authors.any((a) => a.endedAt != null);
    if (waiting && !_ticker.isActive) {
      unawaited(_ticker.start());
    } else if (!waiting && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick() {
    widget.live.expireAuthors();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.live;
    final layout = widget.layout;
    if (layout.picture.isEmpty) return const SizedBox.shrink();
    final l = context.l10n;
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final now = live.now();
    final tags = <Widget>[];
    for (final author in live.authors) {
      if (author.displayId != widget.displayId) continue;
      final person = live.session.collaboration?.state.byId(author.participantId);
      if (person == null) continue;
      final ended = author.endedAt;
      final opacity = inkNameOpacity(ended == null ? null : now - ended, calm: calm);
      if (opacity <= 0) continue;
      final remote = layout.remote;
      final at = layout.toCanvas(
        Offset(
          author.at.dx * (remote.width - 1).clamp(0, double.infinity),
          author.at.dy * (remote.height - 1).clamp(0, double.infinity),
        ),
      );
      tags.add(
        _NameBeside(
          key: ValueKey('ink-author-${person.id}'),
          at: at,
          opacity: opacity,
          name: participantName(l, person),
          style: ParticipantStyle.of(context, person),
          bounds: layout.canvas,
        ),
      );
    }
    if (tags.isEmpty) return const SizedBox.shrink();
    // Drawn for the eye; the drawing itself is not read out.
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Stack(clipBehavior: Clip.none, children: tags),
      ),
    );
  }
}

/// A name on a small plate a little below and to the right of [at], or on the
/// other side of it where an edge of the picture is near.
class _NameBeside extends StatelessWidget {
  const _NameBeside({
    super.key,
    required this.at,
    required this.opacity,
    required this.name,
    required this.style,
    required this.bounds,
  });

  final Offset at;
  final double opacity;
  final String name;
  final ParticipantStyle style;
  final Size bounds;

  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    final flag = NameFlag.measure(context, name);
    final left = at.dx + _gap + flag.width > bounds.width && at.dx - _gap - flag.width >= 0;
    final up = at.dy + _gap + flag.height > bounds.height && at.dy - _gap - flag.height >= 0;
    return Positioned(
      left: left ? at.dx - _gap - flag.width : at.dx + _gap,
      top: up ? at.dy - _gap - flag.height : at.dy + _gap,
      child: Opacity(
        opacity: opacity,
        child: NameFlag(text: name, style: style),
      ),
    );
  }
}
