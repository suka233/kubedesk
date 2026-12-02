import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';

/// The camera interface of the running client, or null where there is none (or
/// no client has been set, as in a widget under test).
CameraClient? currentCameraClient() {
  try {
    return KubeDeskClient.instance.camera;
  } on Error {
    return null;
  }
}

/// The other computer's camera on one session, as the interface sees it: what
/// the core says about the request and the picture, the cameras that were
/// listed, and what became of the latest request.
class CameraLive extends ChangeNotifier {
  CameraLive(this.camera) : _state = camera.state {
    _sub = camera.changes.listen(_apply, onDone: _onEnded);
    unawaited(refresh());
  }

  final CameraSession camera;
  late final StreamSubscription<CameraViewState?> _sub;
  CameraViewState? _state;
  List<CameraDevice>? _devices;
  Object? _listError;
  bool _listing = false;
  bool _requesting = false;
  bool _policyDisabled = false;
  bool _ended = false;
  bool _disposed = false;
  CameraDevice? _wanted;

  /// Null while the camera is not known to work on this session.
  CameraViewState? get state => _state;

  /// The other side supports the camera and no policy forbids it: the row of the
  /// options is there.
  bool get available => _state != null && !_policyDisabled && !_ended;
  bool get policyDisabled => _policyDisabled;

  CameraPhase get phase => _state?.phase ?? CameraPhase.idle;

  /// A request is on its way, waits for the person at the other computer, or the
  /// camera is being opened.
  bool get working =>
      _requesting ||
      phase == CameraPhase.requesting ||
      phase == CameraPhase.awaitingConsent ||
      phase == CameraPhase.starting;

  bool get waitingForConsent => phase == CameraPhase.awaitingConsent;
  bool get viewing => phase == CameraPhase.viewing;

  /// Something was asked for and nothing has ended it yet.
  bool get inUse => working || viewing;

  /// Why the latest request or picture ended; null while it did not, or when it
  /// was closed on purpose.
  CameraFailure? get failure => phase == CameraPhase.idle ? _state?.failure : null;

  List<CameraDevice>? get devices => _devices;
  Object? get listError => _listError;
  bool get listing => _listing;

  /// The camera asked for or shown right now.
  CameraDevice? get device {
    final id = _state?.deviceId;
    final wanted = _wanted;
    if (wanted != null && (id == null || id == 0 || wanted.id == id)) return wanted;
    return _find(id) ?? wanted;
  }

  String? nameOf(int id) => _find(id)?.name;

  CameraDevice? _find(int? id) {
    if (id == null) return null;
    for (final d in _devices ?? const <CameraDevice>[]) {
      if (d.id == id) return d;
    }
    return null;
  }

  Future<void> refresh() async {
    try {
      _apply(await camera.refresh());
    } on Object {
      // Nothing to show if the core cannot say; the state stays as it was.
    }
  }

  /// Lists the other side's cameras. A policy that forbids them takes the row
  /// away.
  Future<void> loadDevices() async {
    if (_listing) return;
    _listing = true;
    _listError = null;
    // Told after the caller's frame: the first call often comes from initState.
    scheduleMicrotask(_notify);
    try {
      _devices = await camera.listCameras();
    } on Object catch (error) {
      _listError = error;
      if (_isPolicy(error)) _policyDisabled = true;
    } finally {
      _listing = false;
      _notify();
    }
  }

  /// Asks to see [device]. Throws the bridge's error when the request cannot even
  /// be made; how it goes is told through [state].
  Future<void> open(CameraDevice device) => _ask(device, camera.open);

  /// Closes the camera that is on and asks for [device].
  Future<void> switchTo(CameraDevice device) => _ask(device, camera.switchCamera);

  Future<void> _ask(CameraDevice device, Future<void> Function(int) action) async {
    _wanted = device;
    _requesting = true;
    _notify();
    try {
      await action(device.id);
    } on Object catch (error) {
      if (_isPolicy(error)) _policyDisabled = true;
      rethrow;
    } finally {
      _requesting = false;
      _notify();
    }
  }

