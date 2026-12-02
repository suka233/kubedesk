import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'conflict_dialog.dart';
import 'file_pane.dart';
import 'file_pane_controller.dart';
import 'name_dialog.dart';
import 'path_ops.dart';
import 'transfer_queue.dart';

/// Two-pane file manager (this computer and the remote device) with a
/// transfer queue. Adapts to the space it is given: side by side from 700 px
/// wide, otherwise one pane at a time.
class FileManagerPanel extends StatefulWidget {
  const FileManagerPanel({super.key, required this.session});

  final RemoteSession session;

  @override
  State<FileManagerPanel> createState() => _FileManagerPanelState();
}

class _FileManagerPanelState extends State<FileManagerPanel> {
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
  final FocusNode _localFocus = FocusNode(debugLabel: 'local file pane');
  final FocusNode _remoteFocus = FocusNode(debugLabel: 'remote file pane');
  StreamSubscription<List<TransferJob>>? _jobsSub;

  List<TransferJob> _jobs = const [];
  final Map<String, TransferState> _lastStates = {};
  final Set<String> _prompted = {};
  final List<TransferJob> _pendingPrompts = [];
  bool _dialogOpen = false;
  FilePaneSide _narrowSide = FilePaneSide.local;
  String? _opError;

  @override
  void initState() {
    super.initState();
    unawaited(_local.start());
    unawaited(_remote.start());
    _jobsSub = _files.jobs.listen(_onJobs);
    // Jobs that were already there (the panel may have been closed meanwhile).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onJobs(_files.currentJobs, initial: true);
    });
  }

  @override
  void dispose() {
    unawaited(_jobsSub?.cancel());
    _local.dispose();
    _remote.dispose();
    _localFocus.dispose();
    _remoteFocus.dispose();
    super.dispose();
  }

  // Jobs -------------------------------------------------------------------

  void _onJobs(List<TransferJob> jobs, {bool initial = false}) {
    if (!mounted) return;
    for (final j in jobs) {
      final before = _lastStates[j.id];
      if (!initial &&
          j.state == TransferState.done &&
          before != null &&
          before != TransferState.done) {
        unawaited(
          j.direction == TransferDirection.upload ? _remote.refresh() : _local.refresh(),
        );
      }
      _lastStates[j.id] = j.state;
      final c = j.conflict;
      if (j.state == TransferState.conflict && c != null) {
        final key = '${j.id}|${c.fileName}';
        if (_prompted.add(key)) _pendingPrompts.add(j);
      }
    }
    setState(() => _jobs = jobs);
    unawaited(_drainPrompts());
  }

  /// Shows conflict dialogs one after the other.
  Future<void> _drainPrompts() async {
    if (_dialogOpen || !mounted) return;
    while (_pendingPrompts.isNotEmpty && mounted) {
      final job = _pendingPrompts.removeAt(0);
      final current = _jobs.where((j) => j.id == job.id).firstOrNull;
      if (current == null || current.state != TransferState.conflict) continue;
      if (!mounted) return;
      _dialogOpen = true;
      final answer = await TransferConflictDialog.show(context, current);
      _dialogOpen = false;
      if (answer == null || !mounted) continue;
      if (answer.applyToAll) _pendingPrompts.removeWhere((j) => j.id == job.id);
      await _guard(
        () => _files.resolveConflict(
          job.id,
          answer.policy,
          applyToAll: answer.applyToAll,
        ),
      );
    }
  }

  void _reopenConflict(TransferJob job) {
    _pendingPrompts.add(job);
    unawaited(_drainPrompts());
  }

  // Operations -------------------------------------------------------------

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
      if (mounted && _opError != null) setState(() => _opError = null);
    } catch (_) {
      if (mounted) setState(() => _opError = context.l10n.filesOpFailed);
    }
  }

  Future<void> _upload() async {
    final paths = _local.selectedPaths;
    if (paths.isEmpty) return;
    await _guard(() => _files.upload(paths, _remote.path));
  }

  Future<void> _download() async {
    final paths = _remote.selectedPaths;
    if (paths.isEmpty) return;
    await _guard(() => _files.download(paths, _local.path));
  }

  Future<void> _drop(FileDragPayload payload) async {
    final paths = payload.paths;
    if (paths.isEmpty) return;
    if (payload.source == FilePaneSide.local) {
      await _guard(() => _files.upload(paths, _remote.path));
    } else {
      await _guard(() => _files.download(paths, _local.path));
    }
  }

  Future<void> _newFolder() async {
    final l10n = context.l10n;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => NameDialog(
        title: l10n.filesNewFolderTitle,
        confirmLabel: l10n.filesNewFolderCreate,
        initial: l10n.filesNewFolderDefault,
        icon: Icons.create_new_folder_outlined,
        exists: _remote.nameExists,
      ),
    );
    if (name == null || !mounted) return;
    await _guard(
      () => _files.mkdirRemote(_remote.ops.join(_remote.path, name)),
    );
    await _remote.refresh();
    _remote.selectOnly(name);
  }

  Future<void> _rename() async {
    final sel = _remote.selectedEntries;
    if (sel.length != 1) return;
    final old = sel.first.name;
    final l10n = context.l10n;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => NameDialog(
        title: l10n.filesRenameTitle,
        confirmLabel: l10n.filesRename,
        initial: old,
        exists: _remote.nameExists,
      ),
    );
    if (name == null || !mounted) return;
    await _guard(
      () => _files.renameRemote(
        _remote.ops.join(_remote.path, old),
        _remote.ops.join(_remote.path, name),
      ),
    );
    await _remote.refresh();
    _remote.selectOnly(name);
  }

  Future<void> _delete() async {
    final paths = _remote.selectedPaths;
    if (paths.isEmpty) return;
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => KdDialog(
        title: l10n.filesDeleteTitle(paths.length),
        icon: Icons.delete_outline_rounded,
        tone: KdTone.danger,
        maxWidth: 420,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: ctx.kd.danger,
              foregroundColor: ctx.kd.isDark ? const Color(0xFF2A0A12) : Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.filesDelete),
          ),
        ],
        child: Text(l10n.filesDeleteBody),
      ),
    );
    if (ok != true || !mounted) return;
    await _guard(() async {
      for (final p in paths) {
        await _files.removeRemote(p);
      }
    });
    await _remote.refresh();
  }

  // Build ------------------------------------------------------------------

  FilePane _localPane() => FilePane(
    controller: _local,
    side: FilePaneSide.local,
    title: context.l10n.filesPaneLocal,
    focusNode: _localFocus,
    onDrop: (p) => unawaited(_drop(p)),
    onTransfer: () => unawaited(_upload()),
  );

  FilePane _remotePane() => FilePane(
    controller: _remote,
    side: FilePaneSide.remote,
    title: context.l10n.filesPaneRemote(widget.session.peerName),
    compactTitle: widget.session.peerName,
    focusNode: _remoteFocus,
    onDrop: (p) => unawaited(_drop(p)),
    onTransfer: () => unawaited(_download()),
    onNewFolder: () => unawaited(_newFolder()),
    onRename: () => unawaited(_rename()),
    onDelete: () => unawaited(_delete()),
    errorMessage: _opError,
    onDismissError: () => setState(() => _opError = null),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_local, _remote]),
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 700;
          // Whatever is left below the panes, which need about 170 px at least.
          final reserved = 24 + 8 + 40 + (wide ? 0 : 48) + 170;
          final queueMax = (box.maxHeight - reserved).clamp(0.0, 220.0);
          return Padding(
            padding: const EdgeInsets.all(KdTokens.s12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!wide) ...[
                  _narrowHeader(context),
                  const SizedBox(height: KdTokens.s8),
                ],
                Expanded(
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: _localPane()),
                            _TransferColumn(
                              canUpload: _local.selection.isNotEmpty,
                              canDownload: _remote.selection.isNotEmpty,
                              onUpload: () => unawaited(_upload()),
                              onDownload: () => unawaited(_download()),
                            ),
                            Expanded(child: _remotePane()),
                          ],
                        )
                      : (_narrowSide == FilePaneSide.local ? _localPane() : _remotePane()),
                ),
                const SizedBox(height: KdTokens.s8),
                TransferQueue(
                  jobs: _jobs,
                  maxListHeight: queueMax,
                  onPause: (j) => unawaited(_guard(() => _files.pause(j.id))),
                  onResume: (j) => unawaited(_guard(() => _files.resume(j.id))),
                  onCancel: (j) => unawaited(_guard(() => _files.cancel(j.id))),
                  onResolve: _reopenConflict,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _narrowHeader(BuildContext context) {
    final l10n = context.l10n;
    final isLocal = _narrowSide == FilePaneSide.local;
    return Row(
      children: [
        Expanded(
          child: KdSegmented<FilePaneSide>(
            expand: true,
            value: _narrowSide,
            onChanged: (v) => setState(() => _narrowSide = v),
            options: [
              KdSegment(
                FilePaneSide.local,
                l10n.filesPaneLocalShort,
                icon: Icons.laptop_mac_rounded,
              ),
              KdSegment(
                FilePaneSide.remote,
                l10n.filesPaneRemoteShort,
                icon: Icons.desktop_windows_outlined,
              ),
            ],
          ),
        ),
        const SizedBox(width: KdTokens.s8),
        Tooltip(
          message: isLocal ? l10n.filesUploadTooltip : l10n.filesDownloadTooltip,
          child: FilledButton.icon(
            onPressed: (isLocal ? _local : _remote).selection.isEmpty
                ? null
                : () => unawaited(isLocal ? _upload() : _download()),
            icon: Icon(
              isLocal ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 18,
            ),
            label: Text(isLocal ? l10n.filesUpload : l10n.filesDownload),
          ),
        ),
      ],
    );
  }
}

