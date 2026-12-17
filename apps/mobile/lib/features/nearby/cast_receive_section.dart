import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/screen_awake.dart';
import 'cast_tracker.dart';
import 'cast_view_page.dart';

/// The receiving half of the cast card: the switch, the code and QR code to show to somebody
/// standing beside the phone, the switch for trusted devices, and the cast that is showing now.
class CastReceiveSection extends StatefulWidget {
  const CastReceiveSection({super.key, required this.tracker});

  final CastTracker tracker;

  @override
  State<CastReceiveSection> createState() => _CastReceiveSectionState();
}

class _CastReceiveSectionState extends State<CastReceiveSection> {
  bool _switching = false;

  /// This section holds the screen awake while receiving is on: the code is there for somebody
  /// to read or scan, and a screen that goes dark in the middle of it spoils that.
  bool _awake = false;

  CastApi get _cast => widget.tracker.cast;

  @override
  void initState() {
    super.initState();
    widget.tracker.addListener(_syncAwake);
    _syncAwake();
  }

  @override
  void dispose() {
    widget.tracker.removeListener(_syncAwake);
    if (_awake) unawaited(ScreenAwake.release());
    super.dispose();
  }

  void _syncAwake() {
    final receiving = widget.tracker.receiver.receiving;
    if (receiving == _awake) return;
    _awake = receiving;
    unawaited(receiving ? ScreenAwake.hold() : ScreenAwake.release());
  }

