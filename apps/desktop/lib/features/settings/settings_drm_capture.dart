import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_read_only.dart';
import 'settings_widgets.dart';
import 'unattended_status.dart';

/// The experimental switch of the Linux background service for reading the screen straight from
/// the graphics card (DRM) where the desktop portal cannot give it: the Wayland sign-in screen,
/// the lock screen, and a session nobody granted permission to. With it the service also types
/// through a virtual keyboard and mouse, so a computer can be signed in to and unlocked
/// remotely. Off by default.
///
/// Renders nothing while the status is unknown, and where the service does not offer the
/// setting. For a sign-in that may only look it shows how things stand and does not respond.
class DrmCaptureTile extends StatefulWidget {
  const DrmCaptureTile({super.key});

  @override
  State<DrmCaptureTile> createState() => _DrmCaptureTileState();
}

class _DrmCaptureTileState extends State<DrmCaptureTile> {
  final GlobalKey<UnattendedReadinessBuilderState> _status = GlobalKey();

  /// The value asked for, shown until the service has answered.
  bool? _pending;

  Future<void> _change(bool value) async {
    if (_pending != null) return;
    final l = context.l10n;
    setState(() => _pending = value);
    try {
      await runUnlocked(
        context,
        () => KubeDeskClient.instance.connectTargets.setDrmCapture(value),
      );
    } on Object catch (error) {
      if (mounted) showKdToast(context, settingsErrorText(l, error), tone: KdTone.danger);
    } finally {
      // Read what the service holds now: it is the value to show whether or not the change went through.
      await _status.currentState?.reload();
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) => UnattendedReadinessBuilder(
    key: _status,
    builder: (context, r) {
      final current = r?.drmCapture;
      if (r == null || r.platform != DevicePlatform.linux || current == null) {
        return const SizedBox.shrink();
      }
      final l = context.l10n;
      return ReadOnlyScope(
        readOnly: r.readOnly,
        child: SettingTile(
          key: const ValueKey('settings-drm-capture'),
          title: l.settingsDrmTitle,
          hint: l.settingsDrmHint,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              KdStatusPill(
                key: const ValueKey('settings-drm-capture-tag'),
                label: l.hostSupportExperimentalTag,
                tone: KdTone.accent,
                dot: false,
                icon: Icons.science_outlined,
              ),
              const SizedBox(width: KdTokens.s12),
              Semantics(
                label: l.settingsDrmTitle,
                child: Switch(
                  key: const ValueKey('settings-drm-capture-switch'),
                  value: _pending ?? current,
                  onChanged: (v) => unawaited(_change(v)),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
