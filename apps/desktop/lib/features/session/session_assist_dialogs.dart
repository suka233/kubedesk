import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/reveal_in_folder.dart';
import '../collaboration/collaboration_live.dart';
import '../files/path_ops.dart';
import '../home/home_styles.dart';
import 'session_assist.dart';
import 'session_view_state.dart';

/// Suggested recording extension. The session reports the final container path.
const String kRecordingExtension = 'webm';

/// Where recordings go unless the user picks another folder.
Future<String> defaultRecordingFolder(FileTransfer files) async {
  final ops = PathOps(files.localSeparator);
  try {
    return ops.join(ops.join(await files.localHome(), 'Downloads'), 'KubeDesk');
  } on Object {
    return '';
  }
}

/// `<folder><sep><device>-<yyyyMMdd-HHmmss>.webm`, with characters that are
/// not allowed in file names replaced.
String recordingFilePath(PathOps ops, String folder, String peerName, DateTime at) {
  var name = peerName.trim().replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '-');
  name = name.replaceAll(RegExp(r'^-+|-+$'), '');
  if (name.isEmpty) name = 'session';
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';
  return ops.join(folder, '$name-$stamp.$kRecordingExtension');
}

ButtonStyle _dangerFilled(KdTokens t) => FilledButton.styleFrom(
  backgroundColor: t.danger,
  foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
);

// Power -----------------------------------------------------------------------

/// Asks for confirmation and then runs [action] on the other computer.
///
/// A restart offers to reconnect automatically (on by default). Failures are
/// shown as a toast on [context].
///
/// While several people are connected the other computer is asked first how
/// many of them the action disconnects, and the dialog says so. The action then
/// goes out with that number, reconnecting or not, so it is refused if somebody
/// came or went in the meantime. It is then asked again with the new number and
/// the dialog comes back, saying that the people changed.
Future<void> showPowerConfirmation(
  BuildContext context, {
  required SessionAssistance assistance,
  required SessionViewState view,
  required RemotePowerAction action,
  CollaborationLive? collaboration,
}) async {
  final restart = action == RemotePowerAction.restart;
  final group = collaboration != null && collaboration.multi;
  var changed = false;
  var wantsReconnect = true;
  while (true) {
    CollaborationPowerConfirmation? confirmation;
    if (group) {
      try {
        confirmation = await collaboration.access.preparePowerAction(action);
      } on Object catch (error) {
        if (context.mounted) toastAssistError(context, error);
        return;
      }
    }
    if (!context.mounted) return;
    final choice = await showDialog<bool>(
      context: context,
      builder: (_) => _PowerDialog(
        action: action,
        others: confirmation?.otherParticipants ?? 0,
        reconnect: wantsReconnect,
        countChanged: changed,
      ),
    );
    if (choice == null || !context.mounted) return;
    wantsReconnect = choice;
    final willReconnect = restart && choice;
    if (willReconnect) view.restartRequested = true;
    try {
      if (confirmation != null) {
        await collaboration!.access.confirmPowerAction(confirmation, reconnect: willReconnect);
      } else {
        await assistance.power(action, reconnect: willReconnect);
      }
      return;
    } on Object catch (error) {
      view.restartRequested = false;
      if (confirmation != null && _peopleChanged(error) && context.mounted) {
        changed = true;
        continue;
      }
      if (context.mounted) toastAssistError(context, error);
      return;
    }
  }
}

/// The other computer refused because the number of people it would disconnect
/// is not the one that was confirmed.
bool _peopleChanged(Object error) =>
    error is KdError && error.code == KdErrorCode.confirmationChanged;

/// Pops with the "reconnect" choice when confirmed, null when cancelled.
class _PowerDialog extends StatefulWidget {
  const _PowerDialog({
    required this.action,
    this.others = 0,
    this.reconnect = true,
    this.countChanged = false,
  });

  final RemotePowerAction action;

  /// How many other people this disconnects.
  final int others;

  /// Whether the box for reconnecting after a restart starts out ticked.
  final bool reconnect;

  /// The people who are connected changed since the viewer last confirmed, so
  /// they are asked once more.
  final bool countChanged;

  @override
  State<_PowerDialog> createState() => _PowerDialogState();
}

