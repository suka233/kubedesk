import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'conflict_sheet.dart';
import 'file_pane_controller.dart';
import 'file_sheets.dart';
import 'file_side_pane.dart';
import 'name_sheet.dart';
import 'path_ops.dart';
import 'transfers_model.dart';
import 'transfers_ui.dart';

/// Which list the file page shows.
enum FileSide { local, remote }

/// File transfer of one session on a phone: one list at a time, switchable
/// between this phone and the remote device, with a transfer strip below.
///
/// Long-press selects, then taps toggle. Back first ends the selection, then
/// goes up one folder, then leaves the page.
class FilesPage extends StatefulWidget {
  const FilesPage({super.key, required this.session});

  final RemoteSession session;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  late final FileTransfer _files = widget.session.files;
  late final FilePaneController _local = FilePaneController(
    listDir: _files.listLocal,
    homeDir: _files.localHome,
    ops: PathOps(_files.localSeparator),
  );
  late final FilePaneController _remote = FilePaneController(
    listDir: _files.listRemote,
    homeDir: _files.remoteHome,
    ops: PathOps(_files.remoteSeparator),
  );
  late final TransfersModel _transfers = TransfersModel(_files);

  FileSide _side = FileSide.remote;
  final List<TransferJob> _pendingPrompts = [];
  bool _promptOpen = false;

  FilePaneController get _active => _side == FileSide.local ? _local : _remote;

  @override
  void initState() {
    super.initState();
    unawaited(_local.start());
    unawaited(_remote.start());
    _transfers
      ..onJobDone = (job) {
        unawaited(job.direction == TransferDirection.upload ? _remote.refresh() : _local.refresh());
      }
      ..onConflict = _queueConflict;
  }

  @override
  void dispose() {
    _transfers.dispose();
    _local.dispose();
    _remote.dispose();
    super.dispose();
  }

  // Operations -------------------------------------------------------------

  /// Runs [action]; a failure becomes a toast. Returns whether it worked.
  Future<bool> _guard(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (_) {
      if (mounted) showKdToast(context, context.l10n.filesOpFailed, tone: KdTone.danger);
      return false;
    }
  }

  Future<void> _startTransfer({required bool upload}) async {
    final source = upload ? _local : _remote;
    final target = upload ? _remote : _local;
    final paths = source.selectedPaths;
    if (paths.isEmpty) return;
    final ok = await _guard(
      () => upload ? _files.upload(paths, target.path) : _files.download(paths, target.path),
    );
    if (ok) source.clearSelection();
  }

  Future<void> _newFolder() async {
    final l10n = context.l10n;
    final name = await showNameSheet(
      context,
      title: l10n.filesNewFolderTitle,
      confirmLabel: l10n.filesNewFolderCreate,
      initial: l10n.filesNewFolderDefault,
      exists: _remote.nameExists,
      submit: (n) => _files.mkdirRemote(_remote.ops.join(_remote.path, n)),
    );
    if (name != null) await _remote.refresh();
  }

  Future<void> _rename() async {
    final selected = _remote.selectedEntries;
    if (selected.length != 1) return;
    final old = selected.first.name;
    final l10n = context.l10n;
    final name = await showNameSheet(
      context,
      title: l10n.filesRenameTitle,
      confirmLabel: l10n.filesRename,
      initial: old,
      exists: _remote.nameExists,
      submit: (n) => _files.renameRemote(
        _remote.ops.join(_remote.path, old),
        _remote.ops.join(_remote.path, n),
      ),
    );
    if (name == null) return;
    _remote.clearSelection();
    await _remote.refresh();
  }

  Future<void> _delete() async {
    final paths = _remote.selectedPaths;
    if (paths.isEmpty) return;
    if (!await confirmDelete(context, paths.length) || !mounted) return;
    await _guard(() async {
      for (final p in paths) {
        await _files.removeRemote(p);
      }
    });
    _remote.clearSelection();
    await _remote.refresh();
  }

  void _showDetails(FilePaneController c, FileEntry entry) {
    unawaited(showFileDetails(context, entry: entry, fullPath: c.ops.join(c.path, entry.name)));
  }

  // Conflicts --------------------------------------------------------------

  void _queueConflict(TransferJob job) {
    _pendingPrompts.add(job);
    unawaited(_drainPrompts());
  }

  /// Shows conflict sheets one after the other.
  Future<void> _drainPrompts() async {
    if (_promptOpen || !mounted) return;
    _promptOpen = true;
    try {
      while (_pendingPrompts.isNotEmpty && mounted) {
        final job = _pendingPrompts.removeAt(0);
        final current = _transfers.jobById(job.id);
        if (current == null || current.state != TransferState.conflict) continue;
        if (!mounted) return;
        final answer = await showConflictSheet(context, current);
        if (answer == null || !mounted) continue;
        if (answer.applyToAll) _pendingPrompts.removeWhere((j) => j.id == job.id);
        await _guard(
          () => _files.resolveConflict(job.id, answer.policy, applyToAll: answer.applyToAll),
        );
      }
    } finally {
      _promptOpen = false;
    }
  }

  // Back button ------------------------------------------------------------

  void _onBack() {
    final c = _active;
    if (c.selecting) {
      c.clearSelection();
    } else if (c.canStepUp) {
      unawaited(c.up());
    }
  }

  // Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([_local, _remote, _transfers]),
      builder: (context, _) {
        final c = _active;
        return PopScope(
          canPop: !c.selecting && !c.canStepUp,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _onBack();
          },
          child: KdPage(
            title: c.selecting
                ? l10n.filesSelectedCount(c.selection.length)
                : l10n.filesPageTitle(widget.session.peerName),
            actions: c.selecting ? _selectionActions(l10n, c) : _normalActions(l10n),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    KdTokens.s4,
                    KdTokens.s16,
                    KdTokens.s4,
                  ),
                  child: _SideSwitch(value: _side, onChanged: (s) => setState(() => _side = s)),
                ),
                Expanded(
                  child: IndexedStack(
                    index: _side.index,
                    children: [
                      FileSidePane(
                        sideKey: 'local',
                        controller: _local,
                        onOpenFile: (e) => _showDetails(_local, e),
                      ),
                      FileSidePane(
                        sideKey: 'remote',
                        controller: _remote,
                        onOpenFile: (e) => _showDetails(_remote, e),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            bottom: _bottom(l10n, c),
          ),
        );
      },
    );
  }

  List<Widget> _normalActions(AppLocalizations l10n) => [
    KdIconButton(
      icon: Icons.refresh_rounded,
      tooltip: l10n.filesRefresh,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: () => unawaited(_active.refresh()),
    ),
    if (_side == FileSide.remote)
      KdIconButton(
        icon: Icons.create_new_folder_outlined,
        tooltip: l10n.filesNewFolder,
        size: kdMinTouchTarget,
        iconSize: 22,
        onPressed: _remote.error == null && _remote.loadedOnce
            ? () => unawaited(_newFolder())
            : null,
      ),
    KdIconButton(
      icon: Icons.swap_vert_rounded,
      tooltip: l10n.filesTransfers,
      size: kdMinTouchTarget,
      iconSize: 22,
      badge: _transfers.activeCount > 0 ? _CountBadge(count: _transfers.activeCount) : null,
      onPressed: () => unawaited(showTransfersSheet(context, _transfers)),
    ),
  ];

  List<Widget> _selectionActions(AppLocalizations l10n, FilePaneController c) => [
    KdIconButton(
      icon: Icons.select_all_rounded,
      tooltip: l10n.filesSelectAll,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: c.selectAll,
    ),
    KdIconButton(
      icon: Icons.close_rounded,
      tooltip: l10n.filesCancelSelection,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: c.clearSelection,
    ),
  ];

  Widget? _bottom(AppLocalizations l10n, FilePaneController c) {
    final hasStrip = _transfers.visible.isNotEmpty;
    if (!hasStrip && !c.selecting) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasStrip)
          TransferStrip(
            model: _transfers,
            onTap: () => unawaited(showTransfersSheet(context, _transfers)),
          ),
        if (hasStrip && c.selecting) const SizedBox(height: KdTokens.s8),
        if (c.selecting) _selectionBar(l10n, c),
      ],
    );
  }

  Widget _selectionBar(AppLocalizations l10n, FilePaneController c) {
    final t = context.kd;
    if (_side == FileSide.local) {
      return FilledButton.icon(
        onPressed: () => unawaited(_startTransfer(upload: true)),
        icon: const Icon(Icons.upload_rounded, size: 20),
        label: Text(l10n.filesUpload),
      );
    }
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => unawaited(_startTransfer(upload: false)),
            icon: const Icon(Icons.download_rounded, size: 20),
            label: Text(l10n.filesDownload),
          ),
        ),
        if (c.selection.length == 1) ...[
          const SizedBox(width: KdTokens.s8),
          IconButton.outlined(
            tooltip: l10n.filesRename,
            style: IconButton.styleFrom(fixedSize: const Size.square(48)),
            onPressed: () => unawaited(_rename()),
            icon: const Icon(Icons.drive_file_rename_outline_rounded),
          ),
        ],
        const SizedBox(width: KdTokens.s8),
        IconButton.outlined(
          tooltip: l10n.filesDelete,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(48),
            foregroundColor: t.danger,
            side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
          ),
          onPressed: () => unawaited(_delete()),
          icon: const Icon(Icons.delete_outline_rounded),
        ),
      ],
    );
  }
}

/// Two big segments, "This phone" and "Remote".
class _SideSwitch extends StatelessWidget {
  const _SideSwitch({required this.value, required this.onChanged});

  final FileSide value;
  final ValueChanged<FileSide> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    Widget segment(FileSide side, String label, IconData icon) {
      final selected = side == value;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(side),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              curve: KdTokens.curve,
              height: kdMinTouchTarget,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? (t.isDark ? t.accentSoft : t.surface) : Colors.transparent,
                borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
                border: Border.all(
                  color: selected
                      ? (t.isDark ? t.accent.withValues(alpha: 0.5) : t.outline)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: selected ? t.accent : t.textSecondary),
                  const SizedBox(width: KdTokens.s8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge!.copyWith(
                        color: selected ? (t.isDark ? t.accent : t.textPrimary) : t.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 1),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        children: [
          segment(FileSide.local, l10n.filesTabLocal, Icons.smartphone_rounded),
          segment(FileSide.remote, l10n.filesTabRemote, Icons.computer_rounded),
        ],
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      constraints: const BoxConstraints(minWidth: 16),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(99)),
      child: Text(
        '$count',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.onAccent, fontSize: 10),
      ),
    );
  }
}
