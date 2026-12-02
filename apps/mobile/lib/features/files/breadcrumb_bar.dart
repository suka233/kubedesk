import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import 'path_ops.dart';

/// Horizontal path bar: one tappable chip per folder from the root to the
/// current one. Scrolls so that the current folder stays in view.
class BreadcrumbBar extends StatefulWidget {
  const BreadcrumbBar({super.key, required this.ops, required this.path, required this.onOpen});

  final PathOps ops;
  final String path;
  final ValueChanged<String> onOpen;

  @override
  State<BreadcrumbBar> createState() => _BreadcrumbBarState();
}

class _BreadcrumbBarState extends State<BreadcrumbBar> {
  final ScrollController _scroll = ScrollController();

  @override
  void didUpdateWidget(BreadcrumbBar old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _toEnd();
  }

  @override
  void initState() {
    super.initState();
    _toEnd();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      unawaited(
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: KdTokens.medium,
          curve: KdTokens.curve,
        ),
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final segments = widget.path.isEmpty ? const <PathSegment>[] : widget.ops.segments(widget.path);
    return SizedBox(
      height: kdMinTouchTarget,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
        itemCount: segments.length,
        separatorBuilder: (_, _) =>
            Icon(Icons.chevron_right_rounded, size: 18, color: t.textTertiary),
        itemBuilder: (context, i) {
          final s = segments[i];
          final last = i == segments.length - 1;
          return Center(
            child: Semantics(
              button: true,
              selected: last,
              label: s.label,
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
                onTap: last ? null : () => widget.onOpen(s.path),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: kdMinTouchTarget, minWidth: 36),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
                    child: Center(
                      child: Text(
                        s.label,
                        style: text.labelLarge!.copyWith(
                          color: last ? t.textPrimary : t.accent,
                          fontWeight: last ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
