import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../app_view_picker.dart' show AppViewIcon;

/// How long a window may wait for its first picture before the cover says that the
/// other computer is slow.
const Duration kAppWindowSlowAfter = Duration(seconds: 3);

/// How long the cover takes to fade out when the first picture has come.
const Duration kAppWindowCoverFade = Duration(milliseconds: 240);

/// What a window of a remote app shows until its first picture has come, so that it is
/// not a black rectangle: the app's icon and name, and a thin bar that says something is
/// going on. It fills its parent, which is the window's view, and is drawn over the
/// picture's place.
///
/// - Waiting, the bar goes. After [slowAfter] without a picture a line says that the
///   other computer is slow; it does not take the bar away.
/// - With a [failure], the bar gives way to the reason and, with [onRetry], a button to
///   try again. When it is tried again ([failure] is null once more) the waiting begins
///   anew.
/// - With [pictureShown] the cover fades out and lets go of the pointer, and takes no
///   room in the tree when it is gone.
class AppWindowOpeningCover extends StatefulWidget {
  const AppWindowOpeningCover({
    super.key,
    required this.appName,
    required this.pictureShown,
    this.appIcon,
    this.windowTitle,
    this.failure,
    this.onRetry,
    this.slowAfter = kAppWindowSlowAfter,
  });

  /// The app's name, which the cover is mostly about.
  final String appName;
  final Uint8List? appIcon;

  /// The title of the window that is being opened, where it is known: it tells the
  /// windows of one app apart while several are on their way.
  final String? windowTitle;

  /// The first picture of the window has come.
  final bool pictureShown;

  /// Why the window could not be opened, as a sentence the person reads; empty where there
  /// is no reason to give. Not null is what makes the cover a failure.
  final String? failure;

  /// Tries to open the window again. Without it the failure has no button.
  final VoidCallback? onRetry;

  final Duration slowAfter;

  @override
  State<AppWindowOpeningCover> createState() => _AppWindowOpeningCoverState();
}

class _AppWindowOpeningCoverState extends State<AppWindowOpeningCover>
    with SingleTickerProviderStateMixin {
  /// One while the cover is all there, zero when it is gone.
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: kAppWindowCoverFade,
    value: widget.pictureShown ? 0 : 1,
  );
  Timer? _slowTimer;
  bool _slow = false;

  bool get _failed => widget.failure != null;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(AppWindowOpeningCover old) {
    super.didUpdateWidget(old);
    if (widget.pictureShown != old.pictureShown) {
      if (widget.pictureShown) {
        _fade.reverse();
      } else {
        _fade.forward();
      }
    }
    // A new wait begins where the picture is awaited again, or a failure is tried again.
    if (widget.pictureShown != old.pictureShown || (old.failure != null) != _failed) {
      _slow = false;
    }
    _syncTimer();
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    _fade.dispose();
    super.dispose();
  }

  /// The timer runs while a picture is awaited and nothing has failed.
  void _syncTimer() {
    if (widget.pictureShown || _failed) {
      _slowTimer?.cancel();
      _slowTimer = null;
      return;
    }
    if (_slow || _slowTimer != null) return;
    _slowTimer = Timer(widget.slowAfter, () {
      _slowTimer = null;
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    _fade.duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : kAppWindowCoverFade;
    return AnimatedBuilder(
      animation: _fade,
      builder: (context, child) => _fade.value == 0
          ? const SizedBox.shrink()
          : IgnorePointer(
              ignoring: widget.pictureShown,
              child: FadeTransition(opacity: _fade, child: child),
            ),
      child: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final title = widget.windowTitle?.trim() ?? '';
    final failure = widget.failure;
    return Semantics(
      container: true,
      liveRegion: true,
      label: failure == null
          ? l.appWindowOpeningLabel(widget.appName)
          : [l.appWindowOpeningFailed, failure].where((s) => s.isNotEmpty).join(': '),
      child: ColoredBox(
        key: const ValueKey('app-window-opening'),
        color: t.surface,
        // Centred, and scrolled where the window is too small for it (a long name, a
        // large text size) rather than cut.
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(KdTokens.s24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Opacity(
                    opacity: failure == null ? 1 : 0.55,
                    child: AppViewIcon(icon: widget.appIcon, name: widget.appName, size: 64),
                  ),
                  const SizedBox(height: KdTokens.s16),
                  Text(
                    widget.appName,
                    key: const ValueKey('app-window-opening-name'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: text.titleMedium,
                  ),
                  if (title.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      title,
                      key: const ValueKey('app-window-opening-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ],
                  const SizedBox(height: KdTokens.s20),
                  AnimatedSwitcher(
                    duration: KdTokens.medium,
                    switchInCurve: KdTokens.curve,
                    child: failure == null
                        ? _Waiting(slow: _slow, key: const ValueKey('waiting'))
                        : _Failed(
                            reason: failure,
                            onRetry: widget.onRetry,
                            key: const ValueKey('failed'),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bar, and under it, where the picture is late, the line that says why it is.
class _Waiting extends StatelessWidget {
  const _Waiting({super.key, required this.slow});

  final bool slow;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: const KdProgressBar(
            key: ValueKey('app-window-opening-bar'),
            value: null,
            height: 3,
          ),
        ),
        // The room of the line is kept where it is not there yet, so that the icon and the
        // name do not move when it comes.
        SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: KdTokens.medium,
              switchInCurve: KdTokens.curve,
              child: slow
                  ? Padding(
                      key: const ValueKey('app-window-opening-slow'),
                      padding: const EdgeInsets.only(top: KdTokens.s12),
                      child: Text(
                        l.appWindowOpeningSlow,
                        textAlign: TextAlign.center,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('app-window-opening-quiet')),
            ),
          ),
        ),
      ],
    );
  }
}

/// What the window could not do, why, and a way to try again.
class _Failed extends StatelessWidget {
  const _Failed({super.key, required this.reason, required this.onRetry});

  final String reason;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('app-window-opening-failed'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: t.danger),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                l.appWindowOpeningFailed,
                textAlign: TextAlign.center,
                style: text.titleSmall!.copyWith(color: t.danger),
              ),
            ),
          ],
        ),
        if (reason.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            reason,
            key: const ValueKey('app-window-opening-reason'),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ],
        if (onRetry != null) ...[
          const SizedBox(height: KdTokens.s16),
          OutlinedButton.icon(
            key: const ValueKey('app-window-opening-retry'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l.actionRetry),
          ),
        ],
      ],
    );
  }
}
