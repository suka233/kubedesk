import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../util/labels.dart';
import '../account/account_support.dart' show showToastOn;
import '../chat/chat_sheet.dart';
import '../collab/session_collab.dart';
import '../collab/session_follow.dart';
import 'clipboard_row.dart';
import 'display_names.dart';
import 'peer_platform.dart';
import 'session_assist.dart';
import 'session_camera.dart';
import 'session_clipboard.dart';
import 'session_codec.dart';
import 'session_display_prefs.dart';
import 'session_elevation.dart';
import 'session_live.dart';
import 'session_voice.dart';
import 'session_windows.dart';
import 'touch_mode_choices.dart';
import 'view_controller.dart';

/// What the options sheet can ask the session page to do.
class SessionActions {
  const SessionActions({
    required this.openFiles,
    required this.openChat,
    required this.showHelp,
    required this.ctrlAltDel,
    required this.disconnect,
    this.power,
    this.collab,
    this.follow,
    this.elevation,
    this.requestElevation,
    this.voice,
    this.startVoice,
    this.camera,
    this.viewCamera,
    this.windows,
    this.switchWindows,
    this.enterWorkspace,
    this.leaveWorkspace,
    this.clipboard,
  });

  final VoidCallback openFiles;
  final VoidCallback openChat;
  final VoidCallback showHelp;
  final VoidCallback ctrlAltDel;
  final VoidCallback disconnect;

  /// Runs a power action of the other computer; null hides the power entries.
  final PowerRunner? power;

  /// The other people on the computer; null where the session has none.
  final SessionCollab? collab;

  /// Whether the picture follows the person who operates; null where the session has no
  /// collaboration. Picking a display by hand pauses it.
  final SessionFollow? follow;

  /// The request for administrator permission; null when the session cannot
  /// have one. Its row is there only while the other computer can switch.
  final ElevationLive? elevation;

  /// Asks the other side for administrator permission.
  final VoidCallback? requestElevation;

  /// The voice call of the session; null when there is no voice interface. Its
  /// row is there only while the other side supports voice and the session may
  /// use it.
  final VoiceLive? voice;

  /// Places the call.
  final VoidCallback? startVoice;

  /// The other computer's camera; null where there is no camera interface. Its
  /// row is there only while the other side can show one and no rule forbids it.
  final CameraLive? camera;

  /// Opens the page of the camera.
  final VoidCallback? viewCamera;

  /// The Windows sessions of the other computer; null where the session has no
  /// such choice. The row to switch is there only while there is more than one.
  final WindowsSessionsLive? windows;

  /// Opens the list of Windows sessions.
  final VoidCallback? switchWindows;

  /// Starts the window workspace; null when the other computer offers none (or
  /// the phone is in it already).
  final VoidCallback? enterWorkspace;

  /// Leaves the window workspace; null while the phone is not in it.
  final VoidCallback? leaveWorkspace;

  /// The phone's own clipboard; null where the system takes care of it.
  final SessionClipboard? clipboard;
}

/// Opens the options sheet of a session.
Future<void> showSessionOptions(
  BuildContext context, {
  required RemoteSession session,
  required SessionLive live,
  required RemoteViewController view,
  required SessionDisplayPrefs display,
  required ChatUnread unread,
  required SessionActions actions,
}) => showKdSheet<void>(
  context,
  title: context.l10n.sessionMoreTitle,
  builder: (_) => _OptionsBody(
    session: session,
    live: live,
    view: view,
    display: display,
    unread: unread,
    actions: actions,
  ),
);

String qualityLabel(AppLocalizations l, QualityPreset p) => switch (p.kind) {
  QualityKind.speed => l.sessionQualitySpeed,
  QualityKind.balanced => l.sessionQualityBalanced,
  QualityKind.quality => l.sessionQualityQuality,
  _ => l.sessionQualityAuto,
};

class _OptionsBody extends StatefulWidget {
  const _OptionsBody({
    required this.session,
    required this.live,
    required this.view,
    required this.display,
    required this.unread,
    required this.actions,
  });

  final RemoteSession session;
  final SessionLive live;
  final RemoteViewController view;
  final SessionDisplayPrefs display;
  final ChatUnread unread;
  final SessionActions actions;

