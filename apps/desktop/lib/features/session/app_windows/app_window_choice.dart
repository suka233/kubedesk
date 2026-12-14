import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../app_view_picker.dart' show AppViewIcon;

/// A top-level window of a remote app that can be opened locally.
class RemoteAppWindowChoice {
  const RemoteAppWindowChoice({
    required this.windowId,
    required this.title,
    this.frontmost = false,
    this.thumbnail,
  });

  /// The window's identifier on the other computer.
  final int windowId;

  /// The window's title; may be empty, and is shown as "Untitled window" then.
  final String title;

  /// The window is the one in front of the app's others on the other computer.
  final bool frontmost;

  /// A small PNG of the window, where the other computer sent one.
  final Uint8List? thumbnail;
}

/// What the person chose to open.
class RemoteAppOpenChoice {
  /// A new window of the app, made on the other computer.
  const RemoteAppOpenChoice.newWindow({this.remember = false})
    : newWindow = true,
      windowIds = const [];

  /// The windows with these identifiers, which the app already has.
  const RemoteAppOpenChoice.windows(this.windowIds, {this.remember = false}) : newWindow = false;

  final bool newWindow;
  final List<int> windowIds;

  /// The person does not want to be asked again the next time this app is opened.
  final bool remember;
}

/// Shows the window picker. Returns null when cancelled.
///
/// The window that is in front is chosen to begin with. With [canOpenNewWindow] the first
/// entry opens a new window instead; it is there to be chosen, not chosen already.
Future<RemoteAppOpenChoice?> showRemoteAppWindowPicker(
  BuildContext context, {
  required String appName,
  Uint8List? appIcon,
  required List<RemoteAppWindowChoice> windows,
  required bool canOpenNewWindow,
}) => showDialog<RemoteAppOpenChoice>(
  context: context,
  builder: (context) => RemoteAppWindowPickerDialog(
    appName: appName,
    appIcon: appIcon,
    windows: windows,
    canOpenNewWindow: canOpenNewWindow,
  ),
);

/// The dialog of [showRemoteAppWindowPicker].
///
/// A new window and windows the app already has are not opened together: choosing
/// one takes the choice off the other. The keyboard is in the list from the start:
/// Up and Down move, Space chooses or unchooses, Enter opens, Esc cancels.
class RemoteAppWindowPickerDialog extends StatefulWidget {
  const RemoteAppWindowPickerDialog({
    super.key,
    required this.appName,
    this.appIcon,
    required this.windows,
    required this.canOpenNewWindow,
  });

  final String appName;
  final Uint8List? appIcon;
  final List<RemoteAppWindowChoice> windows;
  final bool canOpenNewWindow;

  @override
  State<RemoteAppWindowPickerDialog> createState() => _RemoteAppWindowPickerDialogState();
}

class _RemoteAppWindowPickerDialogState extends State<RemoteAppWindowPickerDialog> {
  final _listFocus = FocusNode(debugLabel: 'window picker list');
  final _scroll = ScrollController();
  final Map<int, GlobalKey> _rowKeys = {};
  late bool _newWindow;
  late final Set<int> _selected;
  bool _remember = false;
  int _cursor = 0;

  /// How many rows the list has: the new window, then the windows.
  int get _rows => (widget.canOpenNewWindow ? 1 : 0) + widget.windows.length;

