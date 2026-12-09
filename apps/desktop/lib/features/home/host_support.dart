import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

// What this desktop can do as a host, in words: a small tag with a short line
// where hosting works with limits (an X11 session on Linux), and the reason and
// the way out where it does not work at all (a Wayland session, no display).
// Controlling other devices is never part of this: it works in every case.

/// Whether this app runs on a Linux desktop.
bool isLinuxDesktop(KubeDeskClient client) => client.localDevice.platform == DevicePlatform.linux;

/// A quiet tag and one sentence under the server status of the home card, for a
/// computer that can be controlled with limits.
class ExperimentalHostNote extends StatelessWidget {
  const ExperimentalHostNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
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
          l.hostSupportExperimentalBody,
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
        ),
      ],
    );
  }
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
            wayland ? l.hostSupportWaylandBody : l.hostSupportNoDisplayBody,
            style: text.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
        if (wayland) ...[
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
