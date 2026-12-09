import 'client.dart';

/// How well this desktop can share its own screen and accept remote input.
enum HostSupportLevel {
  /// Fully supported (macOS, Windows).
  supported,

  /// Works with known gaps (Linux X11 sessions).
  experimental,

  /// This device can only control other devices.
  unavailable,
}

/// Why hosting is unavailable on this desktop.
enum HostUnavailableReason {
  /// The graphical session uses Wayland. Sharing it requires the desktop
  /// portal, which is not supported yet. Signing in with an X11 (Xorg)
  /// session enables hosting.
  waylandSession,

  /// No graphical display was found.
  noDisplay,
}

/// Hosting support of the local desktop. Fixed for the lifetime of the
/// process: changing the session type requires signing in again.
class HostPlatformSupport {
  const HostPlatformSupport({
    required this.level,
    this.reason,
    this.sessionType = '',
  }) : assert((level == HostSupportLevel.unavailable) == (reason != null));

  const HostPlatformSupport.supported()
    : level = HostSupportLevel.supported,
      reason = null,
      sessionType = '';

  final HostSupportLevel level;

  /// Set exactly when [level] is [HostSupportLevel.unavailable].
  final HostUnavailableReason? reason;

  /// Session type reported by the desktop, such as `x11` or `wayland`.
  /// Empty when not applicable. For display only.
  final String sessionType;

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
