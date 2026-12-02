import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// A light card over the picture, under the toolbar: how something that runs in
/// the background goes (a call, a request). Never a dialog, so the session
/// stays in use meanwhile. [tone] colours its border.
class SessionNoticeCard extends StatelessWidget {
  const SessionNoticeCard({
    super.key,
    required this.tone,
    required this.child,
    this.maxWidth = 440,
  });

  final KdTone tone;
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 8, 8),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: tone.foreground(t).withValues(alpha: 0.45)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

/// Fades a notice in and out. A notice that is not up is [child] null; give each
/// notice its own key so that a change from one to another cross-fades.
class SessionNoticeSwitcher extends StatelessWidget {
  const SessionNoticeSwitcher({super.key, required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: KdTokens.medium,
    switchInCurve: KdTokens.curve,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, -0.25), end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: child ?? const SizedBox.shrink(key: ValueKey('session-notice-none')),
  );
}
