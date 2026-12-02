import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/collaboration_live.dart';
import 'session_assist.dart';
import 'session_assist_dialogs.dart';
import 'session_view_state.dart';
import 'toolbar_menu_button.dart';

/// Runs [call] and shows a failure as a toast on [context]. Returns whether
/// the call succeeded.
Future<bool> _guard(
  BuildContext context,
  Future<void> Function() call, {
  String? unsupported,
}) async {
  try {
    await call();
    return true;
  } on Object catch (error) {
    if (context.mounted) toastAssistError(context, error, unsupported: unsupported);
    return false;
  }
}

/// Audio button: a popover with the on/off switch and the volume.
class AudioControl extends StatelessWidget {
  const AudioControl({super.key, required this.assist, required this.onOpenChanged});

  final SessionAssistLive assist;
  final ValueChanged<bool> onOpenChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([assist.state, assist.granted]),
      builder: (context, _) {
        final on = assist.state.value.audioEnabled;
        final allowed = assist.allows(SessionPermission.audio);
        return ToolbarMenuButton(
          icon: on ? Icons.volume_up_rounded : Icons.volume_off_rounded,
          tooltip: gatedTooltip(l, l.sessionAssistAudio, allowed: allowed),
          enabled: allowed,
          active: on,
          onOpenChanged: onOpenChanged,
          children: [_AudioPanel(assist: assist, toastContext: context)],
        );
      },
    );
  }
}

class _AudioPanel extends StatefulWidget {
  const _AudioPanel({required this.assist, required this.toastContext});

  final SessionAssistLive assist;
  final BuildContext toastContext;

  @override
  State<_AudioPanel> createState() => _AudioPanelState();
}

class _AudioPanelState extends State<_AudioPanel> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final assist = widget.assist;
    return ListenableBuilder(
      listenable: assist.state,
      builder: (context, _) {
        final state = assist.state.value;
        final volume = (_dragging ?? state.volume).clamp(0.0, 1.0);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: SizedBox(
            width: 264,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.sessionAssistAudioSwitch, style: text.bodyMedium),
                          Text(
                            l.sessionAssistAudioHint,
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: state.audioEnabled,
                      onChanged: (on) => unawaited(
                        _guard(
                          widget.toastContext,
                          () => assist.assistance.setAudio(enabled: on),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Tooltip(
                      message: l.sessionAssistVolume,
                      child: Icon(
                        volume == 0 ? Icons.volume_mute_rounded : Icons.volume_down_rounded,
                        size: 18,
                        color: state.audioEnabled ? t.textSecondary : t.textTertiary,
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        value: volume,
                        semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                        onChanged: state.audioEnabled ? (v) => setState(() => _dragging = v) : null,
                        onChangeEnd: (v) {
                          setState(() => _dragging = null);
                          unawaited(
                            _guard(
                              widget.toastContext,
                              () => assist.assistance.setAudio(enabled: true, volume: v),
                            ),
                          );
                        },
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: Text(
                        '${(volume * 100).round()}%',
                        textAlign: TextAlign.end,
                        style: text.bodySmall!.copyWith(
                          color: state.audioEnabled ? t.textPrimary : t.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Privacy mode button: a popover with the switch and the input lock option.
class PrivacyControl extends StatelessWidget {
  const PrivacyControl({
    super.key,
    required this.assist,
    required this.view,
    required this.onOpenChanged,
  });

  final SessionAssistLive assist;
  final SessionViewState view;
  final ValueChanged<bool> onOpenChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([assist.state, assist.granted]),
      builder: (context, _) {
        final on = assist.state.value.privacyEnabled;
        final allowed = assist.allows(SessionPermission.privacy);
        return ToolbarMenuButton(
          icon: on ? Icons.hide_image_rounded : Icons.hide_image_outlined,
          tooltip: gatedTooltip(l, l.sessionAssistPrivacy, allowed: allowed),
          enabled: allowed,
          active: on,
          onOpenChanged: onOpenChanged,
          children: [_PrivacyPanel(assist: assist, view: view, toastContext: context)],
        );
      },
    );
  }
}

class _PrivacyPanel extends StatelessWidget {
  const _PrivacyPanel({required this.assist, required this.view, required this.toastContext});

  final SessionAssistLive assist;
  final SessionViewState view;
  final BuildContext toastContext;

  Future<bool> _apply(AppLocalizations l, {required bool enabled, required bool block}) => _guard(
    toastContext,
    () => assist.assistance.setPrivacy(enabled: enabled, blockLocalInput: block),
    unsupported: l.sessionAssistPrivacyUnsupported,
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([assist.state, view]),
      builder: (context, _) {
        final state = assist.state.value;
        final on = state.privacyEnabled;
        // Running privacy mode reports its own option; before that the
        // checkbox shows what will be used when it is switched on.
        final block = on ? state.privacyBlocksInput : view.pendingBlockLocalInput;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: SizedBox(
            width: 280,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.sessionAssistPrivacy, style: text.bodyMedium),
                          const SizedBox(height: 2),
                          Text(
                            l.sessionAssistPrivacyHint,
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: on,
                      onChanged: (v) => unawaited(_apply(l, enabled: v, block: block)),
                    ),
                  ],
                ),
                const Divider(height: 20),
                InkWell(
                  borderRadius: BorderRadius.circular(KdTokens.rSmall),
                  onTap: () => _toggleBlock(l, on: on, block: !block),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Checkbox(
                        value: block,
                        onChanged: (v) => _toggleBlock(l, on: on, block: v ?? false),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l.sessionAssistPrivacyBlockInput, style: text.bodyMedium),
                              Text(
                                l.sessionAssistPrivacyBlockInputHint,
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
            ),
          ),
        );
      },
    );
  }

  /// While privacy mode runs the option is sent to the core at once and the
  /// checkbox follows what the core reports back (a refusal changes nothing).
  /// Otherwise it is only remembered for the next time privacy mode is enabled.
  void _toggleBlock(AppLocalizations l, {required bool on, required bool block}) {
    if (!on) {
      view.pendingBlockLocalInput = block;
      return;
    }
    unawaited(_apply(l, enabled: true, block: block));
  }
}

/// The recording entry of the "more" menu: a red dot while recording; it opens
/// the dialog that starts or stops the recording.
class RecordMenuEntry extends StatelessWidget {
  const RecordMenuEntry({
    super.key,
    required this.session,
    required this.assist,
    required this.view,
    required this.dialogContext,
    required this.onDialogClosed,
  });

  final RemoteSession session;
  final SessionAssistLive assist;
  final SessionViewState view;

  /// A context that outlives the menu (the toolbar's): the dialog opens on it
  /// once the menu, and with it this entry, is gone.
  final BuildContext dialogContext;
  final VoidCallback onDialogClosed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: Listenable.merge([assist.state, assist.granted]),
      builder: (context, _) {
        final recording = assist.state.value.recordingPath != null;
        // A running recording can always be looked at, even if viewing was withdrawn.
        final allowed = recording || assist.allows(SessionPermission.view);
        final entry = MenuItemButton(
          leadingIcon: Icon(
            recording ? Icons.videocam_rounded : Icons.videocam_outlined,
            color: recording ? t.danger : null,
          ),
          trailingIcon: recording ? const KdStatusDot(tone: KdTone.danger, size: 7) : null,
          // The menu closes first; the dialog opens on the next frame so that
          // the focus handling of the closing menu cannot take it away.
          onPressed: allowed
              ? () => WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!dialogContext.mounted) return;
                  unawaited(() async {
                    await showRecordingDialog(
                      dialogContext,
                      session: session,
                      assist: assist,
                      view: view,
                    );
                    onDialogClosed();
                  }());
                })
              : null,
          child: Text(recording ? l.sessionAssistRecordingBadge : l.sessionAssistRecordTooltip),
        );
        return allowed ? entry : Tooltip(message: l.sessionAssistNotAllowed, child: entry);
      },
    );
  }
}

