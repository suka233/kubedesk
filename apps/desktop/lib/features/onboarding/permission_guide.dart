import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../windowing/workspace.dart';
import 'mac_permission_guide.dart';
import 'permission_guide_panel.dart';

/// Explains the system permissions the host side needs (macOS) and shows live
/// whether each one is granted. On systems without manual permissions it
/// shows a neutral note instead.
class PermissionGuide extends StatefulWidget {
  const PermissionGuide({super.key, this.forService = false, this.inOnboarding = false});

  /// Queries the independently identified unattended helper when true.
  final bool forService;
  final bool inOnboarding;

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
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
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
  }

  bool _needsRestart(SystemPermission permission) =>
      _nativeStatus?.needsRestart(permission) ?? false;

  bool _canInstall(SystemPermission permission) =>
      _update?.phase == PermissionGuidePhase.installRequired &&
      _update?.resume.permission == permission &&
      (_nativeStatus?.canInstall ?? _update!.canInstall);

  String? _actionLabel(BuildContext context, SystemPermission permission) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (_needsRestart(permission)) return zh ? '重新打开应用' : 'Quit & Reopen';
    if (_canInstall(permission)) return zh ? '拷贝到应用程序并打开' : 'Copy to Applications & Open';
    return null;
  }

  Future<void> _open(SystemPermission p) async {
    if (_acting) return;
    setState(() {
      _opened.add(p);
      _acting = true;
      _actionError = null;
    });
    try {
      final native = _native;
      if (native != null) {
        final resume = PermissionGuideResume(_page, p);
        final restart = _needsRestart(p);
        final install = _canInstall(p);
        if (restart || install) {
          final workspace = Workspace.instance;
          final main = workspace.mainWindow;
          if (workspace.sessionsAffectedByClosing(main) +
                  workspace.hostSessionsAffectedByClosing(main) >
              0) {
            final zh = Localizations.localeOf(context).languageCode == 'zh';
            setState(
              () => _actionError = zh ? '请结束当前会话后重试。' : 'End the active sessions and try again.',
            );
            return;
          }
          if (restart) {
            await native.restartAndResume(resume);
          } else {
            await native.installAndRelaunch(resume);
          }
        } else {
          final id = await native.start(resume);
          if (!mounted) {
            await native.end(id);
            return;
          }
          _guideId = id;
          _onGuideUpdate();
        }
      } else if (widget.forService) {
        await _client.desktopMaintenance!.openHelperSettings(p);
      } else {
        await _client.openSystemSettings(p);
      }
    } catch (error) {
      if (mounted) setState(() => _actionError = '$error');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if (status == null && _error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, style: TextStyle(color: context.kd.danger)),
          TextButton(
            onPressed: _checking ? null : () => unawaited(_recheck()),
            child: Text(context.l10n.permissionGuideRecheck),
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
    final l = context.l10n;
    final update = _update;
    final issue = _actionError ?? update?.message ?? _error;
    if (!status.applicable) {
      return KdEmptyState(
        icon: Icons.verified_user_outlined,
        title: l.permissionGuideNotNeededTitle,
        message: l.permissionGuideNotNeededBody,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (issue != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(issue, style: TextStyle(color: context.kd.danger)),
          ),
        if (update?.phase == PermissionGuidePhase.installRequired)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(permissionGuideInstallHint(context, update!.location)),
          ),
        Text(
          widget.forService
              ? l.permissionGuideHelperHint(Brand.productName)
              : l.permissionGuideDesktopHint(Brand.productName),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: KdTokens.s12),
        _PermissionRow(
          icon: Icons.desktop_windows_outlined,
          title: l.permissionGuideScreenTitle,
          body: l.permissionGuideScreenBody(
            widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          ),
          granted: status.screenRecording,
          restartHint: _restartHint(
            context,
            SystemPermission.screenRecording,
            status.screenRecording,
          ),
          actionLabel: _actionLabel(context, SystemPermission.screenRecording),
          onOpen: _acting ? null : () => unawaited(_open(SystemPermission.screenRecording)),
        ),
        const SizedBox(height: KdTokens.s12),
        _PermissionRow(
          icon: Icons.accessibility_new_rounded,
          title: l.permissionGuideAccessibilityTitle,
          body: l.permissionGuideAccessibilityBody(
            widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          ),
          granted: status.accessibility,
          restartHint: _restartHint(context, SystemPermission.accessibility, status.accessibility),
          actionLabel: _actionLabel(context, SystemPermission.accessibility),
          onOpen: _acting ? null : () => unawaited(_open(SystemPermission.accessibility)),
        ),
        const SizedBox(height: KdTokens.s8),
        Row(
          children: [
            if (status.allGranted)
              Expanded(
                child: Row(
                  children: [
                    Icon(Icons.check_circle_rounded, size: 16, color: context.kd.success),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        l.permissionGuideAllGranted,
                        style: Theme.of(context).textTheme.bodySmall!.copyWith(
                          color: context.kd.success,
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

  String? _restartHint(BuildContext context, SystemPermission permission, bool granted) {
    if (_native == null) {
      if (granted || !_opened.contains(permission)) return null;
      return context.l10n.permissionGuideRestartHint(
        widget.forService ? '${Brand.productName} Agent' : Brand.productName,
      );
    }
    if (!_needsRestart(permission)) return null;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return zh ? '重新打开应用后，此权限才会生效。' : 'Reopen the app to apply this permission.';
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.granted,
    required this.restartHint,
    required this.actionLabel,
    required this.onOpen,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool granted;
  final String? restartHint;
  final String? actionLabel;
  final VoidCallback? onOpen;

  /// Below this width the button moves under the text.
  static const double _wideBreakpoint = 440;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final showAction = !granted || actionLabel != null;
    final openButton = OutlinedButton.icon(
      onPressed: onOpen,
      icon: const Icon(Icons.open_in_new_rounded, size: 16),
      label: Text(actionLabel ?? l.permissionGuideOpenSettings),
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: KdTokens.s8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(title, style: text.titleMedium),
            KdStatusPill(
              label: granted ? l.permissionGuideGranted : l.permissionGuideMissing,
              tone: granted ? KdTone.success : KdTone.warning,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(body, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        if (restartHint case final hint?) ...[
          const SizedBox(height: 6),
          Text(
            hint,
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          ),
        ],
      ],
    );
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= _wideBreakpoint;
          final leading = Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: granted ? t.successSoft : t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
            ),
            child: Icon(icon, size: 19, color: granted ? t.success : t.accent),
          );
          return Row(
            crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              leading,
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: wide || !showAction
                    ? details
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          details,
                          const SizedBox(height: KdTokens.s12),
                          openButton,
                        ],
                      ),
              ),
              if (wide && showAction) ...[const SizedBox(width: KdTokens.s12), openButton],
            ],
          );
        },
      ),
    );
  }
}

/// Shows the permission guide in a dialog.
Future<void> showPermissionGuideDialog(BuildContext context, {bool forService = false}) =>
    showDialog<void>(
      context: context,
      builder: (context) => KdDialog(
        title: context.l10n.permissionGuideDialogTitle,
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
