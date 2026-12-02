import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';

/// Explains the system permissions the host side needs (macOS) and shows live
/// whether each one is granted. On systems without manual permissions it
/// shows a neutral note instead.
class PermissionGuide extends StatefulWidget {
  const PermissionGuide({super.key, this.forService = false});

  /// Queries the independently identified unattended helper when true.
  final bool forService;

  @override
  State<PermissionGuide> createState() => _PermissionGuideState();
}

class _PermissionGuideState extends State<PermissionGuide> {
  SystemPermissionStatus? _status;
  StreamSubscription<SystemPermissionStatus>? _sub;
  final Set<SystemPermission> _opened = {};
  bool _checking = false;
  String? _error;
  Timer? _poll;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void initState() {
    super.initState();
    if (widget.forService) {
      _poll = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!_checking) unawaited(_recheck());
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
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _recheck() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final s = widget.forService
          ? await _client.desktopMaintenance!.helperPermissions()
          : await _client.checkSystemPermissions();
      if (mounted) setState(() => _status = s);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _open(SystemPermission p) async {
    setState(() => _opened.add(p));
    try {
      if (widget.forService) {
        await _client.desktopMaintenance!.openHelperSettings(p);
      } else {
        await _client.openSystemSettings(p);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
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
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_error!, style: TextStyle(color: context.kd.danger)),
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
          restartProduct: widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          title: l.permissionGuideScreenTitle,
          body: l.permissionGuideScreenBody(
            widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          ),
          granted: status.screenRecording,
          opened: _opened.contains(SystemPermission.screenRecording),
          onOpen: () => unawaited(_open(SystemPermission.screenRecording)),
        ),
        const SizedBox(height: KdTokens.s12),
        _PermissionRow(
          icon: Icons.accessibility_new_rounded,
          restartProduct: widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          title: l.permissionGuideAccessibilityTitle,
          body: l.permissionGuideAccessibilityBody(
            widget.forService ? '${Brand.productName} Agent' : Brand.productName,
          ),
          granted: status.accessibility,
          opened: _opened.contains(SystemPermission.accessibility),
          onOpen: () => unawaited(_open(SystemPermission.accessibility)),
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
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.granted,
    required this.opened,
    required this.onOpen,
    required this.restartProduct,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool granted;
  final bool opened;
  final VoidCallback onOpen;
  final String restartProduct;

  /// Below this width the button moves under the text.
  static const double _wideBreakpoint = 440;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final openButton = OutlinedButton.icon(
      onPressed: onOpen,
      icon: const Icon(Icons.open_in_new_rounded, size: 16),
      label: Text(l.permissionGuideOpenSettings),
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
        if (!granted && opened) ...[
          const SizedBox(height: 6),
          Text(
            l.permissionGuideRestartHint(restartProduct),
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
                child: wide || granted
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
              if (wide && !granted) ...[const SizedBox(width: KdTokens.s12), openButton],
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