  /// Cancels a request that waits, or closes the camera.
  Future<void> close() async {
    try {
      await camera.close();
    } finally {
      _notify();
    }
  }

  void _apply(CameraViewState? next) {
    final before = _state;
    _state = next;
    if (next?.failure == CameraFailure.policyDisabled) _policyDisabled = true;
    if (before?.phase == next?.phase &&
        before?.failure == next?.failure &&
        before?.id == next?.id &&
        before?.deviceId == next?.deviceId &&
        before?.textureId == next?.textureId &&
        before?.width == next?.width &&
        before?.height == next?.height) {
      return;
    }
    _notify();
  }

  void _onEnded() {
    _ended = true;
    _state = null;
    _notify();
  }

  static bool _isPolicy(Object error) =>
      error is KdError && error.code == CameraFailure.policyDisabled.code;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// The words, icon and colour for the end of a request to see a camera, as the
/// person who asked reads it.
class CameraFailureText {
  const CameraFailureText(this.title, this.body, this.icon, this.tone);

  final String title;
  final String body;
  final IconData icon;
  final KdTone tone;
}

/// Says what became of a request or a picture that ended with [failure], about
/// the other computer called [name].
CameraFailureText cameraFailureText(AppLocalizations l, CameraFailure failure, String name) =>
    switch (failure) {
      CameraFailure.denied => CameraFailureText(
        l.cameraFailDeniedTitle,
        l.cameraFailDeniedBody(name),
        Icons.block_rounded,
        KdTone.warning,
      ),
      CameraFailure.permissionDenied => CameraFailureText(
        l.cameraFailPermissionTitle,
        l.cameraFailPermissionBody(name),
        Icons.no_photography_outlined,
        KdTone.warning,
      ),
      CameraFailure.busy => CameraFailureText(
        l.cameraFailBusyTitle,
        l.cameraFailBusyBody,
        Icons.videocam_off_outlined,
        KdTone.warning,
      ),
      CameraFailure.revoked => CameraFailureText(
        l.cameraFailRevokedTitle,
        l.cameraFailRevokedBody(name),
        Icons.videocam_off_outlined,
        KdTone.neutral,
      ),
      CameraFailure.notFound => CameraFailureText(
        l.cameraFailNotFoundTitle,
        l.cameraFailNotFoundBody,
        Icons.search_off_rounded,
        KdTone.warning,
      ),
      CameraFailure.policyDisabled => CameraFailureText(
        l.cameraFailPolicyTitle,
        l.cameraFailPolicyBody(name),
        Icons.policy_outlined,
        KdTone.warning,
      ),
      CameraFailure.timeout => CameraFailureText(
        l.cameraFailTimeoutTitle,
        l.cameraFailTimeoutBody(name),
        Icons.timer_off_outlined,
        KdTone.warning,
      ),
      CameraFailure.unavailable => CameraFailureText(
        l.cameraFailUnavailableTitle,
        l.cameraFailUnavailableBody,
        Icons.link_off_rounded,
        KdTone.neutral,
      ),
      CameraFailure.failed => CameraFailureText(
        l.cameraFailTitle,
        l.cameraFailBody,
        Icons.error_outline_rounded,
        KdTone.danger,
      ),
    };

/// A camera as a person reads it: its own name, or "Camera 2" where only its
/// number is known.
String cameraDisplayName(AppLocalizations l, int id, [String? name]) =>
    (name != null && name.trim().isNotEmpty) ? name.trim() : l.cameraDeviceFallback(id);

/// The largest size a camera offers, or null when it names none.
CameraResolution? cameraLargest(CameraDevice device) {
  CameraResolution? best;
  for (final r in device.resolutions) {
    if (best == null || r.width * r.height > best.width * best.height) best = r;
  }
  return best;
}

/// The row of the options sheet that looks at a camera of the other computer. It
/// is not there where the other side cannot show one, or a rule forbids it.
class CameraRow extends StatelessWidget {
  const CameraRow({super.key, required this.live, required this.onTap});

