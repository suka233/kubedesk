import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/open_camera_settings.dart';
import '../camera/camera_texts.dart';
import 'host_request_widgets.dart';

/// Where a request to see this computer's camera stands in its window.
enum CameraPromptStage {
  /// Waiting for the person here to answer.
  asking,

  /// Agreed; the camera is being opened (the system may ask for its own
  /// permission meanwhile).
  starting,

  /// The camera could not be opened; nothing was shown to the other side.
  failed,
}

/// One request to look at this computer's camera, as its window follows it. The
/// coordinator moves it along as the core reports.
class CameraPrompt extends ChangeNotifier {
  CameraPrompt({
    required this.request,
    required this.controllerName,
    required this.controllerId,
    this.deviceName,
    DateTime? seen,
  }) : expiresAt = (seen ?? DateTime.now()).add(lifetime);

  /// How long the core keeps a request waiting for an answer. It tells no
  /// moment, so the countdown starts when the question first appears.
  static const Duration lifetime = Duration(seconds: 30);

  /// The event that started it.
  final IncomingCameraRequest request;
  final String controllerName;
  final String controllerId;

  /// The name of the camera asked for; null where only its number is known.
  final String? deviceName;
  final DateTime expiresAt;

  CameraPromptStage _stage = CameraPromptStage.asking;
  CameraFailure? _failure;

  CameraPromptStage get stage => _stage;
  CameraFailure? get failure => _failure;

  void starting() {
    if (_stage != CameraPromptStage.asking) return;
    _stage = CameraPromptStage.starting;
    notifyListeners();
  }

  void failed(CameraFailure? reason) {
    _stage = CameraPromptStage.failed;
    _failure = reason ?? CameraFailure.failed;
    notifyListeners();
  }
}

/// Content of the confirmation window for a request to look at this computer's
/// camera. It says what will be seen, by whom and through which camera, and
/// counts down to the moment the request lapses.
///
/// "Allow" and "Reject" (and Escape) answer through [onAnswer]; rejecting closes
/// the window at once. Allowing keeps it, saying that the camera is being opened,
/// until the camera is on (the coordinator then closes it, the control window
/// shows the camera from then on) or it fails (the window then says why). At zero
/// the request is refused, as an unanswered one is.
class CameraRequestPage extends StatefulWidget {
  const CameraRequestPage({
    super.key,
    required this.prompt,
    required this.onAnswer,
    required this.onClose,
    this.now = DateTime.now,
  });

  final CameraPrompt prompt;

  /// Delivers the decision to the core; throws the bridge's error when the core
  /// cannot take it any more.
  final Future<void> Function(bool allow) onAnswer;
  final VoidCallback onClose;

  /// Clock for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<CameraRequestPage> createState() => _CameraRequestPageState();
}

class _CameraRequestPageState extends State<CameraRequestPage> {
  late final Duration _total;
  Timer? _timer;
  bool _answered = false;
  late int _remaining;

  CameraPrompt get _prompt => widget.prompt;

  @override
  void initState() {
    super.initState();
    final left = _prompt.expiresAt.difference(widget.now());
    _total = left > const Duration(seconds: 1) ? left : const Duration(seconds: 1);
    _remaining = _secondsLeft();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    _prompt.addListener(_onPrompt);
  }

  @override
  void dispose() {
    _prompt.removeListener(_onPrompt);
    _timer?.cancel();
    super.dispose();
  }