/// The remote power entry of the "more" menu: lock screen, sign out and
/// restart, each behind a confirmation.
class PowerMenuEntry extends StatelessWidget {
  const PowerMenuEntry({
    super.key,
    required this.assist,
    required this.view,
    required this.dialogContext,
    required this.onDialogClosed,
    this.collaboration,
  });

  final SessionAssistLive assist;
  final SessionViewState view;

  /// The people in the session. While several are connected the entry is for
  /// whoever operates, and the confirmation says how many it disconnects.
  final CollaborationLive? collaboration;

  /// A context that outlives the menu, like [RecordMenuEntry.dialogContext].
  final BuildContext dialogContext;
  final VoidCallback onDialogClosed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([assist.granted, collaboration]),
      builder: (context, _) {
        final allowed = assist.allows(SessionPermission.restart);
        if (!allowed) {
          return Tooltip(
            message: l.sessionAssistNotAllowed,
            child: MenuItemButton(
              leadingIcon: const Icon(Icons.restart_alt_rounded),
              child: Text(l.sessionAssistPower),
            ),
          );
        }
        if (collaboration?.restricted ?? false) {
          final t = context.kd;
          return Tooltip(
            message: l.collabRestrictedWhy,
            child: MenuItemButton(
              key: const ValueKey('power-menu-restricted'),
              leadingIcon: const Icon(Icons.restart_alt_rounded),
              style: ButtonStyle(
                foregroundColor: WidgetStatePropertyAll(t.textTertiary),
                iconColor: WidgetStatePropertyAll(t.textTertiary),
              ),
              // The reason is also written, as the tooltip is easily missed.
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l.sessionAssistPower),
                  Text(
                    l.collabRestrictedWhy,
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ),
            ),
          );
        }

        // The menu closes first; the dialog opens on the next frame so that the
        // focus handling of the closing menu cannot take it away.
        void ask(RemotePowerAction action) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!dialogContext.mounted) return;
            unawaited(() async {
              await showPowerConfirmation(
                dialogContext,
                assistance: assist.assistance,
                view: view,
                action: action,
                collaboration: collaboration,
              );
              onDialogClosed();
            }());
          });
        }

        return SubmenuButton(
          leadingIcon: const Icon(Icons.restart_alt_rounded),
          menuChildren: [
            MenuItemButton(
              leadingIcon: const Icon(Icons.lock_outline_rounded, size: 18),
              onPressed: () => ask(RemotePowerAction.lock),
              child: Text(l.sessionAssistPowerLock),
            ),
            MenuItemButton(
              leadingIcon: const Icon(Icons.logout_rounded, size: 18),
              onPressed: () => ask(RemotePowerAction.logout),
              child: Text(l.sessionAssistPowerLogout),
            ),
            MenuItemButton(
              leadingIcon: const Icon(Icons.restart_alt_rounded, size: 18),
              onPressed: () => ask(RemotePowerAction.restart),
              child: Text(l.sessionAssistPowerRestart),
            ),
          ],
          child: Text(l.sessionAssistPower),
        );
      },
    );
  }
}
