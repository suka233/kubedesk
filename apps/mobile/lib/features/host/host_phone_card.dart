import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../scan/qr_code_view.dart';
import '../settings/settings_widgets.dart';

/// "This phone": device ID, one-time password and the connection QR code.
class HostPhoneCard extends StatefulWidget {
  const HostPhoneCard({super.key});

  @override
  State<HostPhoneCard> createState() => _HostPhoneCardState();
}

enum _QrState { loading, ready, failed }

class _HostPhoneCardState extends State<HostPhoneCard> {
  bool _showOtp = false;
  String _otp = '';
  String? _qr;
  _QrState _qrState = _QrState.loading;
  bool _otpBusy = false;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void initState() {
    super.initState();
    _otp = _client.oneTimePassword;
    unawaited(_loadQr());
  }

  Future<void> _loadQr() async {
    setState(() => _qrState = _QrState.loading);
    try {
      final payload = await _client.createConnectQr();
      if (!mounted) return;
      setState(() {
        _qr = payload;
        _qrState = _QrState.ready;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _qrState = _QrState.failed);
    }
  }

  Future<void> _refreshOtp() async {
    if (_otpBusy) return;
    setState(() => _otpBusy = true);
    final otp = await _client.refreshOneTimePassword();
    if (!mounted) return;
    setState(() {
      _otp = otp;
      _otpBusy = false;
    });
    // The code carries the password, so it has to be made again.
    await _loadQr();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final id = _client.localDevice.id;
    return KdCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s16,
              KdTokens.s16,
              KdTokens.s8,
            ),
            child: Semantics(header: true, child: Text(l.hostPhoneTitle, style: text.titleMedium)),
          ),
          _ValueRow(
            label: l.hostPhoneId,
            value: id ?? l.hostPhoneIdMissing,
            muted: id == null,
            mono: id != null,
            actions: [
              if (id != null)
                TouchCopyButton(
                  key: const ValueKey('host-copy-id'),
                  text: () => id,
                  tooltip: l.actionCopy,
                  copiedTooltip: l.actionCopied,
                ),
            ],
          ),
          Divider(color: t.outline),
          _ValueRow(
            label: l.hostPhoneOtp,
            value: _showOtp ? _otp : '•' * _otp.length,
            mono: true,
            actions: [
              IconButton(
                key: const ValueKey('host-otp-toggle'),
                tooltip: _showOtp ? l.actionHide : l.actionShow,
                onPressed: () => setState(() => _showOtp = !_showOtp),
                icon: Icon(_showOtp ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              ),
              IconButton(
                key: const ValueKey('host-otp-refresh'),
                tooltip: l.actionRefresh,
                onPressed: _otpBusy ? null : _refreshOtp,
                icon: const Icon(Icons.refresh_rounded),
              ),
              TouchCopyButton(
                key: const ValueKey('host-copy-otp'),
                text: () => _otp,
                tooltip: l.actionCopy,
                copiedTooltip: l.actionCopied,
              ),
            ],
          ),
          Divider(color: t.outline),
          Padding(
            padding: const EdgeInsets.all(KdTokens.s16),
            child: _QrSection(
              payload: _qr,
              state: _qrState,
              onRefresh: _loadQr,
            ),
          ),
        ],
      ),
    );
  }
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.label,
    required this.value,
    required this.actions,
    this.muted = false,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool muted;
  final bool mono;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 60),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s4, KdTokens.s4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: (mono ? codeTextStyle(context).copyWith(fontSize: 17) : text.bodyLarge!)
                        .copyWith(color: muted ? t.textTertiary : t.textPrimary),
                  ),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

class _QrSection extends StatelessWidget {
  const _QrSection({required this.payload, required this.state, required this.onRefresh});

  final String? payload;
  final _QrState state;
  final VoidCallback onRefresh;

  static const double _size = 220;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final Widget code = switch (state) {
      _QrState.ready when payload != null => QrCodeView(
        key: const ValueKey('host-qr'),
        data: payload!,
        size: _size,
        semanticsLabel: l.hostQrSemantics,
      ),
      _QrState.failed => SizedBox(
        key: const ValueKey('host-qr-error'),
        width: _size,
        height: _size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.dangerSoft,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(KdTokens.s16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.qr_code_2_rounded, size: 36, color: t.danger),
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.hostQrError,
                    textAlign: TextAlign.center,
                    style: text.titleSmall!.copyWith(color: t.danger),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      _ => SizedBox(
        key: const ValueKey('host-qr-loading'),
        width: _size,
        height: _size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(height: KdTokens.s12),
                Text(l.hostQrLoading, style: text.bodySmall!.copyWith(color: t.textSecondary)),
              ],
            ),
          ),
        ),
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text(l.hostQrTitle, style: text.titleSmall)),
        const SizedBox(height: KdTokens.s4),
        Text(l.hostQrBody, style: text.bodySmall!.copyWith(color: t.textSecondary)),
        const SizedBox(height: KdTokens.s16),
        Center(child: code),
        const SizedBox(height: KdTokens.s12),
        Center(
          child: TextButton.icon(
            key: const ValueKey('host-qr-refresh'),
            onPressed: state == _QrState.loading ? null : onRefresh,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(state == _QrState.failed ? l.actionRetry : l.hostQrRefresh),
          ),
        ),
      ],
    );
  }
}