  @override
  State<_OptionsBody> createState() => _OptionsBodyState();
}

class _OptionsBodyState extends State<_OptionsBody> {
  RemoteSession get _s => widget.session;

  void _close() => Navigator.of(context).pop();

  /// Closes the sheet first, then runs [action] on the session page.
  void _then(VoidCallback action) {
    _close();
    action();
  }

  Future<void> _pickQuality() async {
    final l = context.l10n;
    final picked = await showKdSheet<QualityPreset>(
      context,
      title: l.sessionPickQuality,
      builder: (context) => _PickList<QualityPreset>(
        value: _s.quality,
        options: [
          for (final p in [
            QualityPreset.auto,
            QualityPreset.speed,
            QualityPreset.balanced,
            QualityPreset.quality,
          ])
            _PickOption(p, qualityLabel(l, p)),
        ],
      ),
    );
    if (picked != null) {
      await _s.setQuality(picked);
      if (mounted) setState(() {});
    }
  }

  Future<void> _pickCodec() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final view = CodecChoices(_s, widget.live.stats.value);
    final picked = await showKdSheet<VideoCodec>(
      context,
      title: l.sessionCodecTitle,
      builder: (context) => _PickList<VideoCodec>(
        value: view.ticked,
        options: [
          for (final codec in view.choices)
            _PickOption(
              codec,
              videoCodecName(l, codec),
              codec != VideoCodec.auto && view.inUse == codec ? l.sessionCodecInUse : null,
            ),
        ],
        footnote: view.note(l),
      ),
    );
    if (picked == null || picked == view.preferred) return;
    final result = await chooseVideoCodec(_s, picked);
    if (!mounted) return;
    if (result == VideoCodecSwitchResult.sent) {
      // The row follows the codec in use; nothing more to say.
      setState(() {});
      return;
    }
    // A notice would sit behind this sheet: leave it to show the picture and the toast.
    _close();
    showToastOn(
      messenger,
      result == null ? l.sessionCodecFailed : l.sessionCodecNextToast,
    );
  }

  Future<void> _pickDisplay() async {
    final l = context.l10n;
    final displays = widget.live.displays.value;
    final picked = await showKdSheet<int>(
      context,
      title: l.sessionPickDisplay,
      builder: (context) => _PickList<int>(
        value: widget.live.activeDisplay.value ?? displays.first.id,
        options: [
          for (final (:display, :name) in displayNames(l, displays))
            _PickOption(
              display.id,
              l.sessionDisplayItem(name, display.width, display.height),
              display.primary ? l.sessionDisplayPrimary : null,
            ),
        ],
      ),
    );
    if (picked == null) return;
    // The person chose what to look at: following the operator stops, until it is resumed.
    widget.actions.follow?.noteManualDisplay();
    await _s.selectDisplay(picked);
  }

  Future<void> _pickTouchMode() async {
    final prefs = MobilePrefs.instance;
    final picked = await pickTouchMode(context, prefs.touchMode);
    if (picked != null) await prefs.setTouchMode(picked);
  }

  Future<void> _setMacShortcuts(bool enabled) async {
    final failed = context.l10n.sessionMacShortcutsFailed;
    try {
      await _s.setMacShortcutMapping(enabled);
    } on Object {
      if (mounted) showKdToast(context, failed, tone: KdTone.danger);
    }
    if (mounted) setState(() {});
  }

  Future<void> _pickKeyboardMode() async {
    final l = context.l10n;
    final picked = await showKdSheet<KeyboardMode>(
      context,
      title: l.sessionMoreKeyboardMode,
      builder: (context) => _PickList<KeyboardMode>(
        value: _s.keyboardMode,
        options: [
          _PickOption(KeyboardMode.mapped, l.sessionKeyboardMapped, l.sessionKeyboardMappedHint),
          _PickOption(
            KeyboardMode.translate,
            l.sessionKeyboardTranslate,
            l.sessionKeyboardTranslateHint,
          ),
        ],
      ),
    );
    if (picked != null) {
      await _s.setKeyboardMode(picked);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final live = widget.live;
    // The other side can change what is allowed while the sheet is open.
    return ListenableBuilder(
      listenable: Listenable.merge([?live.grants]),
      builder: (context, _) => _buildList(context, l, t, text, live),
    );
  }

  Widget _buildList(
    BuildContext context,
    AppLocalizations l,
    KdTokens t,
    TextTheme text,
    SessionLive live,
  ) {
    final input = live.allowsInput;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      children: [
        KdSectionHeader(l.sessionMoreSectionPicture),
        ListenableBuilder(
          listenable: Listenable.merge([
            live.displays,
            live.activeDisplay,
            widget.view,
            widget.display,
          ]),
          builder: (context, _) {
            final displays = live.displays.value;
            final active = live.currentDisplay;
            final percent = (widget.view.zoom * 100).round();
            return KdListGroup(
              children: [
                if (displays.length > 1 && active != null)
                  KdNavRow(
                    icon: Icons.desktop_windows_outlined,
                    title: l.sessionMoreDisplays,
                    subtitle: l.sessionDisplayItem(
                      displayNameOf(l, displays, active),
                      active.width,
                      active.height,
                    ),
                    onTap: _pickDisplay,
                  ),
                KdNavRow(
                  icon: Icons.high_quality_outlined,
                  title: l.sessionMoreQuality,
                  subtitle: qualityLabel(l, _s.quality),
                  onTap: _pickQuality,
                ),
                if (offersVideoCodecs(_s))
                  ListenableBuilder(
                    listenable: live.stats,
                    builder: (context, _) => KdNavRow(
                      key: const ValueKey('session-codec'),
                      icon: Icons.movie_filter_outlined,
                      title: l.sessionCodecTitle,
                      subtitle: CodecChoices(_s, live.stats.value).status(l),
                      onTap: () => unawaited(_pickCodec()),
                    ),
                  ),
                KdNavRow(
                  icon: Icons.fit_screen_outlined,
                  title: l.sessionMoreFit,
                  subtitle: l.sessionMoreZoom(percent),
                  onTap: () => _then(widget.view.reset),
                ),
                KdNavRow(
                  icon: Icons.zoom_in_map_rounded,
                  title: l.sessionMoreActual,
                  onTap: () => _then(() => widget.view.setZoom(1 / widget.view.fitScale)),
                ),
                KdNavRow(
                  key: const ValueKey('session-pref-cursor'),
                  icon: Icons.mouse_outlined,
                  title: l.sessionPrefShowCursor,
                  subtitle:
                      !widget.display.showRemoteCursor &&
                          MobilePrefs.instance.touchMode == TouchMode.touchpad
                      ? l.sessionPrefShowCursorOffTouchpad
                      : l.sessionPrefShowCursorHint,
                  trailing: Switch(
                    value: widget.display.showRemoteCursor,
                    onChanged: (v) => widget.display.showRemoteCursor = v,
                  ),
                  onTap: () => widget.display.showRemoteCursor = !widget.display.showRemoteCursor,
                ),
              ],
            );
          },
        ),
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.sessionMoreSectionInput),
        ListenableBuilder(
          listenable: Listenable.merge([live.viewOnly, MobilePrefs.instance]),
          builder: (context, _) {
            final prefs = MobilePrefs.instance;
            return KdListGroup(
              children: [
                if (widget.actions.enterWorkspace case final enter?)
                  KdNavRow(
                    key: const ValueKey('session-workspace-entry'),
                    icon: Icons.window_rounded,
                    title: l.wsEntryTitle,
                    subtitle: l.wsEntryHint,
                    onTap: () => _then(enter),
                  ),
                if (widget.actions.leaveWorkspace case final leave?)
                  KdNavRow(
                    key: const ValueKey('session-workspace-exit'),
                    icon: Icons.fullscreen_rounded,
                    title: l.wsExitTitle,
                    subtitle: l.wsExitHint,
                    onTap: () => _then(leave),
                  ),
                Dimmed(
                  dimmed: widget.actions.leaveWorkspace != null,
                  child: KdNavRow(
                    key: const ValueKey('session-touch-mode'),
                    icon: touchModeIcon(prefs.touchMode),
                    title: l.sessionMoreTouchMode,
                    subtitle: widget.actions.leaveWorkspace != null
                        ? l.wsModeLocked
                        : touchModeTitle(l, prefs.touchMode),
                    onTap: () => unawaited(_pickTouchMode()),
                  ),
                ),
                Dimmed(
                  dimmed: !input,
                  child: KdNavRow(
                    icon: Icons.visibility_outlined,
                    title: l.sessionMoreViewOnly,
                    subtitle: input ? l.sessionMoreViewOnlyHint : l.sessionAssistNotAllowed,
                    trailing: Switch(
                      value: live.viewOnly.value,
                      onChanged: input ? (v) => unawaited(_s.setViewOnly(v)) : null,
                    ),
                    onTap: input ? () => unawaited(_s.setViewOnly(!live.viewOnly.value)) : null,
                  ),
                ),
                Dimmed(
                  dimmed: !input,
                  child: KdNavRow(
                    icon: Icons.keyboard_alt_outlined,
                    title: l.sessionMoreKeyboardMode,
                    subtitle: _s.keyboardMode == KeyboardMode.mapped
                        ? l.sessionKeyboardMapped
                        : l.sessionKeyboardTranslate,
                    onTap: input ? _pickKeyboardMode : null,
                  ),
                ),
                Dimmed(
                  dimmed: !input,
                  child: KdNavRow(
                    key: const ValueKey('session-pref-swap'),
                    icon: Icons.swap_horiz_rounded,
                    title: l.sessionPrefSwapButtons,
                    subtitle: input ? l.sessionPrefSwapHint : l.sessionAssistNotAllowed,
                    trailing: ListenableBuilder(
                      listenable: widget.display,
                      builder: (context, _) => Switch(
                        value: widget.display.swapMouseButtons,
                        onChanged: input ? (v) => widget.display.swapMouseButtons = v : null,
                      ),
                    ),
                    onTap: input
                        ? () => widget.display.swapMouseButtons = !widget.display.swapMouseButtons
                        : null,
                  ),
                ),
                if (peerIsMac(_s))
                  Dimmed(
                    dimmed: !input,
                    child: KdNavRow(
                      key: const ValueKey('session-pref-mac-shortcuts'),
                      icon: Icons.keyboard_command_key_rounded,
                      title: l.sessionMacShortcuts,
                      subtitle: input ? l.sessionMacShortcutsHint : l.sessionAssistNotAllowed,
                      trailing: Switch(
                        value: _s.macShortcutMapping,
                        onChanged: input ? (v) => unawaited(_setMacShortcuts(v)) : null,
                      ),
                      onTap: input
                          ? () => unawaited(_setMacShortcuts(!_s.macShortcutMapping))
                          : null,
                    ),
                  ),
                _SpeedRow(prefs: prefs),
                KdNavRow(
                  icon: Icons.swipe_vertical_rounded,
                  title: l.sessionMoreNatural,
                  subtitle: l.sessionMoreNaturalHint,
                  trailing: Switch(
                    value: prefs.naturalScroll,
                    onChanged: (v) => unawaited(prefs.setNaturalScroll(v)),
                  ),
                  onTap: () => unawaited(prefs.setNaturalScroll(!prefs.naturalScroll)),
                ),
                KdNavRow(
                  icon: Icons.help_outline_rounded,
                  title: l.sessionMoreHelp,
                  onTap: () => _then(widget.actions.showHelp),
                ),
              ],
            );
          },
        ),
        if (live.assistance != null && widget.actions.power != null) ...[
          const SizedBox(height: KdTokens.s16),
          SessionAssistSection(
            session: _s,
            live: live,
            onPower: widget.actions.power!,
            collab: widget.actions.collab,
          ),
        ],
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.sessionMoreSectionTools),
        KdListGroup(
          children: [
            Dimmed(
              dimmed: !live.allowsFiles,
              child: KdNavRow(
                icon: Icons.folder_open_rounded,
                title: l.sessionMoreFiles,
                subtitle: live.allowsFiles ? null : l.sessionAssistNotAllowed,
                onTap: live.allowsFiles ? () => _then(widget.actions.openFiles) : null,
              ),
            ),
            ListenableBuilder(
              listenable: widget.unread,
              builder: (context, _) {
                final chat = live.allows(SessionPermission.chat);
                return Dimmed(
                  dimmed: !chat,
                  child: KdNavRow(
                    icon: Icons.chat_bubble_outline_rounded,
                    title: l.sessionMoreChat,
                    subtitle: chat ? null : l.sessionAssistNotAllowed,
                    trailing: !chat
                        ? const SizedBox.shrink()
                        : widget.unread.unread > 0
                        ? KdStatusPill(
                            label: '${widget.unread.unread}',
                            tone: KdTone.accent,
                            dot: false,
                          )
                        : Icon(Icons.chevron_right_rounded, color: t.textTertiary),
                    onTap: chat ? () => _then(widget.actions.openChat) : null,
                  ),
                );
              },
            ),
            if (widget.actions.voice case final voice?)
              ListenableBuilder(
                listenable: Listenable.merge([voice, live.grants, widget.actions.windows]),
                builder: (context, _) => voice.available && live.allows(SessionPermission.voice)
                    ? VoiceRow(
                        live: voice,
                        collab: widget.actions.collab,
                        blockedWhy: widget.actions.windows?.voiceBlockedReason(l),
                        onStart: () => _then(widget.actions.startVoice ?? () {}),
                      )
                    : const SizedBox.shrink(),
              ),
            if (widget.actions.camera case final camera?)
              CameraRow(live: camera, onTap: () => _then(widget.actions.viewCamera ?? () {})),
            if (widget.actions.windows case final windows?)
              WindowsSessionRow(
                live: windows,
                onTap: () => _then(widget.actions.switchWindows ?? () {}),
              ),
            if (widget.actions.clipboard case final clipboard?)
              AppClipboardRow(
                clipboard: clipboard,
                allowed: live.allowsClipboard,
                onOpenFiles: live.allowsFiles ? () => _then(widget.actions.openFiles) : null,
              )
            else
              _ClipboardRow(session: _s, allowed: live.allowsClipboard),
            Dimmed(
              dimmed: !input,
              child: KdNavRow(
                icon: Icons.keyboard_command_key_rounded,
                title: l.sessionMoreCtrlAltDel,
                subtitle: input ? null : l.sessionAssistNotAllowed,
                onTap: input ? () => _then(widget.actions.ctrlAltDel) : null,
              ),
            ),
            if (widget.actions.elevation case final elevation? when elevation.supported)
              _ElevationRow(
                live: elevation,
                inputAllowed: input,
                onRequest: () => _then(widget.actions.requestElevation ?? () {}),
              ),
            KdNavRow(
              icon: Icons.insights_outlined,
              title: l.sessionMoreInfo,
              subtitle: _s.peerName,
              onTap: () => unawaited(
                showKdSheet<void>(
                  context,
                  title: l.sessionMoreInfo,
                  builder: (_) => _InfoBody(session: _s, live: live),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: KdTokens.s16),
        KdListGroup(
          children: [
            KdNavRow(
              icon: Icons.power_settings_new_rounded,
              tone: KdTone.danger,
              title: l.sessionMoreDisconnect,
              trailing: const SizedBox.shrink(),
              onTap: () => _then(widget.actions.disconnect),
            ),
          ],
        ),
        SizedBox(height: text.bodySmall!.fontSize ?? 0),
      ],
    );
  }
}

class _SpeedRow extends StatelessWidget {
  const _SpeedRow({required this.prefs});

  final MobilePrefs prefs;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s8, KdTokens.s16, KdTokens.s4),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
            ),
            child: Icon(Icons.speed_rounded, size: 20, color: t.textSecondary),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.sessionMoreSpeed,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w500),
                ),
                Slider(
                  value: prefs.pointerSpeed,
                  min: MobilePrefs.minSpeed,
                  max: MobilePrefs.maxSpeed,
                  divisions: 20,
                  label: '${prefs.pointerSpeed.toStringAsFixed(1)}×',
                  onChanged: (v) => unawaited(prefs.setPointerSpeed(v)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ClipboardRow extends StatefulWidget {
  const _ClipboardRow({required this.session, this.allowed = true});

  final RemoteSession session;

  /// False when the other side allows neither reading nor writing.
  final bool allowed;

  @override
  State<_ClipboardRow> createState() => _ClipboardRowState();
}

class _ClipboardRowState extends State<_ClipboardRow> {
  StreamSubscription<bool>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.session.clipboard.enabledChanges.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final clip = widget.session.clipboard;
    final last = clip.last;
    final allowed = widget.allowed;
    return Dimmed(
      dimmed: !allowed,
      child: KdNavRow(
        icon: Icons.content_paste_rounded,
        title: l.sessionMoreClipboard,
        subtitle: !allowed
            ? l.sessionAssistNotAllowed
            : last == null
            ? (clip.enabled ? l.sessionClipboardOn : l.sessionClipboardOff)
            : (last.direction == ClipboardDirection.sent
                  ? l.sessionClipboardSent(last.summary)
                  : l.sessionClipboardReceived(last.summary)),
        trailing: Switch(
          value: clip.enabled,
          onChanged: allowed ? (v) => unawaited(clip.setEnabled(v)) : null,
        ),
        onTap: allowed ? () => unawaited(clip.setEnabled(!clip.enabled)) : null,
      ),
    );
  }
}

class _PickOption<T> {
  const _PickOption(this.value, this.label, [this.hint]);

  final T value;
  final String label;
  final String? hint;
}

/// A list of single-choice rows; tapping one closes the sheet with its value.
/// A [footnote] goes under the list.
class _PickList<T> extends StatelessWidget {
  const _PickList({required this.value, required this.options, this.footnote});

  final T value;
  final List<_PickOption<T>> options;
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      children: [
        KdListGroup(
          children: [
            for (final o in options)
              KdNavRow(
                title: o.label,
                subtitle: o.hint,
                trailing: o.value == value
                    ? Icon(Icons.check_rounded, color: t.accent)
                    : const SizedBox(width: 24),
                onTap: () => Navigator.of(context).pop(o.value),
              ),
          ],
        ),
        if (footnote case final note?)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: Text(
              note,
              key: const ValueKey('pick-footnote'),
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ),
      ],
    );
  }
}

