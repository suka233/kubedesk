import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../windowing/workspace.dart';
import 'kvm_hub.dart';
import 'kvm_texts.dart';
import 'kvm_widgets.dart';

/// What the small window tells.
enum KvmIndicatorMode {
  /// Nothing: the window is closed.
  none,

  /// The keyboard and mouse went to another device a moment ago.
  handover,

  /// Somebody uses this computer's keyboard and mouse.
  receiving,
}

/// Keeps one small always-on-top window where input sharing can be seen, whatever window is in
/// front. When the keyboard and mouse are handed to another device it appears for a few
/// seconds and says where they are and how to get them back; while another device uses this
/// computer's keyboard and mouse it stays. It opens without taking the keyboard.
class KvmIndicator extends ChangeNotifier {
  KvmIndicator({
    required this.hub,
    required this.workspace,
    required this.l10n,
    this.topLeftFor,
    this.handoverStay = const Duration(seconds: 6),
  });

  static const double width = 460;
  static const double handoverHeight = 104;
  static const double receivingHeight = 120;

  final KvmHub hub;
  final Workspace workspace;
  final AppLocalizations Function() l10n;

  /// Where to put a new window (screen units); null picks the bottom centre of the screen.
  final Offset? Function(Size size)? topLeftFor;

  /// How long the notice about a hand-over stays.
  final Duration handoverStay;

  KvmIndicatorMode _mode = KvmIndicatorMode.none;
  KvmRole _role = KvmRole.idle;
  String? _peer;
  Timer? _timer;
  int? _viewId;
  bool _opening = false;

  KvmIndicatorMode get mode => _mode;

  /// View id of the window, or null while there is none.
  int? get viewId => _viewId;

  Size sizeFor(KvmIndicatorMode mode) =>
      Size(width, mode == KvmIndicatorMode.receiving ? receivingHeight : handoverHeight);

  void start() {
    hub.addListener(_onHub);
    _onHub();
  }

  void _onHub() {
    final state = hub.state;
    final role = state.role;
    final peer = state.peerId;
    if (role == _role && peer == _peer) return;
    _role = role;
    _peer = peer;
    _timer?.cancel();
    switch (role) {
      case KvmRole.idle:
        _setMode(KvmIndicatorMode.none);
      case KvmRole.sending:
        _setMode(KvmIndicatorMode.handover);
        _timer = Timer(handoverStay, () => _setMode(KvmIndicatorMode.none));
      case KvmRole.receiving:
        _setMode(KvmIndicatorMode.receiving);
    }
  }

  void _setMode(KvmIndicatorMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
    if (mode == KvmIndicatorMode.none) {
      _close();
    } else if (_viewId == null) {
      unawaited(_open());
    } else {
      unawaited(workspace.host.setContentSize(_viewId!, sizeFor(mode)));
    }
  }

  Future<void> _open() async {
    if (_opening || _viewId != null) return;
    _opening = true;
    try {
      final target = sizeFor(_mode);
      final id = await workspace.openAuxWindow(
        title: l10n().kvmIndicatorWindowTitle,
        size: target,
        alwaysOnTop: true,
        minimizable: true,
        activate: false,
        topLeft: _placement(target),
        builder: (_) => KvmIndicatorPage(indicator: this),
        onClosed: () => _viewId = null,
      );
      _viewId = id;
      await workspace.host.setContentSize(id, sizeFor(_mode));
    } on Object catch (error) {
      // No window can be shown here; the bar in the windows of the application still tells
      // when somebody uses this computer.
      debugPrint('The window that tells about sharing could not be opened: $error');
    } finally {
      _opening = false;
    }
    if (_mode == KvmIndicatorMode.none) _close();
  }

  void _close() {
    final id = _viewId;
    if (id == null) return;
    _viewId = null;
    workspace.closeAuxWindow(id);
  }

  Offset? _placement(Size logical) {
    if (topLeftFor != null) return topLeftFor!(logical);
    try {
      final displays = ui.PlatformDispatcher.instance.displays;
      if (displays.isEmpty) return null;
      final display = displays.first;
      final ratio = display.devicePixelRatio;
      if (ratio <= 0 || display.size.isEmpty) return null;
      final windows = workspace.capabilities.isWindows;
      final unit = windows ? ratio : 1.0;
      final screenWidth = windows ? display.size.width : display.size.width / ratio;
      final screenHeight = windows ? display.size.height : display.size.height / ratio;
      return Offset(
        (screenWidth - logical.width * unit) / 2,
        screenHeight - (logical.height + 96) * unit,
      );
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    hub.removeListener(_onHub);
    _timer?.cancel();
    _close();
    super.dispose();
  }
}

/// Content of the small window of [KvmIndicator].
class KvmIndicatorPage extends StatelessWidget {
  const KvmIndicatorPage({super.key, required this.indicator});