  bool get _hasSelection => _newWindow || _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _selected = {};
    if (widget.windows.isEmpty) {
      // Nothing else to choose: a new window, where the app can make one.
      _newWindow = widget.canOpenNewWindow;
      return;
    }
    _newWindow = false;
    // The window that is in front; the first one where the other computer did not say.
    final front = widget.windows.indexWhere((w) => w.frontmost);
    final at = front < 0 ? 0 : front;
    _selected.add(widget.windows[at].windowId);
    _cursor = at + (widget.canOpenNewWindow ? 1 : 0);
  }

  @override
  void dispose() {
    _listFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The row [index] is the new window where the app can open one, and a window else.
  RemoteAppWindowChoice? _windowAt(int index) {
    final at = index - (widget.canOpenNewWindow ? 1 : 0);
    return at < 0 ? null : widget.windows[at];
  }

  bool _isSelected(int index) {
    final window = _windowAt(index);
    return window == null ? _newWindow : _selected.contains(window.windowId);
  }

  void _toggle(int index) {
    final window = _windowAt(index);
    setState(() {
      _cursor = index;
      if (window == null) {
        _newWindow = !_newWindow;
        if (_newWindow) _selected.clear();
      } else if (!_selected.remove(window.windowId)) {
        _selected.add(window.windowId);
        _newWindow = false;
      }
    });
  }

  void _open() {
    if (!_hasSelection) return;
    Navigator.pop(
      context,
      _newWindow
          ? RemoteAppOpenChoice.newWindow(remember: _remember)
          : RemoteAppOpenChoice.windows([
              for (final w in widget.windows)
                if (_selected.contains(w.windowId)) w.windowId,
            ], remember: _remember),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final step = switch (key) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (step != 0) {
      if (_rows == 0) return KeyEventResult.ignored;
      final from = _cursor;
      setState(() => _cursor = (_cursor + step) % _rows);
      _reveal(from);
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.space && _rows > 0) {
      _toggle(_cursor);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _open();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Scrolls the row of the cursor into view, as little as it takes: a row below comes in at
  /// the bottom, one above at the top. Going round from the last row to the first brings the
  /// first in at the top, and from the first to the last, the last in at the bottom.
  void _reveal(int from) => WidgetsBinding.instance.addPostFrameCallback((_) {
    final row = _rowKeys[_cursor]?.currentContext;
    if (row == null) return;
    final policy = _cursor > from
        ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
        : ScrollPositionAlignmentPolicy.keepVisibleAtStart;
    unawaited(Scrollable.ensureVisible(row, duration: KdTokens.fast, alignmentPolicy: policy));
  });

  /// How tall the list may be: 340 where the window has room, less where it has not (the
  /// rest of the dialog needs about 340).
  double _listHeight(BuildContext context) =>
      (MediaQuery.sizeOf(context).height - 360).clamp(140.0, 340.0);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdDialog(
      title: l.windowPickerTitle,
      icon: Icons.window_rounded,
      maxWidth: 480,
      actions: [
        TextButton(
          key: const ValueKey('window-picker-cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('window-picker-open'),
          onPressed: _hasSelection ? _open : null,
          child: Text(l.windowPickerOpen),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppViewIcon(icon: widget.appIcon, name: widget.appName, size: 36),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.windowPickerIntro(widget.appName),
                  key: const ValueKey('window-picker-intro'),
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          // The list is as tall as it needs, up to what the window leaves it.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: _listHeight(context)),
            child: Focus(
              focusNode: _listFocus,
              autofocus: true,
              onKeyEvent: _onKey,
              child: _list(context, l, t),
            ),
          ),
          const SizedBox(height: KdTokens.s4),
          Divider(height: 1, color: t.outline),
          Padding(
            padding: const EdgeInsets.only(top: KdTokens.s4),
            child: Semantics(
              container: true,
              checked: _remember,
              label: l.windowPickerRemember,
              onTap: () => setState(() => _remember = !_remember),
              excludeSemantics: true,
              child: InkWell(
                key: const ValueKey('window-picker-remember'),
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                onTap: () => setState(() => _remember = !_remember),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 2),
                  child: Row(
                    children: [
                      ExcludeFocus(
                        child: IgnorePointer(
                          child: Checkbox(
                            value: _remember,
                            onChanged: (_) {},
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s8),
                      Expanded(child: Text(l.windowPickerRemember, style: text.bodyMedium)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, AppLocalizations l, KdTokens t) {
    if (_rows == 0) {
      return SizedBox(
        height: 160,
        child: KdEmptyState(
          key: const ValueKey('window-picker-empty'),
          icon: Icons.window_outlined,
          title: l.windowPickerEmptyTitle,
          message: l.windowPickerEmptyBody,
        ),
      );
    }
    final withNew = widget.canOpenNewWindow;
    // Every row is built, so that the keyboard can bring any of them into view; an app
    // has a few windows, not thousands.
    // The bar stays in view where there is more than fits, so that the rows cut off at the
    // bottom read as more to scroll to and not as a cut. It sits in the margin of the dialog,
    // beside the rows and not over them.
    return ScrollbarTheme(
      data: ScrollbarTheme.of(context).copyWith(crossAxisMargin: -(KdTokens.s8 + 6)),
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          key: const ValueKey('window-picker-list'),
          controller: _scroll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (withNew)
                _ChoiceRow(
                  key: _rowKeys.putIfAbsent(0, GlobalKey.new),
                  rowKey: const ValueKey('window-picker-new'),
                  label: l.windowPickerNewWindow,
                  selected: _newWindow,
                  highlighted: _cursor == 0,
                  onTap: () => _tapped(0),
                  onHover: () => setState(() => _cursor = 0),
                  leading: const _NewWindowSlot(),
                  body: const _NewWindowText(),
                ),
              if (widget.windows.isNotEmpty) _Header(label: l.windowPickerExisting),
              for (var i = 0; i < widget.windows.length; i++)
                _windowRow(l, i + (withNew ? 1 : 0), widget.windows[i]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _windowRow(AppLocalizations l, int index, RemoteAppWindowChoice window) {
    final title = window.title.trim();
    return _ChoiceRow(
      key: _rowKeys.putIfAbsent(index, GlobalKey.new),
      rowKey: ValueKey('window-picker-row-${window.windowId}'),
      label: [
        title.isEmpty ? l.appWindowUntitled : title,
        if (window.frontmost) l.appWindowFrontmost,
      ].join(', '),
      selected: _isSelected(index),
      highlighted: _cursor == index,
      onTap: () => _tapped(index),
      onHover: () => setState(() => _cursor = index),
      leading: _WindowThumb(
        thumbnail: window.thumbnail,
        appName: widget.appName,
        appIcon: widget.appIcon,
      ),
      body: _WindowTitle(title: title, frontmost: window.frontmost),
    );
  }

  /// A press on a row: the keyboard comes back to the list, so that the arrow keys go on
  /// from here.
  void _tapped(int index) {
    _listFocus.requestFocus();
    _toggle(index);
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, KdTokens.s12, 4, KdTokens.s4),
    child: Text(
      label,
      style: Theme.of(context).textTheme.labelMedium!.copyWith(
        color: context.kd.textTertiary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

/// The size of the picture in a row: the thumbnail of a window, or the app's icon where
/// there is none.
const double _thumbWidth = 60;
const double _thumbHeight = 42;

/// A row of the list: the check box, [leading], and [body]. The whole row is the target
/// of a press.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    super.key,
    required this.rowKey,
    required this.label,
    required this.selected,
    required this.highlighted,
    required this.onTap,
    required this.onHover,
    required this.leading,
    required this.body,
  });

  final Key rowKey;

  /// What assistive technology reads.
  final String label;
  final bool selected;

  /// The row the keyboard (or the pointer) is on.
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onHover;
  final Widget leading;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final color = highlighted
        ? t.accentSoft
        : (selected ? t.accentSoft.withValues(alpha: 0.5) : Colors.transparent);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Semantics(
        container: true,
        checked: selected,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => onHover(),
          child: Material(
            color: color,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            child: InkWell(
              key: rowKey,
              canRequestFocus: false,
              onTap: onTap,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
                child: Row(
                  children: [
                    // Drawn, not pressed: the row is the target.
                    ExcludeFocus(
                      child: IgnorePointer(
                        child: Checkbox(
                          value: selected,
                          onChanged: (_) {},
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    leading,
                    const SizedBox(width: KdTokens.s12),
                    Expanded(child: body),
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

/// What stands before the entry that opens a new window.
class _NewWindowSlot extends StatelessWidget {
  const _NewWindowSlot();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      width: _thumbWidth,
      height: _thumbHeight,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rSmall),
        border: Border.all(color: t.accent.withValues(alpha: 0.35)),
      ),
      child: Icon(Icons.add_rounded, size: 24, color: t.accent),
    );
  }
}

class _NewWindowText extends StatelessWidget {
  const _NewWindowText();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l.windowPickerNewWindow,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600, color: t.textPrimary),
        ),
        const SizedBox(height: 2),
        Text(
          l.windowPickerNewWindowHint,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: text.bodySmall!.copyWith(color: t.textTertiary),
        ),
      ],
    );
  }
}

/// The small picture of a window, whole and not cropped, on a well; the app's icon where
/// the other computer sent none (or it cannot be drawn).
class _WindowThumb extends StatelessWidget {
  const _WindowThumb({required this.thumbnail, required this.appName, required this.appIcon});

  final Uint8List? thumbnail;
  final String appName;
  final Uint8List? appIcon;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    Widget icon() => Center(
      child: AppViewIcon(icon: appIcon, name: appName, size: 26),
    );
    final bytes = thumbnail;
    return Container(
      key: const ValueKey('window-thumb'),
      width: _thumbWidth,
      height: _thumbHeight,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rSmall),
        border: Border.all(color: t.outline),
      ),
      child: bytes == null || bytes.isEmpty
          ? icon()
          : Image.memory(
              bytes,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => icon(),
            ),
    );
  }
}

/// The title of a window, and "In front" under it where it is the one in front.
class _WindowTitle extends StatelessWidget {
  const _WindowTitle({required this.title, required this.frontmost});

  final String title;
  final bool frontmost;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final untitled = title.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          untitled ? l.appWindowUntitled : title,
          key: const ValueKey('window-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.bodyMedium!.copyWith(
            fontWeight: FontWeight.w500,
            color: untitled ? t.textTertiary : t.textPrimary,
          ),
        ),
        if (frontmost) ...[
          const SizedBox(height: 3),
          Container(
            key: const ValueKey('window-frontmost'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: t.successSoft,
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              l.appWindowFrontmost,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.labelSmall!.copyWith(color: t.success, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ],
    );
  }
}
