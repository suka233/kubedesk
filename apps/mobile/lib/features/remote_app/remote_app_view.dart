import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../workspace/workspace_widgets.dart';
import 'remote_app_size.dart';

/// Lays the picture out for an application while one is [shown], above the toolbar, and says
/// which size of screen fits there, also before there is an application.
///
/// The on-screen keyboard neither changes that size nor the picture: it lies over the lower part
/// of it, and whoever holds the picture moves what matters out from under it.
class RemoteAppViewport extends StatefulWidget {
  const RemoteAppViewport({
    super.key,
    required this.shown,
    required this.controls,
    required this.keyboard,
    required this.onSize,
    required this.child,
  });

  final bool shown;

  /// Height of the toolbar below the picture; zero while it is put away.
  final double controls;

  /// How much shorter the keyboard makes the page now.
  final double keyboard;
  final ValueChanged<MatchWindowSize> onSize;
  final Widget child;

  @override
  State<RemoteAppViewport> createState() => _RemoteAppViewportState();
}

class _RemoteAppViewportState extends State<RemoteAppViewport> {
  /// The page without a keyboard. The system bars may come and go with the keyboard, so while
  /// it is up only turning the phone counts.
  Size? _page;
  Size? _reported;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      var page = _page;
      if (page == null || widget.keyboard == 0 || page.width != constraints.maxWidth) {
        page = _page = Size(constraints.maxWidth, constraints.maxHeight + widget.keyboard);
      }
      final area = Size(page.width, page.height - widget.controls);
      if (area != _reported && area.width > 0 && area.height > 0) {
        _reported = area;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onSize(remoteAppSize(area, controls: widget.controls));
        });
      }
      if (!widget.shown) return widget.child;
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: area.height,
          maxHeight: area.height,
          child: widget.child,
        ),
      );
    },
  );
}

/// Covers the picture while the other computer opens [app].
class RemoteAppOpening extends StatelessWidget {
  const RemoteAppOpening({super.key, required this.app});

  final WorkspaceApp app;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ColoredBox(
      color: t.canvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(KdTokens.s24, KdTokens.s24, KdTokens.s24, 88),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RemoteAppIcon(app: app, size: 64),
              const SizedBox(height: KdTokens.s20),
              Text(
                l.remoteAppOpening(app.name),
                textAlign: TextAlign.center,
                style: text.titleMedium!.copyWith(color: t.textPrimary),
              ),
              const SizedBox(height: KdTokens.s8),
              Text(
                l.remoteAppOpeningHint,
                textAlign: TextAlign.center,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s20),
              const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The icon of an application, or its first letter.
class RemoteAppIcon extends StatelessWidget {
  const RemoteAppIcon({super.key, required this.app, this.size = 36});

  final WorkspaceApp app;
  final double size;

  @override
  Widget build(BuildContext context) => WorkspaceAppIcon(
    name: app.name,
    image: switch (app.iconPng) {
      final icon? => MemoryImage(icon),
      null => null,
    },
    size: size,
  );
}
