import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'path_ops.dart';

/// Breadcrumb path field. Clicking a crumb navigates; clicking the empty part
/// (or the edit button, or double-clicking) turns it into a text field where
/// Enter navigates and Escape cancels.
class PathBar extends StatefulWidget {
  const PathBar({
    super.key,
    required this.ops,
    required this.path,
    required this.onNavigate,
  });

  final PathOps ops;
  final String path;
  final ValueChanged<String> onNavigate;

  @override
  State<PathBar> createState() => _PathBarState();
}

class _PathBarState extends State<PathBar> {
  bool _editing = false;
  late final TextEditingController _text = TextEditingController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) setState(() => _editing = false);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
      setState(() => _editing = false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _startEdit() {
    if (_editing) return;
    _text.value = TextEditingValue(
      text: widget.path,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.path.length),
    );
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _submit(String value) {
    setState(() => _editing = false);
    final v = value.trim();
    if (v.isNotEmpty && widget.ops.normalize(v) != widget.path) {
      widget.onNavigate(v);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    return Container(
      height: KdTokens.compactControlHeight,
      decoration: BoxDecoration(
        color: _editing ? t.surface : t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
        border: Border.all(
          color: _editing ? t.accent : t.outline,
          width: _editing ? 1.5 : 1,
        ),
      ),
      child: _editing
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: TextField(
                controller: _text,
                focusNode: _focus,
                onSubmitted: _submit,
                style: Theme.of(context).textTheme.bodyMedium,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: EdgeInsets.zero,
                  hintText: l10n.filesPathField,
                ),
              ),
            )
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _startEdit,
              child: Row(
                children: [
                  Expanded(
                    child: ClipRect(
                      child: LayoutBuilder(
                        builder: (context, constraints) => SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          // Reversed so the deepest folders stay visible when the
                          // path is longer than the bar.
                          reverse: true,
                          physics: const NeverScrollableScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: constraints.maxWidth - 12,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final (i, seg)
                                    in widget.ops.segments(widget.path).indexed) ...[
                                  if (i > 0)
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: t.textTertiary,
                                    ),
                                  _Crumb(
                                    segment: seg,
                                    last: seg.path == widget.ops.normalize(widget.path),
                                    onTap: () => widget.onNavigate(seg.path),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  KdIconButton(
                    icon: Icons.edit_outlined,
                    tooltip: l10n.filesEditPath,
                    size: KdTokens.compactControlHeight - 4,
                    iconSize: 15,
                    onPressed: _startEdit,
                  ),
                ],
              ),
            ),
    );
  }
}

class _Crumb extends StatelessWidget {
  const _Crumb({
    required this.segment,
    required this.last,
    required this.onTap,
  });

  final PathSegment segment;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return KdHover(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: hovered ? t.textPrimary.withValues(alpha: 0.07) : Colors.transparent,
            borderRadius: BorderRadius.circular(KdTokens.rSmall),
          ),
          child: Text(
            segment.label,
            maxLines: 1,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(
              color: last || hovered ? t.textPrimary : t.textSecondary,
              fontWeight: last ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