  final CameraLive live;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        if (!live.available) return const SizedBox.shrink();
        return KdNavRow(
          key: const ValueKey('session-camera-entry'),
          icon: Icons.videocam_outlined,
          title: l.cameraEntry,
          subtitle: l.cameraEntryHint,
          onTap: onTap,
        );
      },
    );
  }
}

/// Builds the picture of the camera; the running application shows the native
/// texture, a test can show something else.
typedef CameraPictureBuilder = Widget Function(BuildContext context, CameraViewState state);

/// The page that shows the other computer's camera: the cameras to choose from,
/// what the request is waiting for or why it ended, and the picture, with a bar to
/// switch to another camera. Going back closes the camera and returns to the
/// session, which is left as it was.
class CameraPage extends StatefulWidget {
  const CameraPage({super.key, required this.live, required this.session, this.pictureBuilder});

  final CameraLive live;
  final RemoteSession session;
  final CameraPictureBuilder? pictureBuilder;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> {
  /// The list of cameras is up although a request or picture exists (switching).
  bool _choosing = false;

  CameraLive get _live => widget.live;

  @override
  void initState() {
    super.initState();
    _live.addListener(_onChanged);
    unawaited(_live.loadDevices());
  }

  @override
  void dispose() {
    _live.removeListener(_onChanged);
    // Leaving the page closes the camera: the picture is only shown here.
    if (_live.inUse) unawaited(_live.close().catchError((Object _) {}));
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  String get _peer => nameOrId(widget.session.peerName, widget.session.peerId);

  Future<void> _pick(CameraDevice device) async {
    final ask = _live.inUse ? _live.switchTo : _live.open;
    setState(() => _choosing = false);
    try {
      await ask(device);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.cameraRequestFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: t.videoBackdrop,
      body: SafeArea(
        child: StreamBuilder<SessionState>(
          stream: widget.session.state,
          initialData: widget.session.currentState,
          builder: (context, snapshot) {
            final ended = (snapshot.data ?? widget.session.currentState).isClosed;
            final live = _live;
            final id = live.state?.deviceId;
            final device = live.device;
            final name = device != null
                ? cameraDisplayName(l, device.id, device.name)
                : (id != null && id > 0)
                ? cameraDisplayName(l, id, live.nameOf(id))
                : l.cameraPageTitle;
            return Column(
              children: [
                Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
                  decoration: BoxDecoration(
                    color: t.surfaceRaised,
                    border: Border(bottom: BorderSide(color: t.outline)),
                  ),
                  child: Row(
                    children: [
                      KdIconButton(
                        key: const ValueKey('camera-back'),
                        icon: Icons.arrow_back_rounded,
                        tooltip: l.cameraPageBack,
                        size: 44,
                        iconSize: 22,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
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
                              [
                                _peer,
                                if (live.viewing && live.state?.width != null)
                                  '${live.state!.width}×${live.state!.height}',
                              ].join('  ·  '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                          ],
                        ),
                      ),
                      if (!ended && live.available && !_choosing)
                        KdIconButton(
                          key: const ValueKey('camera-switch'),
                          icon: Icons.cameraswitch_outlined,
                          tooltip: l.cameraPageSwitch,
                          size: 44,
                          iconSize: 22,
                          onPressed: () {
                            setState(() => _choosing = true);
                            unawaited(_live.loadDevices());
                          },
                        ),
                      if (!ended && live.inUse)
                        KdIconButton(
                          key: const ValueKey('camera-close'),
                          icon: Icons.videocam_off_outlined,
                          tooltip: l.cameraPageClose,
                          tone: KdTone.danger,
                          size: 44,
                          iconSize: 22,
                          onPressed: () => unawaited(live.close().catchError((Object _) {})),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(KdTokens.s12),
                    child: Center(child: ended ? _endedCard(context) : _body(context)),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _endedCard(BuildContext context) {
    final l = context.l10n;
    return _Status(
      key: const ValueKey('camera-status-ended'),
      icon: Icons.link_off_rounded,
      title: l.cameraPageEndedTitle,
      body: l.cameraPageEndedBody,
      actions: [
        FilledButton(
          key: const ValueKey('camera-back-to-session'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cameraPageBack),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final live = _live;
    final peer = _peer;
    final state = live.state;
    final showList = _choosing || (!live.inUse && live.failure == null);
    if (showList) {
      return _List(live: live, onPick: _pick, onCancel: _choosing ? _cancelChoosing : null);
    }
    if (state != null && live.viewing) {
      if (state.textureId == null) {
        return _Status(
          key: const ValueKey('camera-status-no-picture'),
          busy: true,
          title: l.cameraPageNoPicture,
          actions: [_cancel(context)],
        );
      }
      return _Picture(
        key: const ValueKey('camera-picture'),
        state: state,
        builder: widget.pictureBuilder,
      );
    }
    if (live.waitingForConsent) {
      return _Status(
        key: const ValueKey('camera-status-waiting'),
        busy: true,
        title: l.cameraPageWaiting(peer),
        body: l.cameraPageWaitingHint,
        actions: [_cancel(context)],
      );
    }
    if (live.phase == CameraPhase.starting) {
      return _Status(
        key: const ValueKey('camera-status-starting'),
        busy: true,
        title: l.cameraPageStarting,
        body: l.cameraPageStartingHint,
        actions: [_cancel(context)],
      );
    }
    if (live.working) {
      return _Status(
        key: const ValueKey('camera-status-requesting'),
        busy: true,
        title: l.cameraPageRequesting,
        actions: [_cancel(context)],
      );
    }
    final failure = live.failure!;
    final words = cameraFailureText(l, failure, peer);
    final canAsk =
        live.device != null &&
        failure != CameraFailure.notFound &&
        failure != CameraFailure.policyDisabled &&
        failure != CameraFailure.unavailable;
    final canChoose =
        failure != CameraFailure.policyDisabled && failure != CameraFailure.unavailable;
    return _Status(
      key: ValueKey('camera-status-${failure.name}'),
      icon: words.icon,
      tone: words.tone,
      title: words.title,
      body: words.body,
      actions: [
        if (canAsk)
          FilledButton.icon(
            key: const ValueKey('camera-ask-again'),
            onPressed: () => unawaited(_pick(live.device!)),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l.cameraPageAskAgain),
          ),
        if (canChoose)
          (canAsk
              ? OutlinedButton(
                  key: const ValueKey('camera-choose'),
                  onPressed: _startChoosing,
                  child: Text(l.cameraPageChoose),
                )
              : FilledButton(
                  key: const ValueKey('camera-choose'),
                  onPressed: _startChoosing,
                  child: Text(l.cameraPageChoose),
                ))
        else
          FilledButton(
            key: const ValueKey('camera-back-to-session'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.cameraPageBack),
          ),
      ],
    );
  }

  void _startChoosing() {
    setState(() => _choosing = true);
    unawaited(_live.loadDevices());
  }

  void _cancelChoosing() => setState(() => _choosing = false);

  Widget _cancel(BuildContext context) => OutlinedButton(
    key: const ValueKey('camera-cancel'),
    onPressed: () => unawaited(_live.close().catchError((Object _) {})),
    child: Text(context.l10n.cameraPageCancel),
  );
}

/// The cameras of the other computer to choose from.
class _List extends StatelessWidget {
  const _List({required this.live, required this.onPick, this.onCancel});

  final CameraLive live;
  final ValueChanged<CameraDevice> onPick;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final devices = live.devices;
    final Widget body;
    if (live.policyDisabled) {
      body = KdBanner(
        key: const ValueKey('camera-picker-policy'),
        tone: KdTone.warning,
        title: l.cameraFailPolicyTitle,
        message: l.cameraPickerPolicy,
        icon: Icons.policy_outlined,
      );
    } else if (devices == null && live.listError == null) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s20),
        child: Row(
          key: const ValueKey('camera-picker-loading'),
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
            const SizedBox(width: KdTokens.s12),
            Flexible(
              child: Text(
                l.cameraPickerLoading,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ),
          ],
        ),
      );
    } else if (live.listError != null && devices == null) {
      body = KdBanner(
        key: const ValueKey('camera-picker-error'),
        tone: KdTone.danger,
        title: l.cameraPickerError,
        actions: [
          OutlinedButton(
            key: const ValueKey('camera-picker-retry'),
            onPressed: live.loadDevices,
            child: Text(l.actionRetry),
          ),
        ],
      );
    } else if (devices == null || devices.isEmpty) {
      body = KdEmptyState(
        key: const ValueKey('camera-picker-empty'),
        icon: Icons.videocam_off_outlined,
        title: l.cameraPickerEmptyTitle,
        message: l.cameraPickerEmptyBody,
      );
    } else {
      body = KdListGroup(
        key: const ValueKey('camera-picker-list'),
        children: [
          for (final device in devices)
            KdNavRow(
              key: ValueKey('camera-device-${device.id}'),
              icon: Icons.videocam_outlined,
              title: cameraDisplayName(l, device.id, device.name),
              subtitle: _sizeText(l, device),
              onTap: () => onPick(device),
            ),
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Container(
        padding: const EdgeInsets.all(KdTokens.s16),
        decoration: BoxDecoration(
          color: t.surfaceRaised,
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.outline),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.cameraPickerIntro, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
              const SizedBox(height: KdTokens.s12),
              body,
              if (onCancel != null) ...[
                const SizedBox(height: KdTokens.s12),
                OutlinedButton(
                  key: const ValueKey('camera-picker-cancel'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                  onPressed: onCancel,
                  child: Text(l.actionCancel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Up to 1280×720", or null where the camera names no size.
String? _sizeText(AppLocalizations l, CameraDevice device) {
  final size = cameraLargest(device);
  return size == null ? null : l.cameraResolutionUpTo('${size.width}×${size.height}');
}

/// The picture, at the proportions of the camera, with rounded corners.
class _Picture extends StatelessWidget {
  const _Picture({super.key, required this.state, this.builder});

  final CameraViewState state;
  final CameraPictureBuilder? builder;

  @override
  Widget build(BuildContext context) {
    final width = (state.width ?? 16).toDouble();
    final height = (state.height ?? 9).toDouble();
    return Semantics(
      label: context.l10n.cameraPageLive,
      image: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        child: AspectRatio(
          aspectRatio: width / height,
          child: builder?.call(context, state) ?? Texture(textureId: state.textureId!),
        ),
      ),
    );
  }
}

/// A card in the middle of the page: the request is in progress, or this is why
/// it ended, with what to do next.
class _Status extends StatelessWidget {
  const _Status({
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
          padding: const EdgeInsets.all(KdTokens.s20),
          decoration: BoxDecoration(
            color: t.surfaceRaised,
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            border: Border.all(color: t.outline),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: busy
                      ? SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(strokeWidth: 3, color: t.accent),
                        )
                      : Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: tone.background(t),
                            borderRadius: BorderRadius.circular(KdTokens.rCard),
                          ),
                          child: Icon(icon ?? Icons.videocam_outlined, color: tone.foreground(t)),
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
                  const SizedBox(height: KdTokens.s16),
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0) const SizedBox(height: KdTokens.s8),
                    actions[i],
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
