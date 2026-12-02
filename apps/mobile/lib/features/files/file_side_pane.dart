import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'breadcrumb_bar.dart';
import 'file_icons.dart';
import 'file_pane_controller.dart';
import 'format_utils.dart';

/// One side (this phone or the remote device) of the file page: path bar and
/// the listing with its loading, empty and error states.
class FileSidePane extends StatelessWidget {
  const FileSidePane({
    super.key,
    required this.controller,
    required this.onOpenFile,
    required this.sideKey,
  });

  final FilePaneController controller;

  /// Called for a tap on a file outside selection mode.
  final ValueChanged<FileEntry> onOpenFile;

  /// Prefix for the keys of the list rows, so tests can tell the sides apart.
  final String sideKey;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BreadcrumbBar(
              ops: c.ops,
              path: c.path,
              onOpen: (p) => unawaited(c.open(p)),
            ),
            SizedBox(
              height: 2,
              child: c.loading && c.loadedOnce ? const LinearProgressIndicator() : null,
            ),
            Expanded(child: _body(context, c)),
          ],
        );
      },
    );
  }

  Widget _body(BuildContext context, FilePaneController c) {
    if (!c.loadedOnce) return const _Skeleton();
    if (c.error != null) return _ErrorView(controller: c);
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final empty = c.entries.isEmpty;
    return RefreshIndicator(
      onRefresh: c.refresh,
      color: t.accent,
      backgroundColor: t.surfaceRaised,
      child: empty
          ? LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                child: SizedBox(
                  height: box.maxHeight,
                  child: KdEmptyState(
                    icon: Icons.folder_open_rounded,
                    title: l10n.filesEmptyFolder,
                    message: l10n.filesEmptyFolderHint,
                  ),
                ),
              ),
            )
          : ListView.builder(
              key: PageStorageKey<String>('$sideKey|${c.path}'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: KdTokens.s16),
              itemCount: c.entries.length + 1,
              itemBuilder: (context, i) {
                if (i == c.entries.length) {
                  return Padding(
                    padding: const EdgeInsets.all(KdTokens.s16),
                    child: Center(
                      child: Text(
                        l10n.filesItemsCount(c.entries.length),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ),
                  );
                }
                final e = c.entries[i];
                return FileRow(
                  key: ValueKey('$sideKey:${e.name}'),
                  entry: e,
                  selected: c.selection.contains(e.name),
                  selecting: c.selecting,
                  onTap: () {
                    if (c.selecting) {
                      c.toggle(e.name);
                    } else if (e.isDir) {
                      unawaited(c.openEntry(e));
                    } else {
                      onOpenFile(e);
                    }
                  },
                  onLongPress: () {
                    unawaited(HapticFeedback.selectionClick());
                    if (c.selecting) {
                      c.toggle(e.name);
                    } else {
                      c.select(e.name);
                    }
                  },
                );
              },
            ),
    );
  }
}

/// One entry of the listing.
class FileRow extends StatelessWidget {
  const FileRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onLongPress,
  });

  final FileEntry entry;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final subtitle = entry.isDir
        ? formatModified(entry.modified)
        : '${formatBytes(entry.size)}  ·  ${formatModified(entry.modified)}';
    return Semantics(
      button: true,
      selected: selected,
      label: entry.name,
      child: Material(
        color: selected ? t.accentSoft : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: entry.isDir ? t.accentSoft : t.surfaceSunken,
                      borderRadius: BorderRadius.circular(KdTokens.rControl),
                    ),
                    child: Icon(
                      iconForEntry(entry),
                      size: 22,
                      color: entry.isDir ? t.accent : t.textSecondary,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(
                            fontWeight: FontWeight.w500,
                            color: t.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(
                            color: t.textTertiary,
                            fontFeatures: KdTheme.tabularFigures,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  if (selecting)
                    _SelectMark(selected: selected)
                  else if (entry.isDir)
                    Icon(Icons.chevron_right_rounded, color: t.textTertiary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectMark extends StatelessWidget {
  const _SelectMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return AnimatedContainer(
      duration: KdTokens.fast,
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? t.accent : Colors.transparent,
        border: Border.all(color: selected ? t.accent : t.outlineStrong, width: 1.5),
      ),
      child: selected ? Icon(Icons.check_rounded, size: 16, color: t.onAccent) : null,
    );
  }
}

/// Placeholder rows while the first listing loads.
class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rSmall),
      ),
    );
    return Semantics(
      label: context.l10n.filesLoading,
      child: ExcludeSemantics(
        child: ListView(
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var i = 0; i < 7; i++)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: KdTokens.s16,
                  vertical: KdTokens.s8,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: t.surfaceSunken,
                        borderRadius: BorderRadius.circular(KdTokens.rControl),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          bar(120.0 + (i % 3) * 36, 12),
                          const SizedBox(height: 8),
                          bar(72, 10),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.controller});

  final FilePaneController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final code = controller.error is KdError ? (controller.error! as KdError).code : '';
    final (icon, title, body) = switch (code) {
      KdErrorCode.notFound => (
        Icons.folder_off_outlined,
        l10n.filesErrorTitleNotFound,
        l10n.filesErrorBodyNotFound,
      ),
      KdErrorCode.offline || KdErrorCode.network || KdErrorCode.timeout => (
        Icons.wifi_off_rounded,
        l10n.filesErrorTitleConnection,
        l10n.filesErrorBodyConnection,
      ),
      _ => (Icons.error_outline_rounded, l10n.filesErrorTitleGeneric, l10n.filesErrorBodyGeneric),
    };
    return KdEmptyState(
      icon: icon,
      title: title,
      message: body,
      action: Wrap(
        spacing: KdTokens.s8,
        runSpacing: KdTokens.s8,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: () => unawaited(
              controller.path.isEmpty ? controller.start() : controller.refresh(),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l10n.actionRetry),
          ),
          if (controller.hasParent)
            OutlinedButton.icon(
              onPressed: () => unawaited(controller.up()),
              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
              label: Text(l10n.filesGoUp),
            ),
        ],
      ),
    );
  }
}