class _TransferColumn extends StatelessWidget {
  const _TransferColumn({
    required this.canUpload,
    required this.canDownload,
    required this.onUpload,
    required this.onDownload,
  });

  final bool canUpload;
  final bool canDownload;
  final VoidCallback onUpload;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      width: 84,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _TransferButton(
            icon: Icons.arrow_forward_rounded,
            label: l10n.filesUpload,
            tooltip: l10n.filesUploadTooltip,
            onPressed: canUpload ? onUpload : null,
          ),
          const SizedBox(height: KdTokens.s20),
          _TransferButton(
            icon: Icons.arrow_back_rounded,
            label: l10n.filesDownload,
            tooltip: l10n.filesDownloadTooltip,
            onPressed: canDownload ? onDownload : null,
          ),
        ],
      ),
    );
  }
}

class _TransferButton extends StatelessWidget {
  const _TransferButton({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Tooltip(
      message: tooltip,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              minimumSize: const Size.square(40),
              fixedSize: const Size.square(40),
              padding: EdgeInsets.zero,
              shape: const CircleBorder(),
            ),
            child: Icon(icon, size: 20),
          ),
          const SizedBox(height: 6),
          // The caption is part of the target, like the button itself.
          MouseRegion(
            cursor: onPressed == null ? MouseCursor.defer : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPressed,
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelSmall!.copyWith(
                  color: onPressed == null ? t.textTertiary : t.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
