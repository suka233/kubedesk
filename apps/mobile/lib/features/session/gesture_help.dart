import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart' show TouchMode;

/// Lists what each gesture does in each touch mode. The list of [first] comes
/// first (the mode in use).
Future<void> showGestureHelp(BuildContext context, {TouchMode first = TouchMode.touchpad}) {
  final l = context.l10n;
  return showKdSheet<void>(
    context,
    title: l.sessionHelpTitle,
    builder: (context) {
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      Widget group(String title, List<(String, String)> rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KdSectionHeader(title),
          KdListGroup(
            children: [
              for (final (gesture, action) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s16,
                    vertical: KdTokens.s12,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Text(
                          gesture,
                          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        flex: 5,
                        child: Text(
                          action,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      );
      final scrollBar = [
        (l.sessionGestureBarDrag, l.sessionActionBarDrag),
        (l.sessionGestureBarTap, l.sessionActionBarTap),
        (l.sessionGestureBarHold, l.sessionActionBarHold),
        (l.sessionGestureStick, l.sessionActionStick),
      ];
      final groups = {
        TouchMode.touchpad: group(l.sessionModeTouchpad, [
          (l.sessionGestureSlide, l.sessionActionMoveCursor),
          (l.sessionGestureTap, l.sessionActionLeftClickAtCursor),
          (l.sessionGestureDoubleTap, l.sessionActionDoubleClickAtCursor),
          (l.sessionGestureHold, l.sessionActionMagnifier),
          (l.sessionGestureHoldLift, l.sessionActionRightClickAtCursor),
          (l.sessionGestureHoldSlide, l.sessionActionDragAtCursor),
          (l.sessionGestureTwoSlide, l.sessionActionMovePicture),
          (l.sessionGesturePinch, l.sessionActionZoom),
          (l.sessionGestureTwoTap, l.sessionActionFitPicture),
          ...scrollBar,
        ]),
        TouchMode.direct: group(l.sessionModeDirect, [
          (l.sessionGestureTap, l.sessionActionLeftClickHere),
          (l.sessionGestureDoubleTap, l.sessionActionDoubleClickHere),
          (l.sessionGestureHold, l.sessionActionRightClick),
          (l.sessionGestureSlide, l.sessionActionPanPicture),
          (l.sessionGestureTwoSlide, l.sessionActionScrollOrMove),
          (l.sessionGesturePinch, l.sessionActionZoom),
          (l.sessionGestureTwoTap, l.sessionActionRightClick),
          ...scrollBar,
        ]),
      };
      final order = [first, ...TouchMode.values.where((m) => m != first)];
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        children: [
          for (final (i, mode) in order.indexed) ...[
            if (i > 0) const SizedBox(height: KdTokens.s16),
            groups[mode]!,
          ],
        ],
      );
    },
  );
}
