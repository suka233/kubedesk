import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../home/home_styles.dart';

/// Where turning on "run in the background" stands, shown under its row in the
/// unattended access wizard.
sealed class BackgroundProgress {
  const BackgroundProgress();
}

/// The request is on its way.
final class BackgroundWorking extends BackgroundProgress {
  const BackgroundWorking();
}

/// The background item runs.
final class BackgroundDone extends BackgroundProgress {
  const BackgroundDone();
}

/// macOS wants the person to allow the login item in System Settings.
final class BackgroundNeedsApproval extends BackgroundProgress {
  const BackgroundNeedsApproval(this.openLoginSettings, {this.stillWaiting = false});

  final Future<void> Function() openLoginSettings;

  /// Whether a check that the person asked for found the item still not allowed.
  final bool stillWaiting;
}

/// A server has to be set up and trusted first.
final class BackgroundNeedsServer extends BackgroundProgress {
  const BackgroundNeedsServer();
}

/// The system or the background agent said no.
final class BackgroundFailed extends BackgroundProgress {
  const BackgroundFailed(this.error);

  final Object? error;
}

/// The name that the login item has in System Settings.
String backgroundAgentName() => '${Brand.productName} Agent';

/// What an error says to someone who has to report it: the system's own words with its error
/// domain and number, which the person can read out or send as a picture.
String technicalDetails(Object? error) {
  if (error is PlatformException) {
    final lines = [
      if (error.message case final message? when message.isNotEmpty) message,
      if (error.details case {'domain': final Object domain, 'code': final Object code}) ...[
        'domain: $domain',
        'code: $code',
      ] else
        'code: ${error.code}',
    ];
    return lines.join('\n');
  }
  if (error is KdError) return '${error.code}: ${error.message}';
  return '$error';
}

/// Whether [error] comes from the system rather than from this app or its agent.
bool isSystemError(Object? error) =>
    error is PlatformException && error.details is Map && (error.details as Map)['domain'] != null;

/// The state of turning on the background item, as a note with the next step in it. Nothing
/// that the person has to work out: what happened, what to do, where the button is.
class BackgroundProgressNote extends StatelessWidget {
  const BackgroundProgressNote({
    super.key,
    required this.progress,
    required this.checking,
    required this.permissionsNext,
    required this.canOpenLoginSettings,
    required this.onOpenLoginSettings,
    required this.onRecheck,
    required this.onRetry,
  });

  final BackgroundProgress progress;

  /// Whether a check that the person asked for is running now.
  final bool checking;

  /// Whether the permissions of the background agent are still to be turned on.
  final bool permissionsNext;

  /// Whether the Login Items pane can be opened from here when nothing asked for it.
  final bool canOpenLoginSettings;
  final VoidCallback onOpenLoginSettings;
  final VoidCallback onRecheck;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final product = Brand.productName;
    return switch (progress) {
      BackgroundWorking() => _Working(label: l.settingsUnattendedBackgroundWorking),
      BackgroundDone() => _Frame(
        key: const ValueKey('background-done'),
        tone: KdTone.success,
        icon: Icons.check_circle_rounded,
        title: l.settingsUnattendedBackgroundDoneTitle,
        children: [
          _Body(l.settingsUnattendedBackgroundDoneBody(product)),
          if (permissionsNext) _Body(l.settingsUnattendedBackgroundDoneNext),
        ],
      ),
      final BackgroundNeedsApproval approval => _Frame(
        key: const ValueKey('background-approval'),
        tone: KdTone.accent,
        icon: Icons.admin_panel_settings_outlined,
        title: l.settingsUnattendedBackgroundApprovalTitle,
        actions: [
          FilledButton.icon(
            key: const ValueKey('background-approval-open'),
            onPressed: checking ? null : onOpenLoginSettings,
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: Text(l.settingsUnattendedBackgroundApprovalOpen),
          ),
          OutlinedButton(
            key: const ValueKey('background-approval-recheck'),
            onPressed: checking ? null : onRecheck,
            child: checking
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l.settingsUnattendedBackgroundApprovalRecheck),
          ),
        ],
        children: [
          _Body(l.settingsUnattendedBackgroundApprovalLead(product)),
          const SizedBox(height: KdTokens.s8),
          _Step(1, l.settingsUnattendedBackgroundApprovalStep1),
          _Step(2, l.settingsUnattendedBackgroundApprovalStep2(backgroundAgentName())),
          _Step(3, l.settingsUnattendedBackgroundApprovalStep3),
          if (approval.stillWaiting) ...[
            const SizedBox(height: KdTokens.s8),
            Semantics(
              liveRegion: true,
              child: Text(
                l.settingsUnattendedBackgroundApprovalStillWaiting(backgroundAgentName()),
                key: const ValueKey('background-still-waiting'),
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.warning),
              ),
            ),
          ],
        ],
      ),
      BackgroundNeedsServer() => _Frame(
        key: const ValueKey('background-server'),
        tone: KdTone.warning,
        icon: Icons.dns_outlined,
        title: l.settingsUnattendedBackgroundServerTitle,
        children: [_Body(l.settingsUnattendedBackgroundServerBody)],
      ),
      final BackgroundFailed failed => _Frame(
        key: const ValueKey('background-failed'),
        tone: KdTone.danger,
        icon: Icons.error_outline_rounded,
        title: l.settingsUnattendedBackgroundFailedTitle,
        actions: [
          FilledButton.icon(
            key: const ValueKey('background-retry'),
            onPressed: checking ? null : onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(l.actionRetry),
          ),
          if (canOpenLoginSettings)
            OutlinedButton.icon(
              key: const ValueKey('background-failed-open'),
              onPressed: checking ? null : onOpenLoginSettings,
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text(l.settingsUnattendedBackgroundApprovalOpen),
            ),
        ],
        children: [
          _Body(
            isSystemError(failed.error)
                ? l.settingsUnattendedBackgroundFailedSystem
                : l.settingsUnattendedBackgroundFailedOther,
          ),
          TechnicalDetails(text: technicalDetails(failed.error)),
        ],
      ),
    };
  }
}

