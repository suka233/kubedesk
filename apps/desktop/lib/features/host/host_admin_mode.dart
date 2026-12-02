import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// The administrator-mode interface of [client], or null on a computer that
/// cannot switch to it.
WindowsElevationAccess? hostElevationOf(KubeDeskClient client) {
  final value = client;
  return value is WindowsElevationAccess ? value as WindowsElevationAccess : null;
}

/// Builds [builder] with whether this computer is in administrator mode right
/// now, and the interface to end it. Without the interface it is always false.
class HostAdminModeBuilder extends StatelessWidget {
  const HostAdminModeBuilder({super.key, required this.client, required this.builder});

  final KubeDeskClient client;
  final Widget Function(BuildContext context, WindowsElevationAccess? access, bool administrator)
  builder;

  @override
  Widget build(BuildContext context) {
    final access = hostElevationOf(client);
    if (access == null) return builder(context, null, false);
    return StreamBuilder<ElevationState>(
      initialData: access.hostElevationState,
      stream: access.hostElevationChanges,
      builder: (context, snapshot) =>
          builder(context, access, (snapshot.data ?? access.hostElevationState).administrator),
    );
  }
}

/// Says that the person controlling this computer works with administrator
/// rights, and ends that with one press. With [slim] it is one line for the
/// bar.
class HostAdminModeNote extends StatefulWidget {
  const HostAdminModeNote({super.key, required this.access, this.slim = false});

  final WindowsElevationAccess access;
  final bool slim;

  @override
  State<HostAdminModeNote> createState() => _HostAdminModeNoteState();
}

class _HostAdminModeNoteState extends State<HostAdminModeNote> {
  bool _ending = false;

  Future<void> _end() async {
    if (_ending) return;
    setState(() => _ending = true);
    try {
      await widget.access.endElevation();
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostAdminModeEndFailed);
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final slim = widget.slim;
    final end = TextButton(
      key: const ValueKey('host-admin-end'),
      style: TextButton.styleFrom(
        foregroundColor: t.danger,
        minimumSize: Size(0, slim ? 26 : 32),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: text.labelMedium!.copyWith(fontWeight: FontWeight.w600),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: _ending ? null : () => unawaited(_end()),
      child: Text(l.hostAdminModeEnd),
    );
    if (slim) {
      return Semantics(
        container: true,
        liveRegion: true,
        label: l.hostAdminModeTitle,
        child: Row(
          key: const ValueKey('host-admin-note'),
          children: [
            Icon(Icons.admin_panel_settings_rounded, size: 14, color: t.warning),
            const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: l.hostAdminModeHint,
                child: Text(
                  l.hostAdminModeTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelMedium!.copyWith(color: t.textPrimary),
                ),
              ),
            ),
            end,
          ],
        ),
      );
    }
    return Semantics(
      container: true,
      liveRegion: true,
      label: '${l.hostAdminModeTitle}. ${l.hostAdminModeHint}',
      child: Container(
        key: const ValueKey('host-admin-note'),
        padding: const EdgeInsets.fromLTRB(KdTokens.s12, 6, KdTokens.s8, 10),
        decoration: BoxDecoration(
          color: t.warningSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.warning.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.admin_panel_settings_rounded, size: 18, color: t.warning),
                const SizedBox(width: KdTokens.s8),
                Expanded(
                  child: Text(
                    l.hostAdminModeTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                ),
                end,
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26, right: KdTokens.s4),
              child: Text(
                l.hostAdminModeHint,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
