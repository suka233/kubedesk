import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../windowing/workspace.dart';
import 'mac_permission_guide.dart';
import 'permission_install_card.dart';

/// Explains the system permissions the host side needs (macOS) and shows live
/// whether each one is granted. On systems without manual permissions it
/// shows a neutral note instead.
class PermissionGuide extends StatefulWidget {
  const PermissionGuide({
    super.key,
    this.forService = false,
    this.inOnboarding = false,
    this.onRestartPendingChanged,
  });

  /// Queries the independently identified unattended helper when true.
  final bool forService;
  final bool inOnboarding;

  /// Called when a permission that is already on starts or stops waiting for
  /// the app to be reopened.
  final ValueChanged<bool>? onRestartPendingChanged;

  @override
  State<PermissionGuide> createState() => _PermissionGuideState();
}

class _PermissionGuideState extends State<PermissionGuide> {
  SystemPermissionStatus? _status;
  StreamSubscription<SystemPermissionStatus>? _sub;
  final Set<SystemPermission> _opened = {};
  bool _checking = false;
  bool _acting = false;
  String? _error;
  String? _actionError;
  Timer? _poll;
  final _native = MacPermissionGuide.available ? MacPermissionGuide.instance : null;
  int? _guideId;
  PermissionGuideUpdate? _update;
  NativePermissionGuideStatus? _nativeStatus;
  bool _restartReported = false;

  KubeDeskClient get _client => KubeDeskClient.instance;
  PermissionGuidePage get _page => widget.forService
      ? PermissionGuidePage.agentDialog
      : widget.inOnboarding
      ? PermissionGuidePage.onboarding
      : PermissionGuidePage.desktopDialog;