class _Working extends StatelessWidget {
  const _Working({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      child: Row(
        key: const ValueKey('background-working'),
        children: [
          SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// A tinted box with an icon, a title, the words and the buttons.
class _Frame extends StatelessWidget {
  const _Frame({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    required this.children,
    this.actions = const [],
  });

  final KdTone tone;
  final IconData icon;
  final String title;
  final List<Widget> children;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = tone.foreground(t);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: fg.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: fg),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Semantics(
              liveRegion: true,
              container: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                  const SizedBox(height: 4),
                  ...children,
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: KdTokens.s12),
                    Wrap(spacing: KdTokens.s8, runSpacing: KdTokens.s8, children: actions),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
    ),
  );
}

/// One numbered line of what to do.
class _Step extends StatelessWidget {
  const _Step(this.number, this.text);

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final style = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
            child: Text(
              '$number',
              style: style.labelSmall!.copyWith(color: t.onAccent, height: 1, letterSpacing: 0),
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(text, style: style.bodyMedium!.copyWith(color: t.textPrimary)),
          ),
        ],
      ),
    );
  }
}

/// What the system said, behind one click, where it can be selected and copied. It stays out of
/// the way for people who only want to know what to do, and is there for the one who has to
/// report the problem.
class TechnicalDetails extends StatefulWidget {
  const TechnicalDetails({super.key, required this.text});

  final String text;

  @override
  State<TechnicalDetails> createState() => _TechnicalDetailsState();
}

class _TechnicalDetailsState extends State<TechnicalDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            // A long label gives way to the copy button rather than pushing it out.
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Semantics(
                  expanded: _open,
                  child: TextButton.icon(
                    key: const ValueKey('background-details-toggle'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.only(right: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: t.textSecondary,
                    ),
                    onPressed: () => setState(() => _open = !_open),
                    icon: Icon(
                      _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 18,
                    ),
                    label: Text(l.settingsUnattendedDetails),
                  ),
                ),
              ),
            ),
            if (_open)
              KdCopyButton(
                key: const ValueKey('background-details-copy'),
                text: () => widget.text,
                tooltip: l.actionCopy,
                copiedTooltip: l.actionCopied,
              ),
          ],
        ),
        Reveal(
          show: _open,
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: KdTokens.s4),
            padding: const EdgeInsets.all(KdTokens.s12),
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              border: Border.all(color: t.outline),
            ),
            child: SelectableText(
              widget.text,
              key: const ValueKey('background-details-text'),
              style: monoStyle(context, size: 12, weight: FontWeight.w400, color: t.textPrimary),
            ),
          ),
        ),
      ],
    );
  }
}
