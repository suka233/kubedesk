import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../home/home_styles.dart' show monoStyle;

/// Whether [error] is the refusal to install while remote sessions are running.
bool isInstallerOfferBusy(Object error) => error is KdError && error.code == 'busy';

/// The technical line of a failure to start the install, shown small so that
/// it can be read out or looked up. Empty when there is none.
String installerOfferErrorDetail(Object error) =>
    (error is KdError ? error.message : '$error').trim();

/// Asks whether to install the installer that was opened: a newer version
/// (the usual case) or an older one (a downgrade, which is not the default).
///
/// The dialog follows [offer]: a later installer replaces the one on screen and
/// the dialog starts over. It closes itself, without any result, when the user
/// answers; the owner then forgets the offer. Installing hands the offer to
/// [offers] and, when that works, the app exits, so the dialog never sees an end.
class InstallerOfferDialog extends StatefulWidget {
  const InstallerOfferDialog({super.key, required this.offers, required this.offer});

  final InstallerOffers offers;
  final ValueListenable<InstallerOffer> offer;

  @override
  State<InstallerOfferDialog> createState() => _InstallerOfferDialogState();
}

enum _Phase { idle, preparing, busy, failed }

class _InstallerOfferDialogState extends State<InstallerOfferDialog> {
  final _primary = FocusNode(debugLabel: 'installer offer primary');
  _Phase _phase = _Phase.idle;
  String _detail = '';

  @override
  void initState() {
    super.initState();
    widget.offer.addListener(_onOfferChanged);
  }

  @override
  void dispose() {
    widget.offer.removeListener(_onOfferChanged);
    _primary.dispose();
    super.dispose();
  }

  /// A different installer was opened: whatever was said about the last one no
  /// longer applies, and the default answer may be a different button.
  void _onOfferChanged() {
    setState(() {
      _phase = _Phase.idle;
      _detail = '';
    });
    _focusPrimary();
  }

