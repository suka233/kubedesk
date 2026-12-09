import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

// What this desktop can do as a host, in words: a small tag with a short note
// where hosting works with limits (Linux), and the reason and the way out
// where it does not work at all (a Wayland session without the screen-sharing
// portal, no display). Controlling other devices is never part of this: it
// works in every case.

/// Whether this app runs on a Linux desktop.
bool isLinuxDesktop(KubeDeskClient client) => client.localDevice.platform == DevicePlatform.linux;

/// What the background service is on a Linux desktop. Only the deb package has
/// one; the AppImage never does.
enum LinuxService {
  /// No service: this computer can be reached only while the app is open.
  absent,

  /// Installed, but not running now.
  installed,

  /// Running, and the app is its control panel: it hosts the incoming sessions.
  running,
}

/// The state of the Linux background service as this app sees it right now.
/// [LinuxService.absent] on every other platform.
LinuxService linuxServiceOf(KubeDeskClient client) {
  if (!isLinuxDesktop(client)) return LinuxService.absent;
  if (client.hostPanel?.hostBackend == HostBackend.service) return LinuxService.running;
  return client.desktopMaintenance?.hostServiceSupported == true
      ? LinuxService.installed
      : LinuxService.absent;
}

/// Rebuilds with [linuxServiceOf] whenever the service starts or stops.
class LinuxServiceBuilder extends StatelessWidget {
  const LinuxServiceBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, LinuxService service) builder;

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    final panel = client.hostPanel;
    if (panel == null) return builder(context, linuxServiceOf(client));
    return StreamBuilder<HostBackend>(
      initialData: panel.hostBackend,
      stream: panel.hostBackendChanges,
      builder: (context, _) => builder(context, linuxServiceOf(client)),
    );
  }
}

/// A quiet tag and a short note under the server status of the home card, for
/// a computer that can be controlled with limits. The note says what is true
/// of this computer: whether the background service hosts it, what the system
/// asks the first time (or every time) somebody connects, and whether the
/// desktop can only show its screen.
class ExperimentalHostNote extends StatelessWidget {
  const ExperimentalHostNote({super.key, required this.support});

  final HostPlatformSupport support;

  @override
  Widget build(BuildContext context) => LinuxServiceBuilder(
    builder: (context, service) {
      final l = context.l10n;
      final t = context.kd;
      final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary);
      final consent = switch (support.consent) {
        HostConsent.once => l.hostSupportConsentOnce,
        HostConsent.eachTime => l.hostSupportConsentEachTime,
        HostConsent.none => null,
      };
      return Column(
        key: const ValueKey('host-support-experimental'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KdStatusPill(
            label: l.hostSupportExperimentalTag,
            tone: KdTone.accent,
            dot: false,
            icon: Icons.science_outlined,
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            switch (service) {
              LinuxService.running => l.hostSupportServiceBody,
              LinuxService.installed => l.hostSupportServiceStoppedBody,
              LinuxService.absent => l.hostSupportExperimentalBody,
            },
            style: style,
          ),
          if (consent != null) ...[
            const SizedBox(height: KdTokens.s8),
            _NoteLine(
              key: const ValueKey('host-support-consent'),
              icon: Icons.screen_share_outlined,
              iconColor: t.textTertiary,
              text: consent,
              style: style,
            ),
          ],
          if (support.viewOnly) ...[
            const SizedBox(height: KdTokens.s8),
            _NoteLine(
              key: const ValueKey('host-support-view-only'),
              icon: Icons.visibility_outlined,
              iconColor: t.warning,
              text: l.hostSupportViewOnly,
              style: style.copyWith(color: t.textSecondary),
            ),
          ],
        ],
      );
    },
  );
}

/// Says that this computer cannot be controlled, why, and how to change that.
/// Stands where the ID and the passwords would be.
///
/// With [framed] it is a box of its own, for the home card. Without, it is the
/// content of a settings row, with the note that the settings for being
/// controlled are not shown.
class HostUnavailableNote extends StatelessWidget {
  const HostUnavailableNote({super.key, required this.support, this.framed = true});

  final HostPlatformSupport support;
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final wayland = support.reason == HostUnavailableReason.waylandSession;
    final portal = support.reason == HostUnavailableReason.portalUnavailable;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _NoteLine(
          icon: Icons.desktop_access_disabled_outlined,
          iconColor: t.textTertiary,
          text: l.hostSupportUnavailableTitle,
          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600, color: t.textPrimary),
        ),
        const SizedBox(height: KdTokens.s4),
        Padding(
          padding: const EdgeInsets.only(left: _NoteLine.indent),
          child: Text(
            switch (support.reason) {
              HostUnavailableReason.waylandSession => l.hostSupportWaylandBody,
              HostUnavailableReason.portalUnavailable => l.hostSupportPortalBody,
              _ => l.hostSupportNoDisplayBody,
            },
            style: text.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
        // The ways out: what to install for the portal, and the X11 session.
        if (portal) ...[
          const SizedBox(height: KdTokens.s12),
          _NoteLine(
            key: const ValueKey('host-support-portal-install'),
            icon: Icons.extension_outlined,
            iconColor: t.accent,
            text: l.hostSupportPortalInstall,
            style: text.bodySmall!.copyWith(color: t.textPrimary, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: KdTokens.s8),
          _NoteLine(
            key: const ValueKey('host-support-portal-x11'),
            icon: Icons.logout_rounded,
            iconColor: t.accent,
            text: l.hostSupportPortalOrX11,
            style: text.bodySmall!.copyWith(color: t.textPrimary, fontWeight: FontWeight.w500),
          ),
        ] else if (wayland) ...[
          const SizedBox(height: KdTokens.s12),
          _NoteLine(
            key: const ValueKey('host-support-wayland-how'),
            icon: Icons.logout_rounded,
            iconColor: t.accent,
            text: l.hostSupportWaylandHow,
            style: text.bodySmall!.copyWith(color: t.textPrimary, fontWeight: FontWeight.w500),
          ),
        ],
        if (!framed) ...[
          const SizedBox(height: KdTokens.s12),
          Padding(
            padding: const EdgeInsets.only(left: _NoteLine.indent),
            child: Text(
              l.hostSupportSettingsNote,
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ),
        ],
      ],
    );
    if (!framed) {
      return Padding(
        key: const ValueKey('host-support-unavailable'),
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
        child: content,
      );
    }
    return Container(
      key: const ValueKey('host-support-unavailable'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s12),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: content,
    );
  }
}

/// An icon and a line of text, the icon centred on the first line.
class _NoteLine extends StatelessWidget {
  const _NoteLine({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.text,
    required this.style,
  });

  static const double indent = 26;

  final IconData icon;
  final Color iconColor;
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: indent - KdTokens.s8,
        height: (style.fontSize ?? 13) * (style.height ?? 1.4),
        child: Center(child: Icon(icon, size: 16, color: iconColor)),
      ),
      const SizedBox(width: KdTokens.s8),
      Expanded(child: Text(text, style: style)),
    ],
  );
}