class _InfoBody extends StatelessWidget {
  const _InfoBody({required this.session, required this.live});

  final RemoteSession session;
  final SessionLive live;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: live.stats,
      builder: (context, _) {
        final s = live.stats.value;
        Widget row(String label, String value, {String? spoken}) => KdNavRow(
          title: label,
          minHeight: 48,
          // A long value may take a second line (the traffic breaks between
          // sent and received) but never more than a little over half the
          // row, so that the label keeps its place at large text sizes too.
          trailing: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.55),
            child: Semantics(
              container: spoken != null,
              label: spoken,
              excludeSemantics: spoken != null,
              child: Text(
                value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: text.bodyLarge!.copyWith(
                  color: t.textSecondary,
                  fontFeatures: KdTheme.tabularFigures,
                ),
              ),
            ),
          ),
        );
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
          children: [
            KdListGroup(
              children: [
                row(l.sessionInfoPeer, session.peerName),
                // The path comes with a sentence on what it means, right under it.
                Column(
                  children: [
                    row(l.sessionInfoPath, linkPathLabel(l, s.path, route: s.directRoute)),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s16,
                        0,
                        KdTokens.s16,
                        KdTokens.s12,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          linkPathHint(l, s.path, route: s.directRoute),
                          key: const ValueKey('session-path-hint'),
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                      ),
                    ),
                  ],
                ),
                row(l.sessionInfoRtt, l.sessionUnitMs(s.rttMs)),
                row(l.sessionInfoFps, l.sessionUnitFps(s.fps.round())),
                row(l.sessionInfoBitrate, l.sessionUnitKbps(s.bitrateKbps)),
                row(
                  l.sessionInfoTraffic,
                  trafficText(l, sent: s.bytesSent, received: s.bytesReceived),
                  spoken: trafficSpoken(l, sent: s.bytesSent, received: s.bytesReceived),
                ),
                if (s.codec.isNotEmpty) row(l.sessionInfoCodec, s.codec),
                row(l.sessionInfoSas, session.sas),
              ],
            ),
            const SizedBox(height: KdTokens.s12),
            Text(l.sessionSasHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
          ],
        );
      },
    );
  }
}

