import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart' show monoStyle;
import 'windows_install.dart';

/// One thing installing brings. When it depends on the service and the service
/// is switched off, it is shown as not included.
class InstallBenefit extends StatelessWidget {
  const InstallBenefit({
    super.key,
    required this.label,
    required this.needsService,
    required this.serviceOn,
  });

  final String label;
  final bool needsService;
  final bool serviceOn;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final included = !needsService || serviceOn;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: included ? label : '$label, ${l.installBenefitNeedsService}',
      child: AnimatedOpacity(
        duration: KdTokens.fast,
        opacity: included ? 1 : 0.6,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  included ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded,
                  size: 16,
                  color: included ? t.success : t.textTertiary,
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: label,
                    style: text.bodyMedium!.copyWith(
                      color: included ? t.textPrimary : t.textSecondary,
                    ),
                    children: [
                      if (!included)
                        TextSpan(
                          text: ' · ${l.installBenefitNeedsService}',
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A checkbox option as a bordered card, like the choices of the settings page.
class InstallChoice extends StatelessWidget {
  const InstallChoice({
    super.key,
    required this.title,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: AnimatedContainer(
        duration: KdTokens.fast,
        decoration: BoxDecoration(
          color: value ? t.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: value ? t.accent.withValues(alpha: 0.6) : t.outline),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            onTap: () => onChanged(!value),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s8,
                KdTokens.s4,
                KdTokens.s12,
                KdTokens.s8,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(value: value, onChanged: (v) => onChanged(v ?? false)),
                  const SizedBox(width: KdTokens.s4),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: KdTokens.s8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: text.bodyLarge!.copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(hint, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A quiet line with a small icon, for the things worth knowing before pressing Install.
class InstallNote extends StatelessWidget {
  const InstallNote({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 14, color: t.textTertiary),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

enum InstallStepState { pending, active, done }

/// One line of the install progress: a check once done, a spinner while it is
/// the current step, an empty ring while it waits.
class InstallStep extends StatelessWidget {
  const InstallStep({super.key, required this.label, required this.state, this.hint});

  final String label;
  final InstallStepState state;

  /// Extra line under an active step.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final active = state == InstallStepState.active;
    final Widget icon = switch (state) {
      InstallStepState.done => Icon(Icons.check_circle_rounded, size: 20, color: t.success),
      InstallStepState.active => SizedBox.square(
        dimension: 20,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: CircularProgressIndicator(strokeWidth: 2.4, color: t.accent),
        ),
      ),
      InstallStepState.pending => Icon(
        Icons.radio_button_unchecked_rounded,
        size: 20,
        color: t.outlineStrong,
      ),
    };
    return Semantics(
      container: true,
      excludeSemantics: true,
      liveRegion: active,
      label: l.installStepState(label, state.name),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSwitcher(
              duration: KdTokens.fast,
              child: KeyedSubtree(key: ValueKey(state), child: icon),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: text.bodyLarge!.copyWith(
                      fontSize: 14,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: switch (state) {
                        InstallStepState.active => t.textPrimary,
                        InstallStepState.done => t.textSecondary,
                        InstallStepState.pending => t.textTertiary,
                      },
                    ),
                  ),
                  if (hint != null) ...[
                    const SizedBox(height: 2),
                    Text(hint!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Explains why an install, uninstall or relaunch did not go through: in plain
/// words for the step that failed, with the installer's own message under
/// "Details".
class InstallProblemBanner extends StatelessWidget {
  const InstallProblemBanner({super.key, required this.failure, required this.titleOverride});

  final InstallFailure failure;

  /// Headline for a plain failure ("The installation didn't finish").
  final String titleOverride;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final detail = failure.detail;
    final banner = switch (failure.kind) {
      InstallFailureKind.busy => KdBanner(
        tone: KdTone.warning,
        title: l.installBusyTitle,
        message: l.installBusyBody,
      ),
      InstallFailureKind.launcherMissing => KdBanner(
        tone: KdTone.neutral,
        title: l.installLauncherMissingTitle,
        message: l.installLauncherMissingBody,
      ),
      InstallFailureKind.timeout => KdBanner(
        tone: KdTone.warning,
        title: failure.whileElevating ? l.installTimeoutElevatingTitle : l.installTimeoutSetupTitle,
        message: failure.whileElevating ? l.installTimeoutElevatingBody : l.installTimeoutSetupBody,
      ),
      InstallFailureKind.failed => KdBanner(
        tone: KdTone.danger,
        title: titleOverride,
        message: installReasonText(l, failure.reasonCode),
      ),
    };
    final hasDetail =
        detail != null &&
        (failure.kind == InstallFailureKind.failed || failure.kind == InstallFailureKind.timeout);
    if (!hasDetail) return banner;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        banner,
        InstallDetails(text: detail),
      ],
    );
  }
}

/// "Details": the installer's own words, folded away until asked for. They are
/// English and meant for whoever helps, so they can be selected and copied.
class InstallDetails extends StatefulWidget {
  const InstallDetails({super.key, required this.text});

  final String text;

  @override
  State<InstallDetails> createState() => _InstallDetailsState();
}

class _InstallDetailsState extends State<InstallDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('install-details-toggle'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => setState(() => _open = !_open),
            icon: Icon(
              _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
            ),
            label: Text(_open ? l.installDetailsHide : l.installDetails),
          ),
        ),
        AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Container(
                  key: const ValueKey('install-details'),
                  margin: const EdgeInsets.only(bottom: KdTokens.s4),
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s12,
                    KdTokens.s8,
                    KdTokens.s4,
                    KdTokens.s8,
                  ),
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl),
                    border: Border.all(color: t.outline),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.installDetailsNote,
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                            const SizedBox(height: KdTokens.s4),
                            SelectableText(
                              widget.text,
                              key: const ValueKey('install-details-text'),
                              style: monoStyle(
                                context,
                                size: 12,
                                weight: FontWeight.w400,
                                color: t.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      KdCopyButton(
                        text: () => widget.text,
                        tooltip: l.actionCopy,
                        copiedTooltip: l.actionCopied,
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
