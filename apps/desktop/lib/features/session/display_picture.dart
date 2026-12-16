import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'display_text.dart';

/// The picture of one display of a session, filling its parent: the native
/// texture of the display, or its frames where there is none. It can show a
/// failure in the space of the picture.
class DisplayPicture extends StatefulWidget {
  const DisplayPicture({
    super.key,
    required this.session,
    required this.displayId,
    this.showFailure = true,
    this.keepLastFrameOnFailure = false,
    this.failureText = displayFailureText,
    this.presentedTextureId,
    this.fallbackTextureId,
  });

  final RemoteSession session;
  final int displayId;

  /// The desktop texture can keep showing its last frame during a texture handoff.
  final int? fallbackTextureId;

  /// Whether a failure of the display is told over the picture. A second copy of the
  /// picture that only lends its pixels (to paint over what is black in a corner) does
  /// not tell it again.
  final bool showFailure;

  /// Leaves a previously presented picture visible after a failure.
  final bool keepLastFrameOnFailure;

  /// Formats a stream failure for the surface shown by this picture.
  final String Function(AppLocalizations, String) failureText;
  final int? presentedTextureId;

  @override
  State<DisplayPicture> createState() => _DisplayPictureState();
}

class _Repaint extends ChangeNotifier {
  void fire() => notifyListeners();
}

class _DisplayPictureState extends State<DisplayPicture> {
  late SessionDisplayAccess _access;
  final _Repaint _frame = _Repaint();
  StreamSubscription<ui.Image>? _frames;
  StreamSubscription<Map<int, int>>? _textures;
  StreamSubscription<List<int>>? _subscriptions;
  StreamSubscription<void>? _presentation;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(DisplayPicture old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session ||
        old.displayId != widget.displayId ||
        old.fallbackTextureId != widget.fallbackTextureId) {
      _unbind();
      _bind();
    }
  }

  void _bind() {
    _access = widget.session.displayAccess!;
    _bindFrames();
    _textures = _access.displayTextureChanges.listen((_) => _rebuild());
    // Frames only exist while the display is subscribed.
    _subscriptions = _access.displaySubscriptionChanges.listen((_) {
      _bindFrames();
      _rebuild();
    });
    if (widget.session case final SessionFramePresentation live
        when widget.fallbackTextureId != null) {
      _presentation = live.framePresentationChanges.listen((_) => _rebuild());
    }
  }

  void _bindFrames() {
    unawaited(_frames?.cancel());
    _frames = _access.framesForDisplay(widget.displayId)?.listen((_) => _frame.fire());
  }

  void _unbind() {
    unawaited(_frames?.cancel());
    unawaited(_textures?.cancel());
    unawaited(_subscriptions?.cancel());
    unawaited(_presentation?.cancel());
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _unbind();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.fallbackTextureId;
    final hasPicture = switch (widget.session) {
      final SessionFramePresentation live when fallback != null =>
        live.hasPresentedFrame(displayId: widget.displayId) != false,
      _ => true,
    };
    final texture =
        widget.presentedTextureId ??
        (fallback != null && !hasPicture
            ? fallback
            : _access.textureIdForDisplay(widget.displayId) ?? fallback);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (texture != null)
          Texture(textureId: texture)
        else
          RepaintBoundary(
            child: CustomPaint(
              painter: _DisplayFramePainter(_access, widget.displayId, repaint: _frame),
            ),
          ),
        if (widget.showFailure)
          DisplayFailureLayer(
            session: widget.session,
            displayId: widget.displayId,
            recovered: _frame,
            failureText: widget.failureText,
            keepLastFrameOnFailure: widget.keepLastFrameOnFailure,
          ),
      ],
    );
  }
}

class _DisplayFramePainter extends CustomPainter {
  _DisplayFramePainter(this.access, this.displayId, {required Listenable repaint})
    : super(repaint: repaint);

  final SessionDisplayAccess access;
  final int displayId;

  @override
  void paint(Canvas canvas, Size size) {
    final image = access.latestFrameForDisplay(displayId);
    if (image == null) return;
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final scaled = (size.width - src.width).abs() > 0.5 || (size.height - src.height).abs() > 0.5;
    canvas.drawImageRect(
      image,
      src,
      Offset.zero & size,
      Paint()
        ..isAntiAlias = false
        ..filterQuality = scaled ? FilterQuality.medium : FilterQuality.none,
    );
  }

