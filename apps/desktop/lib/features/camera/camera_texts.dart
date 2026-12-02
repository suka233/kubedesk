import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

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
/// number is known (the host side is told no names).
String cameraDisplayName(AppLocalizations l, int id, [String? name]) =>
    (name != null && name.trim().isNotEmpty) ? name.trim() : l.cameraDeviceFallback(id);

/// `1280×720`.
String cameraSizeText(int width, int height) => '$width×$height';

/// The largest size a camera offers, or null when it names none.
CameraResolution? cameraLargest(CameraDevice device) {
  CameraResolution? best;
  for (final r in device.resolutions) {
    if (best == null || r.width * r.height > best.width * best.height) best = r;
  }
  return best;
}
