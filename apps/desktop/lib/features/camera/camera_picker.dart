import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'camera_live.dart';
import 'camera_texts.dart';

/// The entry of the "more" menu that looks at a camera of the other computer.
/// It is not there where the other side cannot show a camera, or an
/// administrator rule forbids it.
class CameraMenuEntry extends StatelessWidget {
  const CameraMenuEntry({super.key, required this.live, required this.onPressed});

  final CameraLive live;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (!live.available) return const SizedBox.shrink();
      final l = context.l10n;
      return Tooltip(
        message: live.inUse ? l.cameraMenuEntryOpen : l.cameraMenuEntryHint,
        child: MenuItemButton(
          // Not the camera of the recording entry next to it: this one looks into
          // the other computer's room.
          leadingIcon: const Icon(Icons.camera_indoor_outlined),
          onPressed: onPressed,
          child: Text(l.cameraMenuEntry),
        ),
      );
    },
  );
}

/// Lists the cameras of the other computer and returns the one that was chosen,
/// or null when the dialog was closed.
Future<CameraDevice?> showCameraPicker(
  BuildContext context, {
  required CameraLive live,
  required String peerName,
}) => showDialog<CameraDevice>(
  context: context,
  builder: (context) => CameraPickerDialog(live: live, peerName: peerName),
);

class CameraPickerDialog extends StatefulWidget {
  const CameraPickerDialog({super.key, required this.live, required this.peerName});

  final CameraLive live;
  final String peerName;

  @override
  State<CameraPickerDialog> createState() => _CameraPickerDialogState();
}

class _CameraPickerDialogState extends State<CameraPickerDialog> {
  @override
  void initState() {
    super.initState();
    widget.live.loadDevices();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: widget.live,
      builder: (context, _) {
        final live = widget.live;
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
          body = _Loading(label: l.cameraPickerLoading);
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
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
            child: KdEmptyState(
              key: const ValueKey('camera-picker-empty'),
              icon: Icons.videocam_off_outlined,
              title: l.cameraPickerEmptyTitle,
              message: l.cameraPickerEmptyBody,
            ),
          );
        } else {
          body = Column(
            key: const ValueKey('camera-picker-list'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final device in devices) ...[
                _DeviceTile(
                  device: device,
                  onTap: () => Navigator.pop(context, device),
                ),
                const SizedBox(height: KdTokens.s8),
              ],
            ],
          );
        }
        return KdDialog(
          title: l.cameraPickerTitle(widget.peerName),
          icon: Icons.videocam_outlined,
          maxWidth: 440,
          actions: [
            TextButton(
              key: const ValueKey('camera-picker-cancel'),
              onPressed: () => Navigator.pop(context),
              child: Text(l.actionCancel),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.cameraPickerIntro,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s16),
              body,
            ],
          ),
        );
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: KdTokens.s20),
    child: Row(
      key: const ValueKey('camera-picker-loading'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2)),
        const SizedBox(width: KdTokens.s12),
        Flexible(
          child: Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
        ),
      ],
    ),
  );
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, required this.onTap});

  final CameraDevice device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = cameraDisplayName(l, device.id, device.name);
    final largest = cameraLargest(device);
    return Material(
      color: t.surfaceSunken,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        side: BorderSide(color: t.outline),
      ),
      child: InkWell(
        key: ValueKey('camera-device-${device.id}'),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(Icons.videocam_outlined, size: 20, color: t.accent),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall,
                    ),
                    if (largest != null)
                      Text(
                        l.cameraResolutionUpTo(cameraSizeText(largest.width, largest.height)),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: t.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
