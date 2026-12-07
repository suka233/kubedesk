import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import 'fingerprint_block.dart';

/// Which view a [ServerSetupPanel] is showing.
enum ServerSetupPhase { address, verify }

/// Asks for the server address, probes it, and lets the user confirm the
/// server fingerprint before trusting it. Used by the first-run flow and by
/// the settings page.
class ServerSetupPanel extends StatefulWidget {
  const ServerSetupPanel({
    super.key,
    this.initialAddress = '',
    required this.onTrusted,
    this.onPhaseChanged,
  });

  final String initialAddress;

  /// Called with the normalised address after the user trusted the server and
  /// the address was stored in the settings.
  final void Function(String address) onTrusted;

  /// Called when the panel switches between the address and the verify view.
  final ValueChanged<ServerSetupPhase>? onPhaseChanged;

  @override
  State<ServerSetupPanel> createState() => _ServerSetupPanelState();
}

class _ServerSetupPanelState extends State<ServerSetupPanel> {
  late final TextEditingController _address = TextEditingController(text: widget.initialAddress);
  final FocusNode _addressFocus = FocusNode();

  ServerProbe? _probe;
  ClientAttempt<ServerProbe>? _probing;
  KdError? _error;
  bool _busy = false;
  bool _httpConfirmed = false;

  KubeDeskClient get _client => KubeDeskClient.instance;
  bool get _verifying => _probe != null;

  @override
  void initState() {
    super.initState();
    _address.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    final probing = _probing;
    if (probing != null) {
      unawaited(probing.cancel());
    }
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final text = _address.text.trim();
    if (text.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final probing = _client.beginProbe(text);
      _probing = probing;
      final probe = await probing.result;
      _probing = null;
      if (!mounted) return;
      setState(() {
        _probe = probe;
        _httpConfirmed = false;
        _busy = false;
      });
      widget.onPhaseChanged?.call(ServerSetupPhase.verify);
    } on KdError catch (e) {
      _probing = null;
      if (!mounted) return;
      setState(() {
        _error = e;
        _busy = false;
      });
    }
  }

  Future<void> _trust() async {
    final probe = _probe;
    if (probe == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (probe.isFirstUse) await _client.trustServer(probe.address, probe.fingerprint);
      await SettingsController.instance.update((s) => s.copyWith(serverAddress: probe.address));
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onTrusted(probe.address);
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _busy = false;
      });
    }
  }

  void _back() {
    setState(() {
      _probe = null;
      _error = null;
      _httpConfirmed = false;
    });
    widget.onPhaseChanged?.call(ServerSetupPhase.address);
  }

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: KdTokens.medium,
    curve: KdTokens.curve,
    alignment: Alignment.topCenter,
    child: AnimatedSwitcher(
      duration: KdTokens.medium,
      switchInCurve: KdTokens.curve,
      child: _verifying
          ? KeyedSubtree(key: const ValueKey('verify'), child: _buildVerify(context))
          : KeyedSubtree(key: const ValueKey('address'), child: _buildAddress(context)),
    ),
  );

  Widget _buildAddress(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final canCheck = _address.text.trim().isNotEmpty && !_busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _address,
          focusNode: _addressFocus,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => unawaited(_check()),
          decoration: InputDecoration(
            labelText: l.serverSetupAddressLabel,
            hintText: l.serverSetupAddressHint,
            helperText: l.serverSetupAddressHelp,
            helperMaxLines: 3,
            prefixIcon: Icon(Icons.dns_outlined, size: 20, color: t.textTertiary),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: KdTokens.s16),
          _ServerErrorBanner(error: _error!, onRetry: canCheck ? () => unawaited(_check()) : null),
        ],
        const SizedBox(height: KdTokens.s20),
        FilledButton(
          onPressed: canCheck ? () => unawaited(_check()) : null,
          child: _BusyLabel(
            busy: _busy,
            label: l.serverSetupCheck,
            busyLabel: l.serverSetupChecking,
          ),
        ),
        const SizedBox(height: KdTokens.s16),
        const _PrivacyNote(key: ValueKey('server-privacy-note')),
      ],
    );
  }

  Widget _buildVerify(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final t = context.kd;
    final probe = _probe!;
    final needsConfirm = probe.isHttp && probe.isFirstUse;
    final canTrust = !_busy && (!needsConfirm || _httpConfirmed);
    // A self-signed certificate is vouched for by the fingerprint alone, so the first time the
    // user has to be told to compare it.
    final selfSignedFirstUse = probe.isSelfSigned && probe.isFirstUse;
    final selfSignedTrusted = probe.isSelfSigned && !probe.isFirstUse;
    final keyMismatch = _error?.code == KdErrorCode.serverKeyMismatch;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _InfoRow(label: l.serverSetupServerName, value: probe.serverName ?? probe.address),
        const SizedBox(height: KdTokens.s8),
        _InfoRow(label: l.serverSetupAddress, value: probe.address),
        const SizedBox(height: KdTokens.s16),
        // The label wraps below the caption when the line is too narrow for both.
        Wrap(
          spacing: KdTokens.s12,
          runSpacing: KdTokens.s4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              l.serverSetupFingerprint,
              style: text.labelMedium!.copyWith(color: t.textTertiary),
            ),
            if (selfSignedTrusted)
              KdStatusPill(
                key: const ValueKey('self-signed-trusted'),
                label: l.serverSetupSelfSignedTrusted,
                dot: false,
                icon: Icons.fingerprint,
              ),
          ],
        ),
        const SizedBox(height: KdTokens.s8),
        FingerprintBlock(
          fingerprint: probe.fingerprint,
          trailing: KdCopyButton(
            text: () => probe.fingerprint,
            tooltip: l.serverSetupCopyFingerprint,
            copiedTooltip: l.actionCopied,
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        if (selfSignedFirstUse)
          KdBanner(
            key: const ValueKey('self-signed-notice'),
            tone: KdTone.accent,
            icon: Icons.fingerprint,
            title: l.serverSetupSelfSignedTitle,
            message: l.serverSetupSelfSignedBody,
          )
        else
          Text(l.serverSetupVerifyBody, style: text.bodySmall!.copyWith(color: t.textSecondary)),
        if (probe.isHttp) ...[
          const SizedBox(height: KdTokens.s16),
          KdBanner(
            tone: KdTone.warning,
            title: l.serverSetupHttpTitle,
            message: l.serverSetupHttpBody,
          ),
          if (needsConfirm) ...[
            const SizedBox(height: KdTokens.s4),
            CheckboxListTile(
              key: const ValueKey('http-confirm'),
              value: _httpConfirmed,
              onChanged: _busy ? null : (v) => setState(() => _httpConfirmed = v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              horizontalTitleGap: 8,
              title: Text(l.serverSetupHttpConfirm, style: text.bodyMedium),
            ),
          ],
        ],
        if (!probe.isFirstUse) ...[
          const SizedBox(height: KdTokens.s16),
          KdBanner(
            tone: KdTone.success,
            title: l.serverSetupAlreadyTrusted,
            icon: Icons.verified_user_outlined,
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: KdTokens.s16),
          _ServerErrorBanner(error: _error!, onRetry: null),
        ],
        const SizedBox(height: KdTokens.s20),
        FilledButton(
          onPressed: canTrust && !keyMismatch ? () => unawaited(_trust()) : null,
          child: _BusyLabel(
            busy: _busy,
            label: probe.isFirstUse ? l.serverSetupTrust : l.serverSetupContinue,
            busyLabel: l.serverSetupSaving,
          ),
        ),
        const SizedBox(height: KdTokens.s4),
        TextButton.icon(
          onPressed: _busy ? null : _back,
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: Text(l.serverSetupBack),
        ),
      ],
    );
  }
}

