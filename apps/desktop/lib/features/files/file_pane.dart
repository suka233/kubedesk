import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'file_icons.dart';
import 'file_pane_controller.dart';
import 'format_utils.dart';
import 'path_bar.dart';

enum FilePaneSide { local, remote }

/// What is carried while items are dragged between the two panes. The paths
/// are read when the drop happens, from the then-current selection.
class FileDragPayload {
  const FileDragPayload(this.source, this.controller);

  final FilePaneSide source;
  final FilePaneController controller;

  List<String> get paths => controller.selectedPaths;
}

const double _rowHeight = 32;

/// One side of the file manager: toolbar, path bar, sortable list.
class FilePane extends StatefulWidget {
  const FilePane({
    super.key,
    required this.controller,
    required this.side,
    required this.title,
    this.compactTitle,
    required this.focusNode,
    required this.onDrop,
    required this.onTransfer,
    this.onNewFolder,
    this.onRename,
    this.onDelete,
    this.errorMessage,
    this.onDismissError,
  });

  final FilePaneController controller;
  final FilePaneSide side;
  final String title;

  /// Shorter title used when the pane is narrow.
  final String? compactTitle;
  final FocusNode focusNode;

  /// Items from the other pane were dropped on this one.
  final ValueChanged<FileDragPayload> onDrop;

  /// Upload (local pane) or download (remote pane) the selection.
  final VoidCallback onTransfer;

  /// Remote-only operations; null hides the action.
  final VoidCallback? onNewFolder;
  final VoidCallback? onRename;
  final VoidCallback? onDelete;
  final String? errorMessage;
  final VoidCallback? onDismissError;

  @override
  State<FilePane> createState() => _FilePaneState();
}

class _FilePaneState extends State<FilePane> {
  final ScrollController _scroll = ScrollController();
  String? _lastCursor;
  Duration? _lastClickAt;
  String? _lastClickName;
  Offset? _downPosition;

