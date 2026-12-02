import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../windowing/window_controls.dart';
import '../../windowing/workspace.dart';
import '../session/toolbar_menu_button.dart';
import 'camera_live.dart';
import 'camera_picker.dart';
import 'camera_texts.dart';

/// Builds the picture of the camera; the running application shows the native
/// texture, a preview or a test can show something else.
typedef CameraPictureBuilder = Widget Function(BuildContext context, CameraViewState state);

/// Content of a camera tab: the picture of one camera of the other computer
/// with a bar to switch to another camera or close it, and, instead of the
/// picture, what the request is waiting for or why it ended.
///
/// The desktop picture of the session is not touched: this is a tab of its own.
class CameraPage extends StatefulWidget {
  const CameraPage({super.key, required this.session, this.client, this.pictureBuilder});

  final RemoteSession session;

  /// The camera interface to use; the running client's when null.
  final CameraClient? client;
  final CameraPictureBuilder? pictureBuilder;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> {
  CameraLive? _live;
  String _lastTitle = '';

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _live = CameraLive.forSession(widget.session, client: widget.client)?..addListener(_onChanged);
  }

  @override
  void didUpdateWidget(CameraPage old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _live?.removeListener(_onChanged);
      _attach();
    }
  }

  @override
  void dispose() {
    _live?.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  String get _peer => nameOrId(widget.session.peerName, widget.session.peerId);

  /// The tab carries the camera and the device it comes from, as soon as there
  /// are words for it.
  void _syncTitle() {
    final tab = TabScope.maybeOf(context)?.tab;
    if (tab == null || tab.kind != TabKind.camera) return;
    final title = context.l10n.cameraTabTitle(_peer);
    if (title == _lastTitle && tab.title == title) return;
    _lastTitle = title;
    if (tab.title == title) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (tab.title != title) tab.defaultTitle = title;
    });
  }

  void _closeTab() {
    final tab = TabScope.maybeOf(context)?.tab;
    if (tab != null) {
      WindowScope.of(context).closeTab(tab.id);
    } else {
      unawaited(_live?.close().catchError((Object _) {}));
    }
  }

  Future<void> _choose() async {
    final live = _live;
    if (live == null) return;
    final device = await showCameraPicker(context, live: live, peerName: _peer);
    if (device == null || !mounted) return;
    await _ask(live.inUse ? live.switchTo : live.open, device);
  }

  Future<void> _ask(Future<void> Function(CameraDevice) action, CameraDevice device) async {
    try {
      await action(device);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.cameraRequestFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    _syncTitle();
    final t = context.kd;
    final live = _live;
    return ColoredBox(
      color: t.videoBackdrop,
      child: Column(
        children: [
          if (live != null)
            _CameraBar(
              live: live,
              peer: _peer,
              onSwitch: (device) => unawaited(_ask(live.switchTo, device)),
              onClose: _closeTab,
            ),
          Expanded(
            child: StreamBuilder<SessionState>(
              stream: widget.session.state,
              initialData: widget.session.currentState,
              builder: (context, snapshot) {
                final ended = (snapshot.data ?? widget.session.currentState).isClosed;
                return Padding(
                  padding: const EdgeInsets.all(KdTokens.s16),
                  child: Center(
                    child: live == null || ended
                        ? _CameraStatus(
                            key: const ValueKey('camera-status-ended'),
                            icon: Icons.link_off_rounded,
                            tone: KdTone.neutral,
                            title: context.l10n.cameraPageEndedTitle,
                            body: context.l10n.cameraPageEndedBody,
                            actions: [
                              FilledButton(
                                key: const ValueKey('camera-close-tab'),
                                onPressed: _closeTab,
                                child: Text(context.l10n.sessionCloseTab),
                              ),
                            ],
                          )
                        : _body(context, live),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, CameraLive live) {
    final l = context.l10n;
    final peer = _peer;
    final state = live.state;
    if (state != null && live.viewing) {
      final texture = state.textureId;
      if (texture == null) {
        return _CameraStatus(
          key: const ValueKey('camera-status-no-picture'),
          busy: true,
          title: l.cameraPageNoPicture,
          actions: [_cancelButton(live)],
        );
      }
      return _Picture(
        key: const ValueKey('camera-picture'),
        state: state,
        builder: widget.pictureBuilder,
      );
    }
    if (live.waitingForConsent) {
      return _CameraStatus(
        key: const ValueKey('camera-status-waiting'),
        busy: true,
        title: l.cameraPageWaiting(peer),
        body: l.cameraPageWaitingHint,
        actions: [_cancelButton(live)],
      );
    }
    if (live.phase == CameraPhase.starting) {
      return _CameraStatus(
        key: const ValueKey('camera-status-starting'),
        busy: true,
        title: l.cameraPageStarting,
        body: l.cameraPageStartingHint,
        actions: [_cancelButton(live)],
      );
    }
    if (live.working) {
      return _CameraStatus(
        key: const ValueKey('camera-status-requesting'),
        busy: true,
        title: l.cameraPageRequesting,
        actions: [_cancelButton(live)],
      );
    }
    final failure = live.failure;
    if (failure != null) {
      final words = cameraFailureText(l, failure, peer);
      // Asking again helps where the other side can do something about it; a
      // camera that is gone or a rule that forbids it asks for another choice.
      final again =
          live.device != null &&
          failure != CameraFailure.notFound &&
          failure != CameraFailure.policyDisabled &&
          failure != CameraFailure.unavailable;
      return _CameraStatus(
        key: ValueKey('camera-status-${failure.name}'),
        icon: words.icon,
        tone: words.tone,
        title: words.title,
        body: words.body,
        actions: [
          if (again)
            FilledButton.icon(
              key: const ValueKey('camera-ask-again'),
              onPressed: () => unawaited(_ask(live.open, live.device!)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(l.cameraPageAskAgain),
            ),
          if (failure != CameraFailure.policyDisabled && failure != CameraFailure.unavailable)
            (again
                ? OutlinedButton(
                    key: const ValueKey('camera-choose'),
                    onPressed: () => unawaited(_choose()),
                    child: Text(l.cameraPageChoose),
                  )
                : FilledButton(
                    key: const ValueKey('camera-choose'),
                    onPressed: () => unawaited(_choose()),
                    child: Text(l.cameraPageChoose),
                  )),
          if (failure == CameraFailure.policyDisabled || failure == CameraFailure.unavailable)
            FilledButton(
              key: const ValueKey('camera-close-tab'),
              onPressed: _closeTab,
              child: Text(l.sessionCloseTab),
            ),
        ],
      );
    }
    return _CameraStatus(
      key: const ValueKey('camera-status-closed'),
      icon: Icons.videocam_off_outlined,
      title: l.cameraPageClosedTitle,
      body: l.cameraPageClosedBody,
      actions: [
        FilledButton(
          key: const ValueKey('camera-choose'),
          onPressed: () => unawaited(_choose()),
          child: Text(l.cameraPageChoose),
        ),
      ],
    );
  }

  Widget _cancelButton(CameraLive live) => OutlinedButton(
    key: const ValueKey('camera-cancel'),
    onPressed: () => unawaited(live.close().catchError((Object _) {})),
    child: Text(context.l10n.actionCancel),
  );
}

/// The bar over the picture: which camera, switching, closing.
class _CameraBar extends StatelessWidget {
  const _CameraBar({
    required this.live,
    required this.peer,
    required this.onSwitch,
    required this.onClose,
  });

  final CameraLive live;
  final String peer;
  final ValueChanged<CameraDevice> onSwitch;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final device = live.device;
        final id = live.state?.deviceId;
        final name = device != null
            ? cameraDisplayName(l, device.id, device.name)
            : (id != null && id > 0)
            ? cameraDisplayName(l, id, live.nameOf(id))
            : l.cameraPageLive;
        final width = live.width;
        final height = live.height;
        final subtitle = [
          peer,
          if (live.viewing && width != null && height != null) cameraSizeText(width, height),
        ].join('  ·  ');
        final devices = live.devices;
        return Container(
          height: 52,
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 0),
          decoration: BoxDecoration(
            color: t.surfaceRaised,
            border: Border(bottom: BorderSide(color: t.outline)),
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: live.viewing ? t.successSoft : t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(
                  live.viewing ? Icons.videocam_rounded : Icons.videocam_outlined,
                  size: 18,
                  color: live.viewing ? t.success : t.textSecondary,
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      key: const ValueKey('camera-bar-name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall,
                    ),
                    Text(
                      subtitle,
                      key: const ValueKey('camera-bar-subtitle'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ],
                ),
              ),
              if (live.available)
                Theme(
                  data: Theme.of(context).copyWith(
                    menuButtonTheme: MenuButtonThemeData(
                      style: ButtonStyle(
                        minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
                        foregroundColor: WidgetStatePropertyAll(t.textPrimary),
                        iconColor: WidgetStatePropertyAll(t.textSecondary),
                      ),
                    ),
                  ),
                  child: ToolbarMenuButton(
                    key: const ValueKey('camera-switch'),
                    icon: Icons.cameraswitch_outlined,
                    tooltip: l.cameraPageSwitch,
                    enabled: true,
                    onOpenChanged: (open) {
                      if (open) unawaited(live.loadDevices());
                    },
                    children: [
                      if (devices == null || devices.isEmpty)
                        MenuItemButton(
                          child: Text(
                            devices == null ? l.cameraPickerLoading : l.cameraPickerEmptyTitle,
                          ),
                        ),
                      for (final d in devices ?? const <CameraDevice>[])
                        MenuItemButton(
                          key: ValueKey('camera-switch-${d.id}'),
                          leadingIcon: SizedBox(
                            width: 18,
                            child: d.id == id && live.inUse
                                ? const Icon(Icons.check_rounded, size: 18)
                                : null,
                          ),
                          onPressed: () => onSwitch(d),
                          child: Text(cameraDisplayName(l, d.id, d.name)),
                        ),
                    ],
                  ),
                ),
              KdIconButton(
                key: const ValueKey('camera-close'),
                icon: Icons.close_rounded,
                tooltip: l.cameraPageClose,
                tone: KdTone.danger,
                onPressed: onClose,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The picture, at the proportions of the camera, with rounded corners.
class _Picture extends StatelessWidget {
  const _Picture({super.key, required this.state, this.builder});

  final CameraViewState state;
  final CameraPictureBuilder? builder;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final width = (state.width ?? 16).toDouble();
    final height = (state.height ?? 9).toDouble();
    return Semantics(
      label: context.l10n.cameraPageLive,
      image: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: Colors.white.withValues(alpha: t.isDark ? 0.14 : 0.2)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 24)],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          child: AspectRatio(
            aspectRatio: width / height,
            child: builder?.call(context, state) ?? Texture(textureId: state.textureId!),
          ),
        ),
      ),
    );
  }
}

/// A card in the middle of the tab: the request is in progress, or this is why
/// it ended, with what to do next.
class _CameraStatus extends StatelessWidget {
  const _CameraStatus({
    super.key,
    required this.title,
    this.body,
    this.icon,
    this.tone = KdTone.neutral,
    this.busy = false,
    this.actions = const [],
  });

  final String title;
  final String? body;
  final IconData? icon;
  final KdTone tone;
  final bool busy;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      label: [title, ?body].join('. '),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          padding: const EdgeInsets.all(KdTokens.s24),
          decoration: BoxDecoration(
            color: t.surfaceRaised,
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            border: Border.all(color: t.outline),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(strokeWidth: 3, color: t.accent),
                  )
                else
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: tone.background(t),
                      borderRadius: BorderRadius.circular(KdTokens.rCard),
                    ),
                    child: Icon(
                      icon ?? Icons.videocam_outlined,
                      color: tone.foreground(t),
                    ),
                  ),
                const SizedBox(height: KdTokens.s16),
                Text(title, style: text.titleMedium, textAlign: TextAlign.center),
                if (body != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    body!,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: KdTokens.s20),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: KdTokens.s8,
                    runSpacing: KdTokens.s8,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
