import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../home/home_navigation.dart';

/// Makes a row of the settings page the place `HomeNavigation.openSettings(at: item)` opens at:
/// the page scrolls to it and a soft marker settles on it for a moment, so that the eye lands
/// there. The row takes the request, so it fires once however often the page rebuilds.
///
/// A row inside a folded-away part of the page has to unfold it before it is built; the anchor
/// only scrolls to rows that exist.
class SettingsAnchor extends StatefulWidget {
  const SettingsAnchor({super.key, required this.item, required this.child});

  final SettingsItem item;
  final Widget child;

  @override
  State<SettingsAnchor> createState() => _SettingsAnchorState();
}

class _SettingsAnchorState extends State<SettingsAnchor> with SingleTickerProviderStateMixin {
  /// How far the marker reaches past the row, to the left and right.
  static const double _bleed = KdTokens.s12;

  late final AnimationController _glow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  /// Comes in quickly, holds long enough to be seen, then lets go slowly.
  late final Animation<double> _level = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(begin: 0.0, end: 1.0).chain(CurveTween(curve: Curves.easeOut)),
      weight: 10,
    ),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 30),
    TweenSequenceItem(
      tween: Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: Curves.easeIn)),
      weight: 60,
    ),
  ]).animate(_glow);

  bool _waiting = false;

  @override
  void initState() {
    super.initState();
    HomeNavigation.settingsTarget.addListener(_onTarget);
    // The page may have been opened just for this row.
    _check(entering: true);
  }

  @override
  void dispose() {
    HomeNavigation.settingsTarget.removeListener(_onTarget);
    _glow.dispose();
    super.dispose();
  }

  void _onTarget() => _check(entering: false);

  void _check({required bool entering}) {
    if (_waiting || HomeNavigation.settingsTarget.value != widget.item) return;
    _waiting = true;
    // Scrolling needs the layout of this frame.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _reveal(entering: entering))
      ..ensureVisualUpdate();
  }

  void _reveal({required bool entering}) {
    _waiting = false;
    if (!mounted || HomeNavigation.settingsTarget.value != widget.item) return;
    HomeNavigation.settingsTarget.value = null;
    // A page that is still sliding in shows up already in place; one that is open scrolls.
    final still = entering || MediaQuery.disableAnimationsOf(context);
    unawaited(
      Scrollable.ensureVisible(
        context,
        alignment: 0.35,
        duration: still ? Duration.zero : KdTokens.slow,
        curve: KdTokens.curve,
      ),
    );
    unawaited(_glow.forward(from: 0));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return AnimatedBuilder(
      animation: _level,
      child: widget.child,
      // The marker is always in the tree, so that the row keeps its state when it starts.
      builder: (context, child) => Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            left: -_bleed,
            right: -_bleed,
            child: IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('settings-anchor-marker'),
                decoration: BoxDecoration(
                  color: t.accentSoft.withValues(alpha: _level.value),
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  border: Border.all(color: t.accent.withValues(alpha: 0.5 * _level.value)),
                ),
              ),
            ),
          ),
          child!,
        ],
      ),
    );
  }
}