  int _secondsLeft() {
    final ms = _prompt.expiresAt.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _onPrompt() {
    if (mounted) setState(() {});
  }

  void _tick() {
    if (!mounted || _prompt.stage != CameraPromptStage.asking) return;
    final left = _secondsLeft();
    setState(() => _remaining = left);
    if (left <= 0) unawaited(_decide(allow: false));
  }

  Future<void> _decide({required bool allow}) async {
    if (_answered || _prompt.stage != CameraPromptStage.asking) return;
    _answered = true;
    _timer?.cancel();
    if (!allow) {
      // Gone at once; an answer that takes a moment must not leave it behind.
      final answered = widget.onAnswer(false).catchError((Object _) {});
      widget.onClose();
      await answered;
      return;
    }
    _prompt.starting();
    try {
      await widget.onAnswer(true);
    } on KdError catch (error) {
      // The request lapsed, or the camera could not even be started.
      _prompt.failed(
        CameraFailure.values.where((f) => f.code == error.code).firstOrNull ??
            CameraFailure.unavailable,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final body = switch (_prompt.stage) {
      CameraPromptStage.asking => _asking(context),
      CameraPromptStage.starting => _starting(context),
      CameraPromptStage.failed => _failed(context),
    };
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_prompt.stage == CameraPromptStage.asking) {
            unawaited(_decide(allow: false));
          } else if (_prompt.stage == CameraPromptStage.failed) {
            widget.onClose();
          }
        },
      },
      child: Scaffold(backgroundColor: t.canvas, body: body),
    );
  }

  Widget _icon(BuildContext context, {required IconData icon, required KdTone tone}) {
    final t = context.kd;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
      ),
      child: Icon(icon, color: tone.foreground(t), size: 24),
    );
  }

  Widget _asking(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);
    final name = deviceDisplayName(l, name: _prompt.controllerName, id: _prompt.controllerId);
    final camera = cameraDisplayName(l, _prompt.request.deviceId, _prompt.deviceName);
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s24,
              KdTokens.s20,
              KdTokens.s24,
              KdTokens.s16,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _icon(context, icon: Icons.videocam_rounded, tone: KdTone.danger),
                    const SizedBox(width: KdTokens.s16),
                    Expanded(
                      child: Text(
                        l.hostCameraHeadline,
                        key: const ValueKey('camera-request-headline'),
                        style: text.titleLarge!.copyWith(fontSize: 19),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: KdTokens.s16),
                KdCard(
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HostRequestField(
                        label: l.hostCameraFieldName,
                        child: Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleSmall,
                        ),
                      ),
                      if (_prompt.controllerId.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        HostRequestField(
                          label: l.hostFieldId,
                          child: HostRequestMono(_prompt.controllerId),
                        ),
                      ],
                      const SizedBox(height: 10),
                      HostRequestField(
                        label: l.hostCameraFieldCamera,
                        child: Row(
                          children: [
                            Icon(Icons.videocam_outlined, size: 17, color: t.textSecondary),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                camera,
                                key: const ValueKey('camera-request-device'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(l.hostCameraIntro, style: text.bodyMedium),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.videocam_off_outlined, text: l.hostCameraStepPicture),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.visibility_outlined, text: l.hostCameraStepVisible),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.history_toggle_off_rounded, text: l.hostCameraStepAsk),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(KdTokens.s24, 14, KdTokens.s24, KdTokens.s16),
          decoration: BoxDecoration(
            color: t.surface,
            border: Border(top: BorderSide(color: t.outline)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.timer_outlined, size: 15, color: urgent ? t.warning : t.textTertiary),
                  const SizedBox(width: 6),
                  Text(
                    l.hostCountdown(_remaining),
                    key: const ValueKey('camera-request-countdown'),
                    style: text.bodySmall!.copyWith(
                      color: urgent ? t.warning : t.textSecondary,
                      fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: KdTokens.s8),
              KdProgressBar(
                value: progress,
                tone: urgent ? KdTone.warning : KdTone.accent,
                height: 4,
              ),
              const SizedBox(height: KdTokens.s16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('camera-request-reject'),
                      autofocus: true,
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                      onPressed: _answered ? null : () => _decide(allow: false),
                      child: Text(l.hostReject),
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      key: const ValueKey('camera-request-allow'),
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                      onPressed: _answered ? null : () => _decide(allow: true),
                      child: Text(l.hostCameraAllow),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _starting(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(KdTokens.s24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3, color: t.accent),
            ),
            const SizedBox(height: KdTokens.s20),
            Text(
              l.hostCameraStartingTitle,
              key: const ValueKey('camera-request-starting'),
              textAlign: TextAlign.center,
              style: text.titleLarge!.copyWith(fontSize: 19),
            ),
            const SizedBox(height: KdTokens.s8),
            Text(
              l.hostCameraStartingBody,
              textAlign: TextAlign.center,
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failed(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final failure = _prompt.failure ?? CameraFailure.failed;
    final reason = switch (failure) {
      CameraFailure.permissionDenied => l.hostCameraFailedPermission,
      CameraFailure.busy => l.hostCameraFailedBusy,
      CameraFailure.notFound => l.hostCameraFailedNotFound,
      _ => l.hostCameraFailedOther,
    };
    final needsSettings = failure == CameraFailure.permissionDenied;
    return Column(
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(KdTokens.s24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _icon(context, icon: Icons.no_photography_outlined, tone: KdTone.danger),
                  const SizedBox(height: KdTokens.s16),
                  Text(
                    l.hostCameraFailedTitle,
                    key: const ValueKey('camera-request-failed'),
                    textAlign: TextAlign.center,
                    style: text.titleLarge!.copyWith(fontSize: 19),
                  ),
                  const SizedBox(height: KdTokens.s8),
                  Text(reason, textAlign: TextAlign.center, style: text.bodyMedium),
                  const SizedBox(height: KdTokens.s4),
                  Text(
                    l.hostCameraFailedNote,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                  if (needsSettings) ...[
                    const SizedBox(height: KdTokens.s16),
                    OutlinedButton.icon(
                      key: const ValueKey('camera-request-settings'),
                      onPressed: () => unawaited(openCameraSettings()),
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: Text(l.hostCameraOpenSettings),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(KdTokens.s24, 14, KdTokens.s24, KdTokens.s16),
          decoration: BoxDecoration(
            color: t.surface,
            border: Border(top: BorderSide(color: t.outline)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey('camera-request-close'),
              autofocus: true,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
              onPressed: widget.onClose,
              child: Text(l.actionClose),
            ),
          ),
        ),
      ],
    );
  }
}

/// One thing the person here should know before agreeing: an icon, and a line.
class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
          ),
          child: Icon(icon, size: 16, color: t.textSecondary),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        ),
      ],
    );
  }
}
