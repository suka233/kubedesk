import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'workspace_controller.dart';

/// Measures the area the window picture gets (what is left of the page after
/// the system bars, the bar above the picture and the toolbar) and tells the
/// [controller] whenever it changes, in physical pixels. Rate limiting and
/// sending are the controller's business.
class WorkspaceViewport extends StatefulWidget {
  const WorkspaceViewport({super.key, required this.controller, required this.child});

  final WorkspaceController controller;
  final Widget child;

  @override
  State<WorkspaceViewport> createState() => _WorkspaceViewportState();
}

class _WorkspaceViewportState extends State<WorkspaceViewport> {
  WorkspaceScreen? _seen;

  static bool _same(WorkspaceScreen a, WorkspaceScreen b) =>
      a.width == b.width &&
      a.height == b.height &&
      a.scale == b.scale &&
      a.orientation == b.orientation;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.devicePixelRatioOf(context);
    final orientation = MediaQuery.orientationOf(context) == Orientation.portrait
        ? WorkspaceOrientation.portrait
        : WorkspaceOrientation.landscape;
    return LayoutBuilder(
      builder: (context, constraints) {
        final screen = WorkspaceScreen(
          width: (constraints.maxWidth * scale).round(),
          height: (constraints.maxHeight * scale).round(),
          scale: scale,
          orientation: orientation,
        );
        final seen = _seen;
        if (screen.width > 0 && screen.height > 0 && (seen == null || !_same(seen, screen))) {
          _seen = screen;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.controller.viewportChanged(screen);
          });
        }
        return widget.child;
      },
    );
  }
}
