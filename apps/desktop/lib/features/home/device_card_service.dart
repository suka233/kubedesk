import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'device_identity.dart';

// The home card while this sign-in is not the one the background service takes
// its orders from. Three cases:
//  - starting: the service is about to answer;
//  - read-only: the service shows its public side (ID, name, state) to every
//    sign-in, but the passwords and settings only to the one that owns them;
//  - another login: an older service that shows nothing to this sign-in.

/// While the background service starts: a spinner and one short line.
class ServiceStarting extends StatelessWidget {
  const ServiceStarting({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      key: const ValueKey('device-card-service-starting'),
      children: [
        SizedBox.square(
          dimension: 14,
          child: CircularProgressIndicator(strokeWidth: 1.5, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            context.l10n.hostServiceStarting,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// What this card says to a sign-in that only gets the public side of the
/// service: who the computer is, why the passwords are not here, and whether
/// others can pick this session.
class ReadOnlyDeviceBody extends StatelessWidget {
  const ReadOnlyDeviceBody({
    super.key,
    required this.client,
    required this.status,
    required this.onCopyId,
  });

  final KubeDeskClient client;
  final WindowsHostStatus status;
  final Future<void> Function(String text, String message) onCopyId;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final name = status.deviceName.trim();
    return Column(
      key: const ValueKey('device-card-read-only'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DeviceHeader(client: client, name: name.isEmpty ? l.deviceUnnamed : name, canRename: false),
        const SizedBox(height: KdTokens.s12),
        ServerStatusLine(kind: status.serverStatus, hasServer: true, actions: false),
        const SizedBox(height: KdTokens.s24),
        DeviceIdBlock(
          id: status.deviceId,
          registering: status.serverStatus == ServerStatusKind.connecting,
          missingHint: false,
          onCopy: onCopyId,
        ),
        const SizedBox(height: KdTokens.s20),
        _ReadOnlyNotes(status: status),
        const SizedBox(height: KdTokens.s4),
        LearnMoreButton(
          onPressed: () => unawaited(showServiceInfoDialog(context, readOnly: true)),
        ),
      ],
    );
  }
}

/// Whether the current Windows session is a Remote Desktop one that a
/// controller may pick.
bool offersRemoteDesktopSession(WindowsHostStatus status) {
  if (status.currentWindowsSessionSelectable != true) return false;
  final id = status.currentWindowsSessionId;
  return status.windowsSessions?.any(
        (s) => s.id == id && s.kind == WindowsSessionKind.rdp,
      ) ??
      false;
}

/// The one line that stands where the passwords would be, and below it the
/// line about being chosen as a session.
class _ReadOnlyNotes extends StatelessWidget {
  const _ReadOnlyNotes({required this.status});

  final WindowsHostStatus status;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final (icon, reason) = switch (status.readOnlyReason) {
      HostServiceReadOnlyReason.differentConsoleUser => (
        Icons.lock_outline_rounded,
        l.hostServiceReadOnlyDifferentUser,
      ),
      HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator => (
        Icons.lock_outline_rounded,
        l.hostServiceReadOnlyVacantConsole,
      ),
      // Also what a reason this app does not know turns into.
      HostServiceReadOnlyReason.fullPanelUnavailable || null => (
        Icons.info_outline_rounded,
        l.hostServiceReadOnlyUnavailable,
      ),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s12),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _NoteRow(
            key: const ValueKey('device-card-read-only-reason'),
            icon: icon,
            text: reason,
            style: text.bodyMedium!.copyWith(color: t.textPrimary),
          ),
          if (offersRemoteDesktopSession(status)) ...[
            const SizedBox(height: KdTokens.s12),
            _NoteRow(
              key: const ValueKey('device-card-read-only-session-hint'),
              icon: Icons.desktop_windows_outlined,
              text: l.hostServiceSessionSelectable,
              style: text.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({super.key, required this.icon, required this.text, required this.style});

  final IconData icon;
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      // Centred on the first line: the icon is as high as the line.
      SizedBox(
        height: (style.fontSize ?? 13) * (style.height ?? 1.4),
        child: Center(child: Icon(icon, size: 16, color: context.kd.textTertiary)),
      ),
      const SizedBox(width: KdTokens.s12),
      Expanded(child: Text(text, style: style)),
    ],
  );
}

/// The older service, which shows this sign-in nothing of the computer: one
/// short line, the rest behind "Learn more".
class ServiceElsewhereNote extends StatelessWidget {
  const ServiceElsewhereNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Row(
      key: const ValueKey('device-card-service-note-elsewhere'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.verified_user_outlined, size: 18, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l.hostServiceOtherSessionTitle,
                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              const SizedBox(height: 2),
              Text(
                l.hostServiceOtherSessionBody,
                style: text.bodySmall!.copyWith(color: t.textSecondary),
              ),
              LearnMoreButton(
                onPressed: () => unawaited(showServiceInfoDialog(context, readOnly: false)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A small text button under a note; it opens the fuller explanation.
class LearnMoreButton extends StatelessWidget {
  const LearnMoreButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    key: const ValueKey('device-card-learn-more'),
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.only(right: 8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    onPressed: onPressed,
    child: Text(context.l10n.hostServiceLearnMore),
  );
}

/// Explains, in a few sentences, how the background service, the computer's
/// own screen and the Remote Desktop sessions relate. [readOnly] picks the
/// text for a sign-in that gets the public side of the service; otherwise it
/// is the one for an older service that shows this sign-in nothing.
Future<void> showServiceInfoDialog(BuildContext context, {required bool readOnly}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _ServiceInfoDialog(readOnly: readOnly),
    );

class _ServiceInfoDialog extends StatelessWidget {
  const _ServiceInfoDialog({required this.readOnly});

  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final sections = readOnly
        ? [
            (
              Icons.verified_user_outlined,
              l.hostServiceInfoServiceHeading,
              l.hostServiceInfoService,
            ),
            (
              Icons.lock_outline_rounded,
              l.hostServiceInfoPasswordHeading,
              l.hostServiceInfoPassword,
            ),
            (
              Icons.desktop_windows_outlined,
              l.hostServiceInfoSessionHeading,
              l.hostServiceInfoSession,
            ),
          ]
        : [
            (
              Icons.verified_user_outlined,
              l.hostServiceOtherSessionWhyHeading,
              l.hostServiceOtherSessionWhy,
            ),
            (
              Icons.devices_other_rounded,
              l.hostServiceOtherSessionMoreHeading,
              l.hostServiceOtherSessionMore,
            ),
          ];
    return KdDialog(
      key: const ValueKey('device-card-service-dialog'),
      title: readOnly ? l.hostServiceInfoTitle : l.hostServiceOtherSessionTitle,
      icon: Icons.info_outline_rounded,
      maxWidth: 480,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionClose),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < sections.length; i++)
            _InfoSection(
              icon: sections[i].$1,
              heading: sections[i].$2,
              body: sections[i].$3,
              last: i == sections.length - 1,
            ),
        ],
      ),
    );
  }
}

class _InfoSection extends StatelessWidget {
  const _InfoSection({
    required this.icon,
    required this.heading,
    required this.body,
    required this.last,
  });

  final IconData icon;
  final String heading;
  final String body;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : KdTokens.s16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
            ),
            child: Icon(icon, size: 17, color: t.accent),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    heading,
                    style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                ),
                const SizedBox(height: 2),
                Text(body, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