  Future<void> _setReceiving(bool on) async {
    if (_switching) return;
    setState(() => _switching = true);
    try {
      await _cast.setReceiving(on);
    } on Object {
      // The state stream shows what it came to.
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: widget.tracker,
      builder: (context, _) {
        final state = widget.tracker.receiver;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            KdSectionHeader(l.castReceiveSectionTitle.toUpperCase()),
            KdListGroup(
              children: [
                MergeSemantics(
                  child: InkWell(
                    onTap: _switching ? null : () => unawaited(_setReceiving(!state.receiving)),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 72),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s16,
                          vertical: KdTokens.s12,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l.castReceiveTitle,
                                    style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: t.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    l.castReceiveBody,
                                    style: Theme.of(context).textTheme.bodySmall!.copyWith(
                                      color: t.textTertiary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: KdTokens.s12),
                            Switch(
                              key: const ValueKey('cast-receive-switch'),
                              value: state.receiving,
                              onChanged: _switching ? null : (on) => unawaited(_setReceiving(on)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            AnimatedSize(
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              alignment: Alignment.topCenter,
              child: state.receiving
                  ? Padding(
                      padding: const EdgeInsets.only(top: KdTokens.s12),
                      child: _ReceivingDetails(tracker: widget.tracker, state: state),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: KdTokens.s8),
                      child: Text(
                        l.castReceiveOffNote,
                        key: const ValueKey('cast-receive-off-note'),
                        style: Theme.of(context).textTheme.bodySmall!.copyWith(
                          color: t.textTertiary,
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _ReceivingDetails extends StatelessWidget {
  const _ReceivingDetails({required this.tracker, required this.state});

  final CastTracker tracker;
  final CastReceiverState state;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final code = state.code;
    final qr = state.qrPayload;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (code != null) _CodePanel(code: code, qr: qr),
        const SizedBox(height: KdTokens.s12),
        KdListGroup(
          children: [
            MergeSemantics(
              child: InkWell(
                onTap: () => unawaited(tracker.cast.setTrustedDirect(!state.trustedDirect)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s16,
                    vertical: KdTokens.s12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.castTrustedTitle,
                              style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                                fontWeight: FontWeight.w600,
                                color: context.kd.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l.castTrustedBody,
                              style: Theme.of(context).textTheme.bodySmall!.copyWith(
                                color: context.kd.textTertiary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      Switch(
                        key: const ValueKey('cast-trusted-switch'),
                        value: state.trustedDirect,
                        onChanged: (on) => unawaited(tracker.cast.setTrustedDirect(on)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The cast that is showing on this phone now, with the buttons to bring its picture back and to
/// stop it.
class CastReceivingNow extends StatelessWidget {
  const CastReceivingNow({super.key, required this.incoming});

  final IncomingCast incoming;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      key: const ValueKey('cast-receiving-now'),
      padding: const EdgeInsets.all(KdTokens.s12),
      decoration: BoxDecoration(
        color: t.successSoft,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.success.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.cast_connected_rounded, color: t.success),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.castReceivingNow(incoming.fromName),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge!.copyWith(
                          fontWeight: FontWeight.w600,
                          color: t.textPrimary,
                        ),
                      ),
                      Text(
                        incoming.controlAllowed
                            ? '${incoming.sourceName} · ${l.castViewerCanControlShort}'
                            : incoming.sourceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('cast-receiving-stop'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: () => unawaited(incoming.stop().catchError((Object _) {})),
                  child: Text(l.castStopReceiving),
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('cast-receiving-show'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: () => CastViewer.show(Navigator.of(context), incoming),
                  child: Text(l.castReceivingShow),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The code to read out and the QR code to scan, for somebody standing beside the phone.
/// Wide enough, they sit side by side; a new code fades in with a note that it changed.
class _CodePanel extends StatefulWidget {
  const _CodePanel({required this.code, required this.qr});

  final String code;
  final String? qr;

  @override
  State<_CodePanel> createState() => _CodePanelState();
}

class _CodePanelState extends State<_CodePanel> {
  bool _fresh = false;
  Timer? _timer;

  @override
  void didUpdateWidget(_CodePanel old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) {
      _timer?.cancel();
      setState(() => _fresh = true);
      _timer = Timer(const Duration(milliseconds: 2800), () {
        if (mounted) setState(() => _fresh = false);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final code = Container(
      key: const ValueKey('cast-code-panel'),
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s8, KdTokens.s16),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: _fresh ? t.accent : t.outline, width: _fresh ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        l.castCodeLabel.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.labelMedium!.copyWith(
                          color: t.textTertiary,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    AnimatedOpacity(
                      duration: KdTokens.medium,
                      opacity: _fresh ? 1 : 0,
                      child: Padding(
                        padding: const EdgeInsets.only(left: KdTokens.s8),
                        child: KdStatusPill(
                          key: const ValueKey('cast-code-fresh'),
                          label: l.castCodeFresh,
                          tone: KdTone.accent,
                          dot: false,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _CopyCodeButton(code: widget.code),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: KdTokens.s8),
            child: KdPairingCode(code: widget.code, fontSize: 60),
          ),
        ],
      ),
    );
    final qr = widget.qr;
    return LayoutBuilder(
      builder: (context, constraints) {
        final sideBySide = constraints.maxWidth >= 460 && qr != null;
        final qrSize = sideBySide
            ? 200.0
            : (constraints.maxWidth - 2 * KdTokens.s32).clamp(160.0, 240.0);
        final qrBlock = qr == null
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  KdQrCode(
                    key: const ValueKey('cast-qr'),
                    data: qr,
                    size: qrSize,
                    semanticsLabel: l.castQrLabel,
                  ),
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.castScan,
                    style: text.labelMedium!.copyWith(color: t.textTertiary),
                  ),
                ],
              );
        final how = Text(
          l.castCodeHow,
          style: text.bodySmall!.copyWith(color: t.textSecondary),
        );
        if (sideBySide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: code),
                  const SizedBox(width: KdTokens.s16),
                  ?qrBlock,
                ],
              ),
              const SizedBox(height: KdTokens.s12),
              how,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            code,
            if (qrBlock != null) ...[const SizedBox(height: KdTokens.s16), Center(child: qrBlock)],
            const SizedBox(height: KdTokens.s12),
            how,
          ],
        );
      },
    );
  }
}

/// Copies the code, and for a moment shows a check mark in its place.
class _CopyCodeButton extends StatefulWidget {
  const _CopyCodeButton({required this.code});

  final String code;

  @override
  State<_CopyCodeButton> createState() => _CopyCodeButtonState();
}

class _CopyCodeButtonState extends State<_CopyCodeButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdIconButton(
      key: const ValueKey('cast-copy-code'),
      icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
      tooltip: _copied ? l.castCodeCopied : l.castCodeCopy,
      tone: _copied ? KdTone.success : KdTone.neutral,
      size: kdMinTouchTarget,
      iconSize: 20,
      onPressed: () => unawaited(_copy()),
    );
  }
}