  @override
  bool shouldRepaint(_DisplayFramePainter old) =>
      old.access != access || old.displayId != displayId;
}

/// Covers its parent with the reason a display has no picture, from the moment
/// the session reports a failure for [displayId] until the display is
/// subscribed again or a picture of it arrives again (the session reports that
/// itself, and [recovered] for pictures that come as frames). Nothing while all
/// is well.
class DisplayFailureLayer extends StatefulWidget {
  const DisplayFailureLayer({
    super.key,
    required this.session,
    required this.displayId,
    this.recovered,
    this.failureText = displayFailureText,
    this.keepLastFrameOnFailure = false,
  });

  final RemoteSession session;
  final int displayId;

  /// Fires when a picture of the display arrived.
  final Listenable? recovered;

  /// Formats a stream failure for the surface covered by this layer.
  final String Function(AppLocalizations, String) failureText;

  /// Leaves a previously presented picture visible after a failure.
  final bool keepLastFrameOnFailure;

  @override
  State<DisplayFailureLayer> createState() => _DisplayFailureLayerState();
}

class _DisplayFailureLayerState extends State<DisplayFailureLayer> {
  StreamSubscription<DisplayStreamFailure>? _failures;
  StreamSubscription<int>? _recoveries;
  StreamSubscription<List<int>>? _subscriptions;
  String? _code;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(DisplayFailureLayer old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session || old.displayId != widget.displayId) {
      _unbind();
      _code = null;
      _bind();
    }
    if (old.recovered != widget.recovered) {
      old.recovered?.removeListener(_recover);
      widget.recovered?.addListener(_recover);
    }
  }

  void _bind() {
    widget.recovered?.addListener(_recover);
    final access = widget.session.displayAccess;
    if (access == null) return;
    _failures = access.displayFailures.listen((failure) {
      if (failure.displayId == widget.displayId && mounted) {
        setState(() => _code = failure.code);
      }
    });
    // The first frame after a failure, which the native texture shows without
    // any frame passing through Dart.
    _recoveries = access.displayRecoveries.listen((id) {
      if (id == widget.displayId) _recover();
    });
    _subscriptions = access.displaySubscriptionChanges.listen((ids) {
      if (!ids.contains(widget.displayId)) _recover();
    });
  }

  void _unbind() {
    widget.recovered?.removeListener(_recover);
    unawaited(_failures?.cancel());
    unawaited(_recoveries?.cancel());
    unawaited(_subscriptions?.cancel());
  }

  void _recover() {
    if (_code != null && mounted) setState(() => _code = null);
  }

  bool get _hasPicture {
    final session = widget.session;
    final display = widget.displayId;
    final hasPresentedFrame = switch (session) {
      final SessionFramePresentation presentation => presentation.hasPresentedFrame(
        displayId: display,
      ),
      _ => null,
    };
    return hasPresentedFrame == true ||
        session.displayAccess?.latestFrameForDisplay(display) != null;
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    if (code == null || (widget.keepLastFrameOnFailure && _hasPicture)) {
      return const SizedBox.shrink();
    }
    return DisplayMessage(
      key: ValueKey('display-failure-${widget.displayId}'),
      icon: Icons.error_outline_rounded,
      tone: KdTone.danger,
      text: widget.failureText(context.l10n, code),
    );
  }
}

/// A short message that stands where a display's picture would be: it covers
/// the area it is given and scales down to fit a small one.
class DisplayMessage extends StatelessWidget {
  const DisplayMessage({
    super.key,
    required this.icon,
    required this.text,
    this.tone = KdTone.neutral,
    this.action,
  });

  final IconData icon;
  final String text;
  final KdTone tone;

  /// A button under the text.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: ColoredBox(
        color: t.videoBackdrop,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(KdTokens.s12),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 28, color: tone.foreground(t)),
                    const SizedBox(height: KdTokens.s8),
                    Text(
                      text,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textPrimary),
                    ),
                    if (action != null) ...[const SizedBox(height: KdTokens.s12), action!],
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