  @override
  void initState() {
    super.initState();
    if (_native != null || widget.forService) {
      _native?.updates.addListener(_onGuideUpdate);
      _poll = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!_checking && _update?.viewId == null) unawaited(_recheck());
      });
    } else {
      _sub = _client.systemPermissions.listen(
        (s) {
          if (mounted) {
            setState(() {
              _status = s;
              _error = null;
            });
          }
        },
        onError: (Object error) {
          if (mounted) setState(() => _error = '$error');
        },
      );
    }
    unawaited(_recheck());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _native?.updates.removeListener(_onGuideUpdate);
    if (_guideId case final id?) unawaited(_native!.end(id));
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _recheck() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final native = await _native?.getStatus(_page);
      final s =
          native?.permissions ??
          (widget.forService
              ? await _client.desktopMaintenance!.helperPermissions()
              : await _client.checkSystemPermissions());
      if (mounted) {
        setState(() {
          _status = s;
          _nativeStatus = native;
        });
        _reportRestartPending();
      }
    } catch (error) {
      if (mounted) setState(() => _error = _describe(error));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _onGuideUpdate() {
    final update = _native?.updates.value;
    if (update == null || update.guideId != _guideId) return;
    setState(() {
      _update = update;
      if (update.status case final status?) {
        _nativeStatus = status;
        _status = status.permissions;
      }
    });
    _reportRestartPending();
  }

  void _reportRestartPending() {
    final pending = _nativeStatus?.anyNeedsRestart ?? false;
    if (pending == _restartReported) return;
    _restartReported = pending;
    widget.onRestartPendingChanged?.call(pending);
  }

  /// Says in words what went wrong, in the language of the app.
  String _describe(Object error) {
    if (error is PlatformException) {
      final l = context.l10n;
      return switch (error.code) {
        'guideBusy' => l.permissionGuideErrorBusy,
        'restartUnavailable' => l.permissionGuideErrorNoRestart,
        _ => error.message ?? error.code,
      };
    }
    return '$error';
  }

  bool _needsRestart(SystemPermission permission) =>
      _nativeStatus?.needsRestart(permission) ?? false;

  /// The app runs from a disk image or a quarantined copy and has to be moved first.
  bool get _installRequired =>
      _update?.phase == PermissionGuidePhase.installRequired ||
      (_nativeStatus?.location.needsInstall ?? false);

  /// Where the app runs. The event that asked for the move is the newest word on it.
  PermissionGuideLocation get _location => _update?.phase == PermissionGuidePhase.installRequired
      ? _update!.location
      : _nativeStatus?.location ?? _update?.location ?? PermissionGuideLocation.other;

  bool get _canCopyIn =>
      _location == PermissionGuideLocation.mountedVolume &&
      (_update?.phase == PermissionGuidePhase.installRequired
          ? _update!.canInstall
          : _nativeStatus?.canInstall ?? _update?.canInstall ?? false);

  /// Whether the guide beside System Settings is open for [permission] right now.
  bool _guiding(SystemPermission permission) {
    final update = _update;
    return update != null &&
        update.resume.permission == permission &&
        switch (update.phase) {
          PermissionGuidePhase.waitingForSettings ||
          PermissionGuidePhase.dragIntoList ||
          PermissionGuidePhase.enableToggle => true,
          _ => false,
        };
  }

  _RowState _rowState(SystemPermission permission, bool granted) {
    if (_needsRestart(permission)) return _RowState.needsRestart;
    if (granted) return _RowState.granted;
    if (_installRequired) return _RowState.blocked;
    return _guiding(permission) ? _RowState.waiting : _RowState.missing;
  }

  /// Runs one user action, one at a time, and shows what goes wrong.
  Future<void> _guard(Future<void> Function() action) async {
    if (_acting) return;
    setState(() {
      _acting = true;
      _actionError = null;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() => _actionError = _describe(error));
      if (error is PlatformException && error.code == 'restartUnavailable') {
        unawaited(_recheck());
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  /// Whether sessions stand in the way of quitting the app; says so if they do.
  bool _sessionsBlockQuit() {
    final workspace = Workspace.instance;
    final main = workspace.mainWindow;
    if (workspace.sessionsAffectedByClosing(main) + workspace.hostSessionsAffectedByClosing(main) ==
        0) {
      return false;
    }
    setState(() => _actionError = context.l10n.permissionGuideBusySessions);
    return true;
  }

  Future<void> _open(SystemPermission p) {
    _opened.add(p);
    return _guard(() async {
      final native = _native;
      if (native == null) {
        if (widget.forService) {
          await _client.desktopMaintenance!.openHelperSettings(p);
        } else {
          await _client.openSystemSettings(p);
        }
        return;
      }
      final resume = PermissionGuideResume(_page, p);
      if (_needsRestart(p)) {
        if (!_sessionsBlockQuit()) await native.restartAndResume(resume);
        return;
      }
      final id = await native.start(resume);
      if (!mounted) {
        await native.end(id);
        return;
      }
      _guideId = id;
      _onGuideUpdate();
    });
  }

  Future<void> _copyIn() => _guard(() async {
    if (_sessionsBlockQuit()) return;
    final permission =
        _update?.resume.permission ??
        (_status!.screenRecording
            ? SystemPermission.accessibility
            : SystemPermission.screenRecording);
    await _native!.installAndRelaunch(PermissionGuideResume(_page, permission));
  });

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final l = context.l10n;
    if (status == null && _error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, style: TextStyle(color: context.kd.danger)),
          TextButton(
            onPressed: _checking ? null : () => unawaited(_recheck()),
            child: Text(l.permissionGuideRecheck),
          ),
        ],
      );
    }
    if (status == null) {
      return const SizedBox(
        height: 120,
        child: Center(
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );
    }
    final update = _update;
    final text = Theme.of(context).textTheme;
    final t = context.kd;
    if (!status.applicable) {
      return KdEmptyState(
        icon: Icons.verified_user_outlined,
        title: l.permissionGuideNotNeededTitle,
        message: l.permissionGuideNotNeededBody,
      );
    }
    final String? issueTitle;
    final String? issueDetail;
    if (_actionError ?? _error case final message?) {
      issueTitle = message;
      issueDetail = null;
    } else if (update?.phase == PermissionGuidePhase.failed) {
      issueTitle = l.permissionGuideErrorFailed;
      issueDetail = update!.message;
    } else {
      issueTitle = null;
      issueDetail = null;
    }
    // The permission to do next leads; once none is missing, the reopen leads.
    final next = [
      SystemPermission.screenRecording,
      SystemPermission.accessibility,
    ].where((p) => !_granted(status, p)).firstOrNull;
    final showIntro = !widget.inOnboarding && !_installRequired;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (issueTitle != null)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s12),
            child: KdBanner(tone: KdTone.danger, title: issueTitle, message: issueDetail),
          ),
        if (_installRequired)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s16),
            child: PermissionInstallCard(
              location: _location,
              canCopy: _canCopyIn,
              busy: _acting,
              forAgent: widget.forService,
              onCopy: () => unawaited(_copyIn()),
            ),
          ),
        if (widget.forService) ...[
          const _AgentNote(),
          const SizedBox(height: KdTokens.s12),
        ],
        if (showIntro && !widget.forService)
          Text(l.permissionGuideDesktopHint(Brand.productName), style: text.bodyMedium),
        if (_native != null && !_installRequired) ...[
          if (showIntro && !widget.forService) const SizedBox(height: 4),
          Text(
            l.permissionGuideHowItWorks,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ],
        const SizedBox(height: KdTokens.s12),
        _PermissionRow(
          icon: Icons.desktop_windows_outlined,
          title: l.permissionGuideScreenTitle,
          body: l.permissionGuideScreenBody,
          off: l.permissionGuideScreenOff,
          state: _rowState(SystemPermission.screenRecording, status.screenRecording),
          hint: _hint(context, SystemPermission.screenRecording, status.screenRecording),
          primary: next == null || next == SystemPermission.screenRecording,
          onAction: _acting ? null : () => unawaited(_open(SystemPermission.screenRecording)),
        ),
        const SizedBox(height: KdTokens.s12),
        _PermissionRow(
          icon: Icons.accessibility_new_rounded,
          title: l.permissionGuideAccessibilityTitle,
          body: l.permissionGuideAccessibilityBody,
          off: l.permissionGuideAccessibilityOff,
          state: _rowState(SystemPermission.accessibility, status.accessibility),
          hint: _hint(context, SystemPermission.accessibility, status.accessibility),
          primary: next == null || next == SystemPermission.accessibility,
          onAction: _acting ? null : () => unawaited(_open(SystemPermission.accessibility)),
        ),
        const SizedBox(height: KdTokens.s12),
        if (!_installRequired) const _Reassurance(),
        const SizedBox(height: KdTokens.s4),
        Row(
          children: [
            if (status.allGranted && !(_nativeStatus?.anyNeedsRestart ?? false))
              Expanded(
                child: Row(
                  children: [
                    Icon(Icons.check_circle_rounded, size: 16, color: t.success),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        l.permissionGuideAllGranted,
                        style: text.bodySmall!.copyWith(
                          color: t.success,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              const Spacer(),
            TextButton.icon(
              onPressed: _checking ? null : () => unawaited(_recheck()),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(l.permissionGuideRecheck),
            ),
          ],
        ),
      ],
    );
  }

  static bool _granted(SystemPermissionStatus status, SystemPermission permission) =>
      switch (permission) {
        SystemPermission.screenRecording => status.screenRecording,
        SystemPermission.accessibility => status.accessibility,
      };

  /// The line under a permission, if the state of that permission has something to add.
  String? _hint(BuildContext context, SystemPermission permission, bool granted) {
    final l = context.l10n;
    if (_native == null) {
      if (granted || !_opened.contains(permission)) return null;
      return l.permissionGuideRestartHint(
        widget.forService ? '${Brand.productName} Agent' : Brand.productName,
      );
    }
    return switch (_rowState(permission, granted)) {
      _RowState.needsRestart => l.permissionGuideReopenHint,
      _RowState.waiting => l.permissionGuideInProgressHint,
      _RowState.missing =>
        _update?.phase == PermissionGuidePhase.settingsClosed &&
                _update?.resume.permission == permission
            ? l.permissionGuideSettingsClosedHint
            : null,
      _ => null,
    };
  }
}

enum _RowState {
  /// On, and in effect.
  granted,

  /// On, but only takes effect after the app reopens.
  needsRestart,

  /// Off, and the guide beside System Settings is open for it.
  waiting,

  /// Off.
  missing,

  /// Off, and nothing can be done before the app is moved to Applications.
  blocked,
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.off,
    required this.state,
    required this.hint,
    required this.primary,
    required this.onAction,
  });

  final IconData icon;
  final String title;

  /// What the permission is for.
  final String body;

  /// What does not work while it is off.
  final String off;
  final _RowState state;
  final String? hint;

  /// Whether this is the permission to do next, so that its button leads.
  final bool primary;
  final VoidCallback? onAction;

  /// Below this width the button moves under the text.
  static const double _wideBreakpoint = 440;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final tone = switch (state) {
      _RowState.granted => KdTone.success,
      _RowState.needsRestart => KdTone.warning,
      _RowState.waiting => KdTone.accent,
      _RowState.missing => KdTone.warning,
      _RowState.blocked => KdTone.neutral,
    };
    final pill = KdStatusPill(
      label: switch (state) {
        _RowState.granted => l.permissionGuideGranted,
        _RowState.needsRestart => l.permissionGuideNeedsRestart,
        _RowState.waiting => l.permissionGuideInProgress,
        _ => l.permissionGuideMissing,
      },
      tone: tone,
      pulse: state == _RowState.waiting,
    );
    final button = switch (state) {
      _RowState.granted => null,
      _RowState.needsRestart when primary => FilledButton.icon(
        onPressed: onAction,
        icon: const Icon(Icons.restart_alt_rounded, size: 16),
        label: Text(l.permissionGuideReopen),
      ),
      _RowState.needsRestart => OutlinedButton.icon(
        onPressed: onAction,
        icon: const Icon(Icons.restart_alt_rounded, size: 16),
        label: Text(l.permissionGuideReopen),
      ),
      _RowState.missing when primary => FilledButton.icon(
        onPressed: onAction,
        icon: const Icon(Icons.open_in_new_rounded, size: 16),
        label: Text(l.permissionGuideOpenSettings),
      ),
      _ => OutlinedButton.icon(
        onPressed: state == _RowState.blocked ? null : onAction,
        icon: const Icon(Icons.open_in_new_rounded, size: 16),
        label: Text(
          state == _RowState.waiting ? l.permissionGuideOpenAgain : l.permissionGuideOpenSettings,
        ),
      ),
    };
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: KdTokens.s8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(title, style: text.titleMedium),
            pill,
          ],
        ),
        const SizedBox(height: 4),
        Text(body, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        // Once it is on, what happens without it no longer matters.
        if (state != _RowState.granted && state != _RowState.needsRestart) ...[
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.info_outline_rounded, size: 14, color: t.textTertiary),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(off, style: text.bodySmall!.copyWith(color: t.textSecondary)),
              ),
            ],
          ),
        ],
        if (hint case final hint?) ...[
          const SizedBox(height: 6),
          Text(
            hint,
            style: text.bodySmall!.copyWith(
              color: state == _RowState.needsRestart ? t.warning : t.textTertiary,
            ),
          ),
        ],
      ],
    );
    return Opacity(
      opacity: state == _RowState.blocked ? 0.6 : 1,
      child: KdCard(
        padding: const EdgeInsets.all(KdTokens.s16),
        selected: state == _RowState.waiting,
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= _wideBreakpoint;
            final leading = Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tone.background(t),
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Icon(icon, size: 19, color: tone.foreground(t)),
            );
            return Row(
              crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                leading,
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: wide || button == null
                      ? details
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            details,
                            const SizedBox(height: KdTokens.s12),
                            button,
                          ],
                        ),
                ),
                if (wide && button != null) ...[const SizedBox(width: KdTokens.s12), button],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Why the background agent has to be allowed again: it is a program of its own.
class _AgentNote extends StatelessWidget {
  const _AgentNote();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.accent.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.help_outline_rounded, size: 20, color: t.accent),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.permissionGuideAgentWhyTitle, style: text.titleSmall),
                const SizedBox(height: 4),
                Text(
                  l.permissionGuideAgentWhyBody(Brand.productName),
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: 4),
                Text(
                  l.permissionGuideAgentName('${Brand.productName} Agent'),
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Turning the permissions on does not open the computer to anyone by itself.
class _Reassurance extends StatelessWidget {
  const _Reassurance();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(Icons.lock_outline_rounded, size: 15, color: t.textTertiary),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            context.l10n.permissionGuideReassure,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// Shows the permission guide in a dialog.
Future<void> showPermissionGuideDialog(BuildContext context, {bool forService = false}) =>
    showDialog<void>(
      context: context,
      builder: (context) => KdDialog(
        title: forService
            ? context.l10n.permissionGuideAgentDialogTitle
            : context.l10n.permissionGuideDialogTitle,
        icon: Icons.admin_panel_settings_outlined,
        maxWidth: 560,
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.actionDone),
          ),
        ],
        child: PermissionGuide(forService: forService),
      ),
    );