  FilePaneController get _c => widget.controller;
  bool get _isLocal => widget.side == FilePaneSide.local;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onController);
  }

  @override
  void didUpdateWidget(FilePane old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onController);
    _scroll.dispose();
    super.dispose();
  }

  void _onController() {
    final cursor = _c.cursor;
    if (cursor != _lastCursor) {
      _lastCursor = cursor;
      if (cursor != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(cursor));
      }
    }
  }

  void _reveal(String name) {
    if (!mounted || !_scroll.hasClients) return;
    final index = _c.entries.indexWhere((e) => e.name == name);
    if (index < 0) return;
    final top = index * _rowHeight;
    final bottom = top + _rowHeight;
    final pos = _scroll.position;
    if (top < pos.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo(
        math.min(bottom - pos.viewportDimension, pos.maxScrollExtent),
      );
    }
  }

  // Keyboard ---------------------------------------------------------------

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final shift = kb.isShiftPressed;
    final mod = kb.isMetaPressed || kb.isControlPressed;
    if (k == LogicalKeyboardKey.arrowDown) {
      _c.moveCursor(1, extend: shift);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      if (mod) {
        unawaited(_c.up());
      } else {
        _c.moveCursor(-1, extend: shift);
      }
    } else if (k == LogicalKeyboardKey.home) {
      _c.moveCursorTo(last: false, extend: shift);
    } else if (k == LogicalKeyboardKey.end) {
      _c.moveCursorTo(last: true, extend: shift);
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      final sel = _c.selectedEntries;
      if (sel.length == 1 && sel.first.isDir) {
        unawaited(_c.openEntry(sel.first));
      }
    } else if (k == LogicalKeyboardKey.backspace && !mod) {
      unawaited(_c.up());
    } else if ((k == LogicalKeyboardKey.delete || (k == LogicalKeyboardKey.backspace && mod)) &&
        widget.onDelete != null &&
        _c.selection.isNotEmpty) {
      widget.onDelete!();
    } else if (k == LogicalKeyboardKey.keyA && mod) {
      _c.selectAll();
    } else if (k == LogicalKeyboardKey.f2 && widget.onRename != null && _c.selection.length == 1) {
      widget.onRename!();
    } else if (k == LogicalKeyboardKey.escape) {
      _c.clearSelection();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // Pointer ----------------------------------------------------------------

  void _onRowDown(FileEntry e, PointerDownEvent ev) {
    widget.focusNode.requestFocus();
    _downPosition = ev.position;
    final kb = HardwareKeyboard.instance;
    final secondary = (ev.buttons & kSecondaryButton) != 0;
    if (secondary) {
      if (!_c.selection.contains(e.name)) _c.selectOnly(e.name);
      return;
    }
    if (kb.isShiftPressed) {
      _c.selectRange(e.name);
    } else if (kb.isMetaPressed || kb.isControlPressed) {
      _c.toggle(e.name);
    } else if (!_c.selection.contains(e.name) || _c.selection.length == 1) {
      // Also re-anchors a lone selected row for later shift-clicks. Inside a
      // multi-selection the click waits for the pointer-up, so that dragging
      // the whole selection still works.
      _c.selectOnly(e.name);
    }
  }

  void _onRowUp(FileEntry e, PointerUpEvent ev) {
    final down = _downPosition;
    _downPosition = null;
    if (down == null || (ev.position - down).distance > 6) return;
    if (ev.kind == PointerDeviceKind.mouse && ev.buttons != 0) return;
    final kb = HardwareKeyboard.instance;
    if (kb.isShiftPressed || kb.isMetaPressed || kb.isControlPressed) return;
    // Pointer timestamps come from the platform, so slow frames do not turn a
    // double click into two single ones.
    final now = ev.timeStamp;
    final isDouble =
        _lastClickName == e.name &&
        _lastClickAt != null &&
        (now - _lastClickAt!) < const Duration(milliseconds: 380);
    if (isDouble) {
      _lastClickAt = null;
      _lastClickName = null;
      if (e.isDir) unawaited(_c.openEntry(e));
      return;
    }
    _lastClickAt = now;
    _lastClickName = e.name;
    // A plain click on a row inside a multi-selection collapses it.
    if (_c.selection.length > 1 && _c.selection.contains(e.name)) {
      _c.selectOnly(e.name);
    }
  }

  Future<void> _showMenu(FileEntry e, Offset globalPosition) async {
    final l10n = context.l10n;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final position = RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
      Offset.zero & overlay.size,
    );
    final single = _c.selection.length == 1;
    final choice = await showMenu<String>(
      context: context,
      position: position,
      items: [
        if (single && e.isDir)
          PopupMenuItem(value: 'open', height: 36, child: Text(l10n.filesOpen)),
        PopupMenuItem(
          value: 'transfer',
          height: 36,
          child: Text(_isLocal ? l10n.filesUpload : l10n.filesDownload),
        ),
        if (widget.onRename != null && single)
          PopupMenuItem(
            value: 'rename',
            height: 36,
            child: Text(l10n.filesRename),
          ),
        if (widget.onDelete != null)
          PopupMenuItem(
            value: 'delete',
            height: 36,
            child: Text(l10n.filesDelete),
          ),
        const PopupMenuDivider(height: 8),
        PopupMenuItem(
          value: 'refresh',
          height: 36,
          child: Text(l10n.filesRefresh),
        ),
      ],
    );
    switch (choice) {
      case 'open':
        await _c.openEntry(e);
      case 'transfer':
        widget.onTransfer();
      case 'rename':
        widget.onRename?.call();
      case 'delete':
        widget.onDelete?.call();
      case 'refresh':
        await _c.refresh();
    }
  }

  // Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ListenableBuilder(
      listenable: Listenable.merge([_c, widget.focusNode]),
      builder: (context, _) {
        final focused = widget.focusNode.hasFocus;
        return Focus(
          focusNode: widget.focusNode,
          onKeyEvent: _onKey,
          child: Container(
            decoration: BoxDecoration(
              color: t.surface,
              borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
              border: Border.all(
                color: focused ? t.accent.withValues(alpha: 0.7) : t.outline,
                width: focused ? 1.5 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: LayoutBuilder(
              builder: (context, box) {
                final showSize = box.maxWidth >= 250;
                final showModified = box.maxWidth >= 370;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _titleRow(context, compact: box.maxWidth < 330),
                    _pathRow(context),
                    _columnHeader(context, showSize, showModified),
                    Expanded(
                      child: _body(context, focused, showSize, showModified),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _titleRow(BuildContext context, {required bool compact}) {
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final String status;
    if (_c.loading && !_c.loadedOnce) {
      status = l10n.filesLoading;
    } else if (_c.selection.isNotEmpty) {
      status = l10n.filesSelectedCount(_c.selection.length);
    } else {
      status = l10n.filesItemsCount(_c.entries.length);
    }
    final hasSel = _c.selection.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 0),
      child: SizedBox(
        height: 34,
        child: Row(
          children: [
            Icon(
              _isLocal ? Icons.laptop_mac_rounded : Icons.desktop_windows_outlined,
              size: 16,
              color: t.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      compact ? (widget.compactTitle ?? widget.title) : widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall,
                    ),
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 8),
                    Text(
                      status,
                      maxLines: 1,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.onNewFolder != null)
              KdIconButton(
                icon: Icons.create_new_folder_outlined,
                tooltip: l10n.filesNewFolder,
                onPressed: widget.onNewFolder,
              ),
            if (widget.onRename != null)
              KdIconButton(
                icon: Icons.drive_file_rename_outline_rounded,
                tooltip: l10n.filesRename,
                onPressed: _c.selection.length == 1 ? widget.onRename : null,
              ),
            if (widget.onDelete != null)
              KdIconButton(
                icon: Icons.delete_outline_rounded,
                tooltip: l10n.filesDelete,
                tone: hasSel ? KdTone.danger : KdTone.neutral,
                onPressed: hasSel ? widget.onDelete : null,
              ),
          ],
        ),
      ),
    );
  }

  Widget _pathRow(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Row(
        children: [
          KdIconButton(
            icon: Icons.arrow_upward_rounded,
            tooltip: l10n.filesUp,
            onPressed: _c.path.isNotEmpty && (_c.canGoUp) ? () => unawaited(_c.up()) : null,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: PathBar(
              ops: _c.ops,
              path: _c.path,
              onNavigate: (p) => unawaited(_c.open(p)),
            ),
          ),
          const SizedBox(width: 4),
          KdIconButton(
            icon: Icons.refresh_rounded,
            tooltip: l10n.filesRefresh,
            onPressed: () => unawaited(_c.refresh()),
          ),
        ],
      ),
    );
  }

  Widget _columnHeader(BuildContext context, bool showSize, bool showModified) {
    final l10n = context.l10n;
    final t = context.kd;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        border: Border.symmetric(horizontal: BorderSide(color: t.outline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _headerCell(context, l10n.filesColName, FileSortColumn.name),
          ),
          if (showSize)
            SizedBox(
              width: _sizeWidth,
              child: _headerCell(
                context,
                l10n.filesColSize,
                FileSortColumn.size,
                alignEnd: true,
              ),
            ),
          if (showModified)
            SizedBox(
              width: _modifiedWidth,
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: _headerCell(
                  context,
                  l10n.filesColModified,
                  FileSortColumn.modified,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static const double _sizeWidth = 76;
  static const double _modifiedWidth = 140;

  Widget _headerCell(
    BuildContext context,
    String label,
    FileSortColumn column, {
    bool alignEnd = false,
  }) {
    final t = context.kd;
    final active = _c.sortColumn == column;
    final style = Theme.of(context).textTheme.labelMedium!.copyWith(
      color: active ? t.textPrimary : t.textTertiary,
    );
    return Semantics(
      button: true,
      label: label,
      child: KdHover(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _c.sortBy(column),
          child: Row(
            mainAxisAlignment: alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: hovered ? style.copyWith(color: t.textPrimary) : style,
                ),
              ),
              if (active) ...[
                const SizedBox(width: 2),
                Icon(
                  _c.ascending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                  size: 12,
                  color: t.textSecondary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    bool focused,
    bool showSize,
    bool showModified,
  ) {
    final l10n = context.l10n;
    final t = context.kd;
    Widget content;
    if (!_c.loadedOnce) {
      content = const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (_c.error != null) {
      content = _errorView(context);
    } else if (_c.entries.isEmpty) {
      content = KdEmptyState(
        icon: Icons.folder_open_rounded,
        title: l10n.filesEmptyFolder,
      );
    } else {
      content = ListView.builder(
        controller: _scroll,
        itemExtent: _rowHeight,
        itemCount: _c.entries.length,
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        itemBuilder: (context, i) {
          final e = _c.entries[i];
          return _FileRow(
            key: ValueKey(e.name),
            entry: e,
            selected: _c.selection.contains(e.name),
            ring: focused && _c.cursor == e.name,
            showSize: showSize,
            showModified: showModified,
            sizeWidth: _sizeWidth,
            modifiedWidth: _modifiedWidth,
            payload: FileDragPayload(widget.side, _c),
            dragCount: _c.selection.contains(e.name) ? _c.selection.length : 1,
            onDown: (ev) => _onRowDown(e, ev),
            onUp: (ev) => _onRowUp(e, ev),
            onSecondary: (pos) => unawaited(_showMenu(e, pos)),
          );
        },
      );
    }
    return DragTarget<FileDragPayload>(
      onWillAcceptWithDetails: (d) => d.data.source != widget.side && d.data.paths.isNotEmpty,
      onAcceptWithDetails: (d) => widget.onDrop(d.data),
      builder: (context, candidates, rejected) => Stack(
        children: [
          Positioned.fill(child: content),
          if (_c.loading && _c.loadedOnce)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: KdProgressBar(value: null, height: 2),
            ),
          if (widget.errorMessage != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: _OpErrorBar(
                message: widget.errorMessage!,
                onDismiss: widget.onDismissError,
              ),
            ),
          if (candidates.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: t.accentSoft.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(KdTokens.rControl),
                    border: Border.all(color: t.accent, width: 1.5),
                  ),
                  child: Text(
                    _isLocal ? l10n.filesDropToDownload : l10n.filesDropToUpload,
                    style: Theme.of(
                      context,
                    ).textTheme.titleSmall!.copyWith(color: t.accent),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _errorView(BuildContext context) {
    final l10n = context.l10n;
    final err = _c.error;
    final code = err is KdError ? err.code : '';
    final (title, body) = switch (code) {
      KdErrorCode.notFound => (
        l10n.filesErrorTitleNotFound,
        l10n.filesErrorBodyNotFound,
      ),
      KdErrorCode.offline || KdErrorCode.network || KdErrorCode.timeout => (
        l10n.filesErrorTitleConnection,
        l10n.filesErrorBodyConnection,
      ),
      _ => (l10n.filesErrorTitleGeneric, l10n.filesErrorBodyGeneric),
    };
    return KdEmptyState(
      icon: Icons.error_outline_rounded,
      title: title,
      message: body,
      action: Wrap(
        spacing: KdTokens.s8,
        runSpacing: KdTokens.s8,
        alignment: WrapAlignment.center,
        children: [
          if (_c.canGoUp)
            OutlinedButton.icon(
              onPressed: () => unawaited(_c.up()),
              icon: const Icon(Icons.arrow_upward_rounded, size: 16),
              label: Text(l10n.filesUp),
            ),
          TextButton.icon(
            onPressed: () => unawaited(_c.refresh()),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(l10n.actionRetry),
          ),
        ],
      ),
    );
  }
}

class _OpErrorBar extends StatelessWidget {
  const _OpErrorBar({required this.message, this.onDismiss});

  final String message;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.only(left: 12, right: 4, top: 4, bottom: 4),
      decoration: BoxDecoration(
        color: t.dangerSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
        border: Border.all(color: t.danger.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(
                context,
              ).textTheme.bodySmall!.copyWith(color: t.textPrimary),
            ),
          ),
          KdIconButton(
            icon: Icons.close_rounded,
            tooltip: context.l10n.filesOpDismiss,
            size: 28,
            iconSize: 15,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.ring,
    required this.showSize,
    required this.showModified,
    required this.sizeWidth,
    required this.modifiedWidth,
    required this.payload,
    required this.dragCount,
    required this.onDown,
    required this.onUp,
    required this.onSecondary,
  });

  final FileEntry entry;
  final bool selected;
  final bool ring;
  final bool showSize;
  final bool showModified;
  final double sizeWidth;
  final double modifiedWidth;
  final FileDragPayload payload;
  final int dragCount;
  final ValueChanged<PointerDownEvent> onDown;
  final ValueChanged<PointerUpEvent> onUp;
  final ValueChanged<Offset> onSecondary;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      label: entry.name,
      child: KdHover(
        builder: (context, hovered) {
          final row = AnimatedContainer(
            duration: KdTokens.fast,
            height: _rowHeight,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: selected
                  ? t.accentSoft
                  : (hovered ? t.textPrimary.withValues(alpha: 0.05) : Colors.transparent),
              borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              border: ring ? Border.all(color: t.accent, width: 1.5) : null,
            ),
            child: Row(
              children: [
                Icon(
                  iconForEntry(entry),
                  size: 18,
                  color: entry.isDir ? t.accent : t.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium!.copyWith(
                      color: t.textPrimary,
                      fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ),
                if (showSize)
                  SizedBox(
                    width: sizeWidth,
                    child: Text(
                      entry.isDir ? '—' : formatBytes(entry.size),
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      style: text.bodySmall!.copyWith(
                        color: t.textSecondary,
                        fontFeatures: KdTheme.tabularFigures,
                      ),
                    ),
                  ),
                if (showModified)
                  SizedBox(
                    width: modifiedWidth,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16),
                      child: Text(
                        formatModified(entry.modified),
                        maxLines: 1,
                        style: text.bodySmall!.copyWith(
                          color: t.textSecondary,
                          fontFeatures: KdTheme.tabularFigures,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
          return GestureDetector(
            onSecondaryTapUp: (d) => onSecondary(d.globalPosition),
            child: Listener(
              onPointerDown: onDown,
              onPointerUp: onUp,
              child: Draggable<FileDragPayload>(
                data: payload,
                dragAnchorStrategy: pointerDragAnchorStrategy,
                maxSimultaneousDrags: 1,
                feedback: _DragFeedback(entry: entry, count: dragCount),
                child: row,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DragFeedback extends StatelessWidget {
  const _DragFeedback({required this.entry, required this.count});

  final FileEntry entry;
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    return Transform.translate(
      offset: const Offset(12, 8),
      child: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: t.surfaceRaised,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            border: Border.all(color: t.accent),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.2),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(iconForEntry(entry), size: 16, color: t.accent),
              const SizedBox(width: 8),
              Text(
                count > 1 ? l10n.filesDragItems(count) : entry.name,
                style: Theme.of(
                  context,
                ).textTheme.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