  final KvmIndicator indicator;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Scaffold(
      backgroundColor: t.canvas,
      body: ListenableBuilder(
        listenable: Listenable.merge([indicator, indicator.hub]),
        builder: (context, _) => switch (indicator.mode) {
          KvmIndicatorMode.handover => KvmHandoverNotice(hub: indicator.hub),
          KvmIndicatorMode.receiving => KvmReceivingNotice(hub: indicator.hub),
          KvmIndicatorMode.none => const SizedBox.shrink(),
        },
      ),
    );
  }
}

/// "The keyboard and mouse are on X", with the way back.
class KvmHandoverNotice extends StatelessWidget {
  const KvmHandoverNotice({super.key, required this.hub});

  final KvmHub hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = hub.peer?.name ?? l.kvmPeerUnknown;
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.kvmHandoverTitle(name),
      child: Container(
        key: const ValueKey('kvm-handover'),
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 12, KdTokens.s16, 12),
        color: t.accentSoft,
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: t.accent,
                borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              ),
              child: Icon(Icons.mouse_rounded, size: 21, color: t.onAccent),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.kvmHandoverTitle(name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l.kvmHandoverBack,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                      KvmHotkeyCaps(hotkeyParts(hub.state.releaseHotkey)),
                    ],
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

/// "X is using this computer's keyboard and mouse", with the way to stop it.
class KvmReceivingNotice extends StatelessWidget {
  const KvmReceivingNotice({super.key, required this.hub});

  final KvmHub hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = hub.peer?.name ?? l.kvmPeerUnknown;
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.kvmReceivingTitle(name),
      child: Container(
        key: const ValueKey('kvm-receiving'),
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 12, KdTokens.s12, 12),
        color: t.warningSoft,
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: t.warning.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              ),
              child: Icon(Icons.mouse_outlined, size: 21, color: t.warning),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.kvmReceivingTitle(name),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l.kvmReceivingBody,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            OutlinedButton(
              key: const ValueKey('kvm-receiving-off'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, KdTokens.compactControlHeight),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                foregroundColor: t.danger,
                side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
              ),
              onPressed: () => unawaited(hub.kvm.setEnabled(false).catchError((Object _) {})),
              child: Text(l.kvmReceivingOff),
            ),
          ],
        ),
      ),
    );
  }
}

/// A slim bar at the top of every window while another device uses this computer's keyboard
/// and mouse.
class KvmReceivingBar extends StatelessWidget {
  const KvmReceivingBar({super.key, this.hub});

  /// The state of sharing; the running client's when null.
  final KvmHub? hub;

  @override
  Widget build(BuildContext context) {
    final shared = hub ?? KvmHub.current;
    return ListenableBuilder(
      listenable: shared,
      builder: (context, _) {
        final receiving = shared.state.role == KvmRole.receiving;
        return AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: receiving ? _Bar(hub: shared) : const SizedBox(width: double.infinity),
        );
      },
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.hub});

  final KvmHub hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final title = l.kvmBarReceiving(hub.peer?.name ?? l.kvmPeerUnknown);
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Container(
        key: const ValueKey('kvm-receiving-bar'),
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 4),
        decoration: BoxDecoration(
          color: t.warningSoft,
          border: Border(bottom: BorderSide(color: t.warning.withValues(alpha: 0.35))),
        ),
        child: Row(
          children: [
            const KdStatusDot(tone: KdTone.warning, pulse: true, size: 8),
            const SizedBox(width: KdTokens.s12),
            Icon(Icons.mouse_outlined, size: 18, color: t.warning),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            TextButton(
              key: const ValueKey('kvm-bar-off'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: t.danger,
              ),
              onPressed: () => unawaited(hub.kvm.setEnabled(false).catchError((Object _) {})),
              child: Text(l.kvmReceivingOff),
            ),
          ],
        ),
      ),
    );
  }
}