/// What the default server sees, and where to read more. The address can be
/// selected and copied (there is no link to a browser on the phone yet).
class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.privacy_tip_outlined, size: 14, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.serverSetupPrivacy, style: style),
              const SizedBox(height: KdTokens.s4),
              SelectableText(l.privacyNoticeAt(l.privacyPageUrl), style: style),
            ],
          ),
        ),
      ],
    );
  }
}

class _BusyLabel extends StatelessWidget {
  const _BusyLabel({required this.busy, required this.label, required this.busyLabel});

  final bool busy;
  final String label;
  final String busyLabel;

  @override
  Widget build(BuildContext context) {
    if (!busy) return Text(label);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: context.kd.onAccent),
        ),
        const SizedBox(width: KdTokens.s8),
        Flexible(child: Text(busyLabel, overflow: TextOverflow.ellipsis)),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(
          width: 84,
          child: Text(label, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
          ),
        ),
      ],
    );
  }
}

/// Error box for a failed probe or trust step.
class _ServerErrorBanner extends StatelessWidget {
  const _ServerErrorBanner({required this.error, required this.onRetry});

  final KdError error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    switch (error.code) {
      case KdErrorCode.network:
        return KdBanner(
          tone: KdTone.danger,
          icon: Icons.cloud_off_rounded,
          title: l.serverSetupErrorNetworkTitle,
          message: l.serverSetupErrorNetworkBody,
          actions: [
            if (onRetry != null) OutlinedButton(onPressed: onRetry, child: Text(l.actionRetry)),
          ],
        );
      case KdErrorCode.serverKeyMismatch:
        return KdBanner(
          tone: KdTone.danger,
          icon: Icons.gpp_bad_outlined,
          title: l.serverSetupErrorKeyTitle,
          message: l.serverSetupErrorKeyBody,
        );
      default:
        return KdBanner(
          tone: KdTone.danger,
          title: l.serverSetupErrorGenericTitle,
          message: l.serverSetupErrorGenericBody(error.code),
          actions: [
            if (onRetry != null) OutlinedButton(onPressed: onRetry, child: Text(l.actionRetry)),
          ],
        );
    }
  }
}
