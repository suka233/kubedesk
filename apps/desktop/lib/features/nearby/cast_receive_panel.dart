import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../windowing/workspace.dart';
import '../home/home_styles.dart' show Reveal;
import 'cast_hub.dart';

/// The receiving half of the cast card: the switch, the code and QR code to show to somebody
/// standing beside the screen, the switch for trusted devices, and the cast that is showing now.
class CastReceivePanel extends StatefulWidget {
  const CastReceivePanel({super.key, required this.hub, this.codeBesideQr = false});

  final CastHub hub;

  /// The code and its QR code sit side by side where the panel is wide enough for it. The page
  /// knows the width; the panel is laid out by its intrinsic height and cannot ask.
  final bool codeBesideQr;

  @override
  State<CastReceivePanel> createState() => _CastReceivePanelState();
}

class _CastReceivePanelState extends State<CastReceivePanel> {
  bool _switching = false;
  bool _remoteSession = false;

  CastApi get _cast => widget.hub.cast;

  Future<void> _setReceiving(bool on) async {
    if (_switching) return;
    setState(() {
      _switching = true;
      _remoteSession = false;
    });
    try {
      await _cast.setReceiving(on);
    } on Object catch (error, stack) {
      if (error is KdError && error.code == KdErrorCode.remoteSession) {
        if (mounted) setState(() => _remoteSession = true);
        return;
      }
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'nearby',
          context: ErrorDescription('while switching cast receiving'),
          silent: true,
        ),
      );
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: widget.hub,
      builder: (context, _) {
        final state = widget.hub.receiver;
        final incoming = state.current;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: KdTokens.s12),
              child: Semantics(
                header: true,
                child: Text(l.castReceiveHeading, style: text.titleSmall),
              ),
            ),
            if (incoming != null) ...[
              CastReceivingNow(incoming: incoming),
              const SizedBox(height: KdTokens.s12),
            ],
            _SwitchTile(
              key: const ValueKey('cast-receive-tile'),
              switchKey: const ValueKey('cast-receive-switch'),
              title: l.castReceiveTitle,
              body: l.castReceiveBody,
              value: state.receiving,
              onChanged: _switching ? null : (on) => unawaited(_setReceiving(on)),
            ),
            // Opens to its real height while it moves: the page measures its columns.
            Reveal(
              show: state.receiving,
              child: Padding(
                padding: const EdgeInsets.only(top: KdTokens.s12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (state.code != null)
                      CastCodeCard(
                        code: state.code!,
                        qrPayload: state.qrPayload,
                        qrBeside: widget.codeBesideQr,
                      ),
                    const SizedBox(height: KdTokens.s12),
                    _SwitchTile(
                      key: const ValueKey('cast-trusted-tile'),
                      switchKey: const ValueKey('cast-trusted-switch'),
                      title: l.castTrustedTitle,
                      body: l.castTrustedBody,
                      value: state.trustedDirect,
                      onChanged: (on) => unawaited(_cast.setTrustedDirect(on)),
                    ),
                  ],
                ),
              ),
            ),
            Reveal(
              show: !state.receiving,
              child: Padding(
                padding: const EdgeInsets.only(top: KdTokens.s12),
                child: Row(
                  key: const ValueKey('cast-receive-off-note'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Icons.visibility_off_outlined, size: 15, color: t.textTertiary),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(
                        _remoteSession ? l.secondSupportRemoteSessionTitle : l.castReceiveOffNote,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A bordered line with a title, a sentence under it and a switch; the whole line is the
/// switch's hit area.
class _SwitchTile extends StatelessWidget {
  const _SwitchTile({
    super.key,
    required this.switchKey,
    required this.title,
    required this.body,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final String body;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Material(
        color: value ? t.accentSoft : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          side: BorderSide(color: value ? t.accent.withValues(alpha: 0.45) : t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged!(!value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(body, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s16),
                Switch(key: switchKey, value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The cast code, large, with its QR code. A new code fades in and says so for a moment, so
/// that somebody who reads the old one aloud sees it changed.
class CastCodeCard extends StatefulWidget {
  const CastCodeCard({super.key, required this.code, this.qrPayload, this.qrBeside = false});

  final String code;
  final String? qrPayload;

  /// The QR code is beside the code, not under it.
  final bool qrBeside;

  @override
  State<CastCodeCard> createState() => _CastCodeCardState();
}

class _CastCodeCardState extends State<CastCodeCard> {
  Timer? _fresh;
  bool _changed = false;

  @override
  void didUpdateWidget(CastCodeCard old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) {
      _fresh?.cancel();
      setState(() => _changed = true);
      _fresh = Timer(const Duration(milliseconds: 2800), () {
        if (mounted) setState(() => _changed = false);
      });
    }
  }

  @override
  void dispose() {
    _fresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final qr = widget.qrPayload;
    final codeBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              l.castCodeLabel.toUpperCase(),
              style: text.labelSmall!.copyWith(color: t.accent, letterSpacing: 0.8),
            ),
            const SizedBox(width: KdTokens.s8),
            AnimatedOpacity(
              duration: KdTokens.medium,
              opacity: _changed ? 1 : 0,
              child: Container(
                key: const ValueKey('cast-code-fresh'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: t.successSoft,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  l.castCodeFresh,
                  style: text.labelSmall!.copyWith(color: t.success, fontSize: 11),
                ),
              ),
            ),
            const Spacer(),
            KdCopyButton(
              text: () => widget.code,
              tooltip: l.castCodeCopy,
              copiedTooltip: l.castCodeCopied,
            ),
          ],
        ),
        const SizedBox(height: KdTokens.s4),
        Align(
          alignment: Alignment.centerLeft,
          child: KdPairingCode(
            key: const ValueKey('cast-code'),
            code: widget.code,
            semanticsLabel: '${l.castCodeLabel}: ${widget.code.split('').join(' ')}',
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        Text(l.castCodeHow, style: text.bodySmall!.copyWith(color: t.textSecondary)),
      ],
    );
    return Container(
      key: const ValueKey('cast-code-card'),
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.outline),
      ),
      child: qr == null
          ? codeBlock
          : widget.qrBeside
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: codeBlock),
                const SizedBox(width: KdTokens.s20),
                KdQrCode(data: qr, size: 148, semanticsLabel: l.castQrLabel),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                codeBlock,
                const SizedBox(height: KdTokens.s16),
                Center(
                  child: KdQrCode(data: qr, size: 148, semanticsLabel: l.castQrLabel),
                ),
              ],
            ),
    );
  }
}

/// The cast that is showing on this computer now, with the buttons to bring its window back
/// and to stop it.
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
      padding: const EdgeInsets.fromLTRB(KdTokens.s12, 10, KdTokens.s8, 10),
      decoration: BoxDecoration(
        color: t.successSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: t.success.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.cast_connected_rounded, size: 22, color: t.success),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.castReceivingNow(incoming.fromName),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                Text(
                  [
                    incoming.sourceName,
                    if (incoming.controlAllowed) l.castReceivingControl,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          TextButton(
            key: const ValueKey('cast-receiving-show'),
            onPressed: () => Workspace.instance.showSessionTab(incoming.session),
            child: Text(l.castReceivingShow),
          ),
          OutlinedButton(
            key: const ValueKey('cast-receiving-stop'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: t.danger,
            ),
            onPressed: () => unawaited(incoming.stop().catchError((Object _) {})),
            child: Text(l.castStopReceiving),
          ),
        ],
      ),
    );
  }
}
