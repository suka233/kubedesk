import 'client.dart';

/// How well this desktop can share its own screen and accept remote input.
enum HostSupportLevel {
  /// Fully supported (macOS, Windows).
  supported,

  /// Works with known gaps on Linux.
  experimental,

  /// This device can only control other devices.
  unavailable,
}

/// Why hosting is unavailable on this desktop.
enum HostUnavailableReason {
  /// An older native bridge did not support hosting in Wayland sessions.
  waylandSession,

  /// The Wayland session has no desktop portal for sharing monitors.
  portalUnavailable,

  /// No graphical display was found.
  noDisplay,
}

/// Native capture and input backend reported by the Linux bridge.
enum HostCaptureBackend { x11, portal }

/// When the desktop asks for screen sharing consent.
enum HostConsent { none, once, eachTime }

/// Hosting support of the local desktop. Fixed for the lifetime of the
/// process: changing the session type requires signing in again.
class HostPlatformSupport {
  const HostPlatformSupport({
    required this.level,
    this.reason,
    this.sessionType = '',
    this.backend,
    this.consent = HostConsent.none,
    this.viewOnly = false,
  }) : assert((level == HostSupportLevel.unavailable) == (reason != null));

  const HostPlatformSupport.supported()
    : level = HostSupportLevel.supported,
      reason = null,
      sessionType = '',
      backend = null,
      consent = HostConsent.none,
      viewOnly = false;

  factory HostPlatformSupport.fromJson(Map<String, Object?> json) =>
      HostPlatformSupport(
        level: HostSupportLevel.values.byName(json['level'] as String),
        reason: switch (json['reason']) {
          final String reason => HostUnavailableReason.values.byName(reason),
          _ => null,
        },
        sessionType: json['sessionType'] as String,
        backend: switch (json['backend']) {
          final String backend => HostCaptureBackend.values.byName(backend),
          _ => null,
        },
        consent: switch (json['consent']) {
          final String consent => HostConsent.values.byName(consent),
          _ => HostConsent.none,
        },
        viewOnly: json['viewOnly'] == true,
      );

  final HostSupportLevel level;

  /// Set exactly when [level] is [HostSupportLevel.unavailable].
  final HostUnavailableReason? reason;

  /// Session type reported by the desktop, such as `x11` or `wayland`.
  /// Empty when not applicable. For display only.
  final String sessionType;

  final HostCaptureBackend? backend;
  final HostConsent consent;

  /// Whether the desktop can share its screen without accepting remote input.
  final bool viewOnly;

  /// Whether this device registers as a host that others can connect to.
  bool get canHost => level != HostSupportLevel.unavailable;
}

/// Implemented by clients on platforms where hosting can be limited (Linux).
/// Clients that do not implement it support hosting fully.
abstract interface class HostPlatformSupportAccess {
  HostPlatformSupport get hostPlatformSupport;
}

/// Reads [HostPlatformSupport] from any client.
extension HostPlatformSupportOf on KubeDeskClient {
  HostPlatformSupport get hostSupport {
    final client = this;
    return client is HostPlatformSupportAccess
        ? (client as HostPlatformSupportAccess).hostPlatformSupport
        : const HostPlatformSupport.supported();
  }
}
