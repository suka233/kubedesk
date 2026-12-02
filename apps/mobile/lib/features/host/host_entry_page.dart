import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_controllers_card.dart';
import 'host_permission_card.dart';
import 'host_phone_card.dart';

/// Checks Android host consent and controls the foreground sharing session.
class HostEntryPage extends StatefulWidget {
  const HostEntryPage({super.key});

  @override
  State<HostEntryPage> createState() => _HostEntryPageState();
}

class _HostEntryPageState extends State<HostEntryPage> {
  StreamSubscription<SystemPermissionStatus>? _sub;
  SystemPermissionStatus? _permissions;
  bool _checking = false;
  bool _busy = false;
  bool _sharingError = false;

  KubeDeskClient get _client => KubeDeskClient.instance;
  bool get _supported => _client.localDevice.platform == DevicePlatform.android;
  bool get _sharing => _client is PhoneHostClient && (_client as PhoneHostClient).isScreenSharing;

  @override
  void initState() {
    super.initState();
    if (!_supported) return;
    _sub = _client.systemPermissions.listen((p) {
      if (mounted) setState(() => _permissions = p);
    });
    unawaited(_check());
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final p = await _client.checkSystemPermissions();
      if (mounted) setState(() => _permissions = p);
    } catch (_) {
      if (mounted) setState(() => _sharingError = true);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  bool get _ready => _permissions?.allGranted ?? false;

  Future<void> _permission(SystemPermission permission) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _sharingError = false;
    });
    try {
      await _client.openSystemSettings(permission);
      await _check();
    } catch (_) {
      if (mounted) setState(() => _sharingError = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() async {
    final client = _client;
    if (client is PhoneHostClient) {
      if (_busy) return;
      setState(() {
        _busy = true;
        _sharingError = false;
      });
      try {
        await (client as PhoneHostClient).setScreenSharing(!_sharing);
        await _check();
      } catch (_) {
        if (mounted) setState(() => _sharingError = true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final l = context.l10n;
    await showKdSheet<void>(
      context,
      title: l.hostNotReadyTitle,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.hostNotReadyBody,
              style: Theme.of(sheet).textTheme.bodyMedium!.copyWith(color: sheet.kd.textSecondary),
            ),
            const SizedBox(height: KdTokens.s20),
            FilledButton(onPressed: () => Navigator.of(sheet).pop(), child: Text(l.actionOk)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (!_supported) {
      return KdPage(
        title: l.hostEntryTitle,
        body: KdEmptyState(
          icon: Icons.phone_iphone_rounded,
          title: l.hostUnsupportedTitle,
          message: l.hostUnsupportedBody,
        ),
      );
    }
    return KdPage(
      title: l.hostEntryTitle,
      bottom: _StartBar(ready: _ready || _sharing, busy: _busy, sharing: _sharing, onStart: _start),
      body: LayoutBuilder(
        builder: (context, c) {
          final side = c.maxWidth > 560 + 2 * KdTokens.s16 ? (c.maxWidth - 560) / 2 : KdTokens.s16;
          return ListView(
            padding: EdgeInsets.fromLTRB(side, KdTokens.s4, side, KdTokens.s24),
            children: [
              const _IntroCard(),
              if (_sharingError) ...[
                const SizedBox(height: KdTokens.s12),
                KdBanner(
                  tone: KdTone.danger,
                  icon: Icons.error_outline_rounded,
                  title: l.hostErrorTitle,
                  message: l.hostErrorBody,
                ),
              ],
              if (_sharing) ...[
                const SizedBox(height: KdTokens.s12),
                KdBanner(
                  tone: KdTone.accent,
                  icon: Icons.screen_share_outlined,
                  title: l.hostActiveTitle,
                  message: l.hostActiveBody,
                ),
              ],
              const HostControllersCard(),
              const SizedBox(height: KdTokens.s24),
              ..._permissionSection(context),
              KdBanner(
                tone: KdTone.accent,
                icon: Icons.privacy_tip_outlined,
                title: l.hostPrivacyTitle,
                message: l.hostPrivacyBody,
              ),
              const SizedBox(height: KdTokens.s24),
              HostPhoneCard(key: ValueKey(_client.oneTimePassword)),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _permissionSection(BuildContext context) {
    final l = context.l10n;
    final p = _permissions;
    if (p != null && !p.applicable) return const [];
    return [
      KdSectionHeader(
        l.hostStepsTitle,
        trailing: TextButton.icon(
          key: const ValueKey('host-recheck'),
          onPressed: _checking ? null : _check,
          icon: _checking
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 18),
          label: Text(_checking ? l.hostChecking : l.hostRecheck),
        ),
      ),
      HostPermissionCard(
        key: const ValueKey('host-card-screen'),
        icon: Icons.screen_share_outlined,
        title: l.hostScreenTitle,
        why: l.hostScreenWhy,
        granted: p?.screenRecording,
        onOpenSettings: () => unawaited(_permission(SystemPermission.screenRecording)),
      ),
      const SizedBox(height: KdTokens.s12),
      HostPermissionCard(
        key: const ValueKey('host-card-accessibility'),
        icon: Icons.accessibility_new_rounded,
        title: l.hostAccessibilityTitle,
        why: l.hostAccessibilityWhy,
        granted: p?.accessibility,
        onOpenSettings: () => unawaited(_permission(SystemPermission.accessibility)),
      ),
      const SizedBox(height: KdTokens.s16),
    ];
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KdStatusPill(
            label: l.hostExperimental,
            tone: KdTone.warning,
            icon: Icons.science_outlined,
          ),
          const SizedBox(height: KdTokens.s12),
          Semantics(header: true, child: Text(l.hostIntroTitle, style: text.titleLarge)),
          const SizedBox(height: KdTokens.s8),
          Text(l.hostIntroBody, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        ],
      ),
    );
  }
}

class _StartBar extends StatelessWidget {
  const _StartBar({
    required this.ready,
    required this.busy,
    required this.sharing,
    required this.onStart,
  });

  final bool ready;
  final bool busy;
  final bool sharing;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!ready)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: Text(
              l.hostStartBlocked,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall!.copyWith(color: context.kd.textTertiary),
            ),
          ),
        FilledButton.icon(
          key: const ValueKey('host-start'),
          onPressed: ready && !busy ? onStart : null,
          icon: busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(sharing ? Icons.stop_rounded : Icons.play_arrow_rounded),
          label: Text(
            busy
                ? l.hostWorking
                : sharing
                ? l.hostStop
                : l.hostStart,
          ),
        ),
      ],
    );
  }
}