class _PowerDialogState extends State<_PowerDialog> {
  late bool _reconnect = widget.reconnect;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final (title, body, confirm, icon, tone) = switch (widget.action) {
      RemotePowerAction.lock => (
        l.sessionAssistLockTitle,
        l.sessionAssistLockBody,
        l.sessionAssistLockConfirm,
        Icons.lock_outline_rounded,
        KdTone.warning,
      ),
      RemotePowerAction.logout => (
        l.sessionAssistLogoutTitle,
        l.sessionAssistLogoutBody,
        l.sessionAssistLogoutConfirm,
        Icons.logout_rounded,
        KdTone.danger,
      ),
      RemotePowerAction.restart => (
        l.sessionAssistRestartTitle,
        l.sessionAssistRestartBody,
        l.sessionAssistRestartConfirm,
        Icons.restart_alt_rounded,
        KdTone.danger,
      ),
    };
    final restart = widget.action == RemotePowerAction.restart;
    return KdDialog(
      title: title,
      icon: icon,
      tone: tone,
      maxWidth: 440,
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.actionCancel)),
        FilledButton(
          style: tone == KdTone.danger ? _dangerFilled(t) : null,
          onPressed: () => Navigator.pop(context, _reconnect),
          child: Text(confirm),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(body, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          if (widget.countChanged) ...[
            const SizedBox(height: KdTokens.s12),
            Semantics(
              liveRegion: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 18, color: t.accent),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Text(
                      l.powerCountChanged,
                      key: const ValueKey('power-count-changed'),
                      style: text.bodyMedium!.copyWith(
                        fontWeight: FontWeight.w600,
                        color: t.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (widget.others > 0) ...[
            const SizedBox(height: KdTokens.s12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.groups_rounded, size: 18, color: t.warning),
                const SizedBox(width: KdTokens.s8),
                Expanded(
                  child: Text(
                    l.collabPowerOthers(widget.others),
                    key: const ValueKey('power-others-note'),
                    style: text.bodyMedium!.copyWith(
                      fontWeight: FontWeight.w600,
                      color: t.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (restart) ...[
            const SizedBox(height: KdTokens.s16),
            InkWell(
              borderRadius: BorderRadius.circular(KdTokens.rSmall),
              onTap: () => setState(() => _reconnect = !_reconnect),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: _reconnect,
                    onChanged: (v) => setState(() => _reconnect = v ?? false),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.sessionAssistRestartReconnect, style: text.bodyMedium),
                          const SizedBox(height: 2),
                          Text(
                            l.sessionAssistRestartReconnectHint,
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// Recording -------------------------------------------------------------------

/// Opens the recording dialog: choose a folder and start, or look at and stop
/// the running recording.
Future<void> showRecordingDialog(
  BuildContext context, {
  required RemoteSession session,
  required SessionAssistLive assist,
  required SessionViewState view,
}) => showDialog<void>(
  context: context,
  builder: (_) => RecordingDialog(session: session, assist: assist, view: view),
);

class RecordingDialog extends StatefulWidget {
  const RecordingDialog({
    super.key,
    required this.session,
    required this.assist,
    required this.view,
  });

  final RemoteSession session;
  final SessionAssistLive assist;
  final SessionViewState view;

  @override
  State<RecordingDialog> createState() => _RecordingDialogState();
}

class _RecordingDialogState extends State<RecordingDialog> {
  final TextEditingController _folder = TextEditingController();
  bool _busy = false;
  String? _error;

  PathOps get _ops => PathOps(widget.session.files.localSeparator);

  @override
  void initState() {
    super.initState();
    final remembered = widget.view.recordingFolder;
    if (remembered != null) {
      _folder.text = remembered;
    } else {
      unawaited(
        defaultRecordingFolder(widget.session.files).then((folder) {
          if (mounted && _folder.text.isEmpty) _folder.text = folder;
        }),
      );
    }
  }

  @override
  void dispose() {
    _folder.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final start = _folder.text.trim().isEmpty
        ? await widget.session.files.localHome()
        : _folder.text.trim();
    if (!mounted) return;
    final picked = await showFolderPicker(context, files: widget.session.files, start: start);
    if (picked != null && mounted) setState(() => _folder.text = picked);
  }

  Future<void> _run(Future<void> Function() call, {bool close = true}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await call();
      if (mounted && close) Navigator.pop(context);
    } on Object catch (error) {
      if (mounted) setState(() => _error = assistErrorMessage(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() {
    final folder = _folder.text.trim();
    widget.view.recordingFolder = folder;
    final path = recordingFilePath(_ops, folder, widget.session.peerName, DateTime.now());
    return _run(() => widget.assist.assistance.startRecording(path));
  }

  Future<void> _stop() => _run(widget.assist.assistance.stopRecording);

  Future<void> _reveal(String path) async {
    final opened = await revealInFolder(path);
    if (!opened && mounted) showKdToast(context, context.l10n.sessionAssistRecordRevealFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.assist.state, _folder]),
      builder: (context, _) {
        final state = widget.assist.state.value;
        final path = state.recordingPath;
        final recording = path != null;
        final error = _error == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: KdTokens.s12),
                child: Text(_error!, style: text.bodySmall!.copyWith(color: t.danger)),
              );
        return KdDialog(
          title: l.sessionAssistRecordTitle,
          icon: Icons.videocam_outlined,
          tone: recording ? KdTone.danger : KdTone.accent,
          maxWidth: 480,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(recording ? l.actionClose : l.actionCancel),
            ),
            if (recording)
              FilledButton(
                style: _dangerFilled(t),
                onPressed: _busy || state.recordingRequired ? null : _stop,
                child: Text(l.sessionAssistRecordStop),
              )
            else
              FilledButton(
                onPressed: _busy || _folder.text.trim().isEmpty ? null : _start,
                child: Text(l.sessionAssistRecordStart),
              ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (recording) ...[
                Text(
                  l.sessionAssistRecordingTo.toUpperCase(),
                  style: text.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
                ),
                const SizedBox(height: KdTokens.s4),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        path,
                        style: monoStyle(context, size: 13, weight: FontWeight.w400),
                      ),
                    ),
                    KdCopyButton(
                      text: () => path,
                      tooltip: l.sessionAssistRecordCopyPath,
                      copiedTooltip: l.actionCopied,
                    ),
                    if (canRevealInFolder)
                      KdIconButton(
                        key: const ValueKey('record-reveal'),
                        icon: Icons.folder_open_rounded,
                        tooltip: l.sessionAssistRecordReveal,
                        onPressed: () => unawaited(_reveal(path)),
                      ),
                  ],
                ),
                if (state.recordingRequired) ...[
                  const SizedBox(height: KdTokens.s16),
                  KdBanner(
                    tone: KdTone.warning,
                    title: l.sessionAssistRecordRequired,
                    icon: Icons.lock_outline_rounded,
                  ),
                ],
              ] else ...[
                Text(
                  l.sessionAssistRecordBody,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: KdTokens.s16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _folder,
                        enabled: !_busy,
                        autofocus: true,
                        style: monoStyle(context, size: 13, weight: FontWeight.w400),
                        decoration: InputDecoration(
                          labelText: l.sessionAssistRecordFolder,
                          isDense: true,
                        ),
                        onSubmitted: (_) {
                          if (!_busy && _folder.text.trim().isNotEmpty) unawaited(_start());
                        },
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                      onPressed: _busy ? null : _choose,
                      child: Text(l.sessionAssistRecordChoose),
                    ),
                  ],
                ),
              ],
              ?error,
            ],
          ),
        );
      },
    );
  }
}

// Folder picker ---------------------------------------------------------------

/// A small dialog to browse the folders of this computer. Resolves to the
/// chosen folder, or null when cancelled.
Future<String?> showFolderPicker(
  BuildContext context, {
  required FileTransfer files,
  required String start,
}) => showDialog<String>(
  context: context,
  builder: (_) => _FolderPickerDialog(files: files, start: start),
);

class _FolderPickerDialog extends StatefulWidget {
  const _FolderPickerDialog({required this.files, required this.start});

  final FileTransfer files;
  final String start;

  @override
  State<_FolderPickerDialog> createState() => _FolderPickerDialogState();
}

class _FolderPickerDialogState extends State<_FolderPickerDialog> {
  late final PathOps _ops = PathOps(widget.files.localSeparator);
  late String _path = _ops.normalize(widget.start);
  List<String> _folders = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open(_path, fallBackToParent: true));
  }

  /// Lists [path]. A start folder that does not exist yet (the default
  /// recording folder) falls back to the nearest parent that can be read.
  Future<void> _open(String path, {bool fallBackToParent = false}) async {
    setState(() => _loading = true);
    try {
      final entries = await widget.files.listLocal(path);
      if (!mounted) return;
      setState(() {
        _path = path;
        _folders = [
          for (final e in entries)
            if (e.isDir) e.name,
        ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        _failed = false;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      final parent = _ops.parent(path);
      if (fallBackToParent && parent != path) {
        await _open(parent, fallBackToParent: true);
        return;
      }
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final atRoot = _ops.isRoot(_path);
    return KdDialog(
      title: l.sessionAssistFolderTitle,
      icon: Icons.folder_open_rounded,
      maxWidth: 460,
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.actionCancel)),
        FilledButton(
          onPressed: _loading || _failed ? null : () => Navigator.pop(context, _path),
          child: Text(l.sessionAssistFolderSelect),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              KdIconButton(
                icon: Icons.arrow_upward_rounded,
                tooltip: l.sessionAssistFolderUp,
                onPressed: atRoot || _loading ? null : () => unawaited(_open(_ops.parent(_path))),
              ),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Text(
                  _path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 12.5, weight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s8),
          Container(
            height: 260,
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              border: Border.all(color: t.outline),
            ),
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                : _failed
                ? Center(
                    child: Text(
                      l.sessionAssistFolderError,
                      style: text.bodyMedium!.copyWith(color: t.danger),
                    ),
                  )
                : _folders.isEmpty
                ? Center(
                    child: Text(
                      l.sessionAssistFolderEmpty,
                      style: text.bodyMedium!.copyWith(color: t.textTertiary),
                    ),
                  )
                : Material(
                    type: MaterialType.transparency,
                    child: ListView.builder(
                      itemCount: _folders.length,
                      itemBuilder: (context, i) => ListTile(
                        dense: true,
                        leading: Icon(Icons.folder_rounded, size: 20, color: t.accent),
                        title: Text(_folders[i], maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => unawaited(_open(_ops.join(_path, _folders[i]))),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