/// Lists what each gesture does in each touch mode.
Future<void> showGestureHelp(BuildContext context) {
  final l = context.l10n;
  return showKdSheet<void>(
    context,
    title: l.sessionHelpTitle,
    builder: (context) {
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      Widget group(String title, List<(String, String)> rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KdSectionHeader(title),
          KdListGroup(
            children: [
              for (final (gesture, action) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s16,
                    vertical: KdTokens.s12,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Text(
                          gesture,
                          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        flex: 5,
                        child: Text(
                          action,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      );
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        children: [
          group(l.sessionModeTouchpad, [
            (l.sessionGestureSlide, l.sessionActionMoveCursor),
            (l.sessionGestureTap, l.sessionActionLeftClickAtCursor),
            (l.sessionGestureDoubleTap, l.sessionActionDoubleClickAtCursor),
            (l.sessionGestureHold, l.sessionActionMagnifier),
            (l.sessionGestureHoldLift, l.sessionActionRightClickAtCursor),
            (l.sessionGestureHoldSlide, l.sessionActionDragAtCursor),
            (l.sessionGestureTwoSlide, l.sessionActionMovePicture),
            (l.sessionGesturePinch, l.sessionActionZoom),
            (l.sessionGestureTwoTap, l.sessionActionFitPicture),
            (l.sessionGestureBarDrag, l.sessionActionBarDrag),
            (l.sessionGestureBarTap, l.sessionActionBarTap),
            (l.sessionGestureBarHold, l.sessionActionBarHold),
          ]),
          const SizedBox(height: KdTokens.s16),
          group(l.sessionModeDirect, [
            (l.sessionGestureTap, l.sessionActionLeftClickHere),
            (l.sessionGestureSlide, l.sessionActionDragHere),
            (l.sessionGestureHold, l.sessionActionRightClick),
            (l.sessionGestureTwoTap, l.sessionActionRightClick),
            (l.sessionGestureTwoSlide, l.sessionActionScrollOrMove),
            (l.sessionGesturePinch, l.sessionActionZoom),
          ]),
        ],
      );
    },
  );
}

/// Asks before ending the session; completes with true when confirmed.
Future<bool> confirmDisconnect(BuildContext context, String peerName) async {
  final l = context.l10n;
  final result = await showKdSheet<bool>(
    context,
    title: l.sessionDisconnectTitle(peerName),
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.sessionDisconnectBody,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
          const SizedBox(height: KdTokens.s20),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.kd.danger,
              foregroundColor: context.kd.isDark ? const Color(0xFF2A0A12) : Colors.white,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.sessionMoreDisconnect),
          ),
          const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.sessionKeepConnected),
          ),
        ],
      ),
    ),
  );
  return result ?? false;
}

/// The row of the options sheet that asks the other side for administrator
/// permission. It is greyed out, with the reason, while a request runs or the
/// session may not ask.
class _ElevationRow extends StatelessWidget {
  const _ElevationRow({required this.live, required this.inputAllowed, required this.onRequest});

  final ElevationLive live;
  final bool inputAllowed;
  final VoidCallback onRequest;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final enabled = live.canRequest && !live.busy && !live.administrator;
        final subtitle = switch ((live.busy, live.administrator, inputAllowed)) {
          (true, _, _) => l.sessionElevateEntryBusy,
          (_, true, _) => l.sessionElevateOn,
          (_, _, false) => l.sessionAssistNotAllowed,
          _ => l.sessionElevateEntryHint,
        };
        return Dimmed(
          dimmed: !enabled,
          child: KdNavRow(
            key: const ValueKey('session-elevation-entry'),
            icon: Icons.admin_panel_settings_outlined,
            title: l.sessionElevateEntry,
            subtitle: subtitle,
            onTap: enabled ? onRequest : null,
          ),
        );
      },
    );
  }
}