  void _focusPrimary() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _primary.requestFocus();
  });

  Future<void> _install() async {
    setState(() => _phase = _Phase.preparing);
    try {
      await widget.offers.installOffer();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = isInstallerOfferBusy(error) ? _Phase.busy : _Phase.failed;
        _detail = isInstallerOfferBusy(error) ? '' : installerOfferErrorDetail(error);
      });
      _focusPrimary();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final offer = widget.offer.value;
    final older = offer.kind == InstallerOfferKind.older;
    final preparing = _phase == _Phase.preparing;
    final title = older
        ? l.installerOfferOlderTitle
        : l.installerOfferNewerTitle(Brand.productName, offer.version);

    // The button that starts the install, with its own waiting state.
    Widget installButton({required bool primary}) {
      final label = preparing
          ? l.installerOfferPreparing
          : _phase == _Phase.failed
          ? l.installerOfferRetry
          : older
          ? l.installerOfferInstallOlder
          : l.installerOfferInstall;
      final child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (preparing) ...[
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: primary ? t.onAccent : t.textSecondary,
              ),
            ),
            const SizedBox(width: KdTokens.s8),
          ],
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
        ],
      );
      final onPressed = preparing ? null : () => unawaited(_install());
      return primary
          ? FilledButton(
              key: const ValueKey('installer-offer-install'),
              focusNode: _primary,
              autofocus: true,
              style: FilledButton.styleFrom(
                // Still the accent while it waits: it is working, not unavailable.
                disabledBackgroundColor: t.accent.withValues(alpha: 0.75),
                disabledForegroundColor: t.onAccent,
              ),
              onPressed: onPressed,
              child: child,
            )
          : OutlinedButton(
              key: const ValueKey('installer-offer-install-older'),
              style: OutlinedButton.styleFrom(disabledForegroundColor: t.textSecondary),
              onPressed: onPressed,
              child: child,
            );
    }

    final dismiss = older
        ? FilledButton(
            key: const ValueKey('installer-offer-keep'),
            focusNode: _primary,
            autofocus: true,
            onPressed: preparing ? null : () => Navigator.of(context).pop(),
            child: Text(l.installerOfferKeep),
          )
        : TextButton(
            key: const ValueKey('installer-offer-later'),
            onPressed: preparing ? null : () => Navigator.of(context).pop(),
            child: Text(l.installerOfferLater),
          );

    return Actions(
      // Esc answers "later" / "keep", but not while the hand-off is being
      // prepared. A dialog route only closes on Esc when a click outside closes
      // it too, which this one must not, so it is done here.
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) => preparing ? null : Navigator.of(context).pop(),
        ),
      },
      child: KdDialog(
        title: title,
        icon: older ? Icons.history_rounded : Icons.system_update_alt_rounded,
        tone: older ? KdTone.warning : KdTone.accent,
        maxWidth: 480,
        actions: [
          // Wraps in a narrow window instead of overflowing.
          Expanded(
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: KdTokens.s8,
              runSpacing: KdTokens.s8,
              children: older
                  ? [installButton(primary: false), dismiss]
                  : [dismiss, installButton(primary: true)],
            ),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (older) ...[
              Text(
                l.installerOfferOlderLead(offer.version, offer.installedVersion),
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s12),
            ],
            _VersionCard(
              installed: offer.installedVersion,
              version: offer.version,
              older: older,
            ),
            const SizedBox(height: KdTokens.s16),
            if (older) ...[
              _OlderNote(text: l.installerOfferOlderNote),
              const SizedBox(height: KdTokens.s12),
            ],
            _Step(icon: Icons.shield_outlined, text: l.installerOfferStepAdmin),
            _Step(
              icon: Icons.power_settings_new_rounded,
              text: l.installerOfferStepClose(Brand.productName),
            ),
            _Step(icon: Icons.restart_alt_rounded, text: l.installerOfferStepReopen),
            if (offer.fileName.isNotEmpty) ...[
              const SizedBox(height: KdTokens.s12),
              Text(
                l.installerOfferFile(offer.fileName),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
            AnimatedSize(
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              alignment: Alignment.topCenter,
              child: switch (_phase) {
                _Phase.busy => _Notice(
                  key: const ValueKey('installer-offer-busy'),
                  tone: KdTone.warning,
                  title: l.installerOfferBusyTitle,
                  message: l.installerOfferBusyBody(Brand.productName),
                ),
                _Phase.failed => _Notice(
                  key: const ValueKey('installer-offer-failed'),
                  tone: KdTone.danger,
                  title: l.installerOfferFailedTitle,
                  message: _detail.isEmpty
                      ? l.installerOfferFailedBody
                      : '${l.installerOfferFailedBody}\n$_detail',
                ),
                _ => const SizedBox(width: double.infinity),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Installed version, an arrow, and the version that would replace it.
class _VersionCard extends StatelessWidget {
  const _VersionCard({required this.installed, required this.version, required this.older});

  final String installed;
  final String version;
  final bool older;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: older
          ? l.installerOfferVersionsOlder(installed, version)
          : l.installerOfferVersionsNewer(installed, version),
      child: Container(
        key: const ValueKey('installer-offer-versions'),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s16),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          border: Border.all(color: t.outline),
        ),
        child: Row(
          children: [
            Expanded(
              child: _Version(
                label: l.installerOfferInstalledLabel,
                version: installed,
                color: t.textSecondary,
              ),
            ),
            Icon(Icons.arrow_forward_rounded, size: 20, color: t.textTertiary),
            Expanded(
              child: _Version(
                label: older ? l.installerOfferThisInstallerLabel : l.installerOfferNewLabel,
                version: version,
                color: older ? t.warning : t.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Version extends StatelessWidget {
  const _Version({required this.label, required this.version, required this.color});

  final String label;
  final String version;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Column(
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium!.copyWith(color: t.textTertiary),
        ),
        const SizedBox(height: KdTokens.s4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            version,
            maxLines: 1,
            style: monoStyle(context, size: 22, weight: FontWeight.w600, color: color),
          ),
        ),
      ],
    );
  }
}

/// One thing that happens when the install starts.
class _Step extends StatelessWidget {
  const _Step({required this.icon, required this.text});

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
            child: ExcludeSemantics(child: Icon(icon, size: 16, color: t.textTertiary)),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// What to expect from going back to an older version.
class _OlderNote extends StatelessWidget {
  const _OlderNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.all(KdTokens.s12),
      decoration: BoxDecoration(
        color: t.warningSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.warning.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: Icon(Icons.info_outline_rounded, size: 18, color: t.warning)),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// The answer to the last press of Install, read out when it appears.
class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.tone, required this.title, required this.message});

  final KdTone tone;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: KdTokens.s16),
    child: Semantics(
      liveRegion: true,
      container: true,
      child: KdBanner(tone: tone, title: title, message: message),
    ),
  );
}
