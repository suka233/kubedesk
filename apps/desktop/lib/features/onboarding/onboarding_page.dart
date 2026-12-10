import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import 'brand_mark.dart';
import 'permission_guide.dart';
import 'server_setup.dart';

enum _Step { server, permissions }

/// First-run wizard: server address and fingerprint, then (where the system
/// needs it) the permission guide.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    required this.onFinished,
    this.onSkip,
    this.startAtPermissions = false,
  });

  /// Called after the server was trusted and the permission step is done.
  final VoidCallback onFinished;

  /// Called when the user chooses to set up later.
  final VoidCallback? onSkip;

  /// Restores the permission step after this app restarts.
  final bool startAtPermissions;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  late _Step _step = widget.startAtPermissions ? _Step.permissions : _Step.server;
  ServerSetupPhase _phase = ServerSetupPhase.address;

  /// Whether a permission step will follow; decided from the system state.
  late bool _permissionsNeeded = widget.startAtPermissions;
  bool _permissionsMissing = true;

  /// A permission is on but only takes effect after the app reopens.
  bool _restartPending = false;
  StreamSubscription<SystemPermissionStatus>? _sub;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPermissions());
    _sub = _client.systemPermissions.listen(_applyPermissions);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  /// Whether [s] asks for a permission step. A Linux desktop has none.
  bool _applies(SystemPermissionStatus s) => s.applicable && !isLinuxDesktop(_client);

  void _applyPermissions(SystemPermissionStatus s) {
    if (!mounted) return;
    setState(() {
      _permissionsNeeded = _applies(s) && (_permissionsNeeded || !s.allGranted);
      _permissionsMissing = _applies(s) && !s.allGranted;
    });
  }

  Future<void> _loadPermissions() async {
    try {
      _applyPermissions(await _client.checkSystemPermissions());
    } catch (_) {
      _applyPermissions(const SystemPermissionStatus(applicable: true));
    }
  }

  Future<void> _onTrusted(String address) async {
    final s = await _client.checkSystemPermissions();
    if (!mounted) return;
    if (_applies(s) && !s.allGranted) {
      setState(() {
        _permissionsNeeded = true;
        _permissionsMissing = true;
        _step = _Step.permissions;
      });
    } else {
      widget.onFinished();
    }
  }

  int get _stepIndex => switch (_step) {
    _Step.server => _phase == ServerSetupPhase.address ? 0 : 1,
    _Step.permissions => 2,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final names = [
      l.onboardingStepServer,
      l.onboardingStepVerify,
      if (_permissionsNeeded) l.onboardingStepPermissions,
    ];
    return ColoredBox(
      color: t.canvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(KdTokens.s24),
          child: AnimatedContainer(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            // The permission rows need a little more room than the server form.
            constraints: BoxConstraints(maxWidth: _step == _Step.permissions ? 640 : 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KdCard(
                  padding: const EdgeInsets.all(KdTokens.s32),
                  radius: KdTokens.rDialog,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const BrandMark(size: 52),
                          const SizedBox(width: KdTokens.s16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l.onboardingWelcome(Brand.productName),
                                  style: text.headlineSmall,
                                ),
                                if (_step == _Step.server) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    l.onboardingWelcomeBody,
                                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: KdTokens.s24),
                      _StepIndicator(names: names, current: _stepIndex),
                      const SizedBox(height: KdTokens.s24),
                      AnimatedSwitcher(
                        duration: KdTokens.medium,
                        switchInCurve: KdTokens.curve,
                        child: switch (_step) {
                          _Step.server => ServerSetupPanel(
                            key: const ValueKey('server'),
                            onTrusted: (a) => unawaited(_onTrusted(a)),
                            onPhaseChanged: (p) => setState(() => _phase = p),
                          ),
                          _Step.permissions => _PermissionsStep(
                            key: const ValueKey('permissions'),
                            unfinished: _permissionsMissing || _restartPending,
                            onRestartPendingChanged: (pending) =>
                                setState(() => _restartPending = pending),
                            onFinish: widget.onFinished,
                          ),
                        },
                      ),
                    ],
                  ),
                ),
                if (widget.onSkip != null && _step == _Step.server) ...[
                  const SizedBox(height: KdTokens.s12),
                  Center(
                    child: TextButton(
                      onPressed: widget.onSkip,
                      style: TextButton.styleFrom(foregroundColor: t.textSecondary),
                      child: Text(l.onboardingLater),
                    ),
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

class _PermissionsStep extends StatelessWidget {
  const _PermissionsStep({
    super.key,
    required this.unfinished,
    required this.onRestartPendingChanged,
    required this.onFinish,
  });

  /// Whether a permission is still off, or on but waiting for the app to reopen.
  final bool unfinished;
  final ValueChanged<bool> onRestartPendingChanged;
  final VoidCallback onFinish;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l.onboardingPermissionsTitle, style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          l.onboardingPermissionsBody,
          style: text.bodyMedium!.copyWith(color: t.textSecondary),
        ),
        const SizedBox(height: KdTokens.s16),
        PermissionGuide(inOnboarding: true, onRestartPendingChanged: onRestartPendingChanged),
        const SizedBox(height: KdTokens.s16),
        Align(
          alignment: Alignment.centerRight,
          child: unfinished
              ? OutlinedButton(onPressed: onFinish, child: Text(l.onboardingSkipForNow))
              : FilledButton(onPressed: onFinish, child: Text(l.onboardingFinish)),
        ),
      ],
    );
  }
}

/// Numbered steps joined by a line; finished steps show a check mark.
class _StepIndicator extends StatelessWidget {
  const _StepIndicator({required this.names, required this.current});

  final List<String> names;
  final int current;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final current = this.current.clamp(0, names.length - 1);
    return Semantics(
      label: l.onboardingStepSemantics(current + 1, names.length, names[current]),
      excludeSemantics: true,
      child: Row(
        children: [
          for (var i = 0; i < names.length; i++) ...[
            if (i > 0)
              Expanded(
                child: AnimatedContainer(
                  duration: KdTokens.medium,
                  height: 2,
                  margin: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
                  decoration: BoxDecoration(
                    color: i <= current ? t.accent : t.outline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            _StepDot(index: i, label: names[i], state: _stateOf(i, current)),
          ],
        ],
      ),
    );
  }

  static _DotState _stateOf(int i, int current) =>
      i < current ? _DotState.done : (i == current ? _DotState.active : _DotState.upcoming);
}

enum _DotState { done, active, upcoming }

class _StepDot extends StatelessWidget {
  const _StepDot({required this.index, required this.label, required this.state});

  final int index;
  final String label;
  final _DotState state;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final filled = state != _DotState.upcoming;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: KdTokens.medium,
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? t.accent : Colors.transparent,
            border: Border.all(color: filled ? t.accent : t.outlineStrong, width: 1.5),
          ),
          child: state == _DotState.done
              ? Icon(Icons.check_rounded, size: 14, color: t.onAccent)
              : Text(
                  '${index + 1}',
                  style: text.labelMedium!.copyWith(
                    color: filled ? t.onAccent : t.textTertiary,
                    height: 1,
                  ),
                ),
        ),
        const SizedBox(width: KdTokens.s8),
        Text(
          label,
          style: text.labelLarge!.copyWith(
            color: state == _DotState.upcoming ? t.textTertiary : t.textPrimary,
          ),
        ),
      ],
    );
  }
}
