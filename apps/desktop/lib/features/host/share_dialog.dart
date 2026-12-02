import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../account/sign_in_dialog.dart';
import '../home/home_styles.dart';
import '../settings/settings_widgets.dart';
import 'host_format.dart';

/// Opens the dialog that creates a one-time guest link.
Future<void> showGuestShareDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => const GuestShareDialog(),
);

/// What the guest may do, grouped the way people think about it. Viewing is
/// always part of a guest link.
enum _Access {
  input(Icons.mouse_outlined, {SessionPermission.input}),
  clipboard(Icons.content_paste_rounded, {
    SessionPermission.clipboardRead,
    SessionPermission.clipboardWrite,
  }),
  files(Icons.folder_open_rounded, {SessionPermission.fileRead, SessionPermission.fileWrite}),
  audio(Icons.volume_up_outlined, {SessionPermission.audio}),
  chat(Icons.chat_bubble_outline_rounded, {SessionPermission.chat});

  const _Access(this.icon, this.permissions);

  final IconData icon;
  final Set<SessionPermission> permissions;

  String label(AppLocalizations l) => switch (this) {
    _Access.input => l.permissionInput,
    _Access.clipboard => l.permissionClipboard,
    _Access.files => l.permissionFile,
    _Access.audio => l.permissionAudio,
    _Access.chat => l.sessionPermChat,
  };
}

/// Valid-for choices; the core accepts at most one hour.
const _lifetimes = [Duration(minutes: 5), Duration(minutes: 15), Duration(hours: 1)];

enum _Stage { form, creating, result }

/// Form, progress and result of creating a guest link.
class GuestShareDialog extends StatefulWidget {
  const GuestShareDialog({super.key, this.now = DateTime.now});

  /// Clock for the expiry countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<GuestShareDialog> createState() => _GuestShareDialogState();
}

class _GuestShareDialogState extends State<GuestShareDialog> {
  final Set<_Access> _access = {_Access.chat};
  Duration _lifetime = _lifetimes.first;
  _Stage _stage = _Stage.form;
  GuestShare? _share;
  KdError? _error;
  Timer? _tick;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// Creates the link. Without a signed-in account the sign-in dialog opens at
  /// once ([promptSignIn]) and a successful sign-in creates the link right away.
  Future<void> _create({bool promptSignIn = true}) async {
    final client = _client;
    if (client is! ClientAssistance || _stage == _Stage.creating) return;
    setState(() {
      _stage = _Stage.creating;
      _error = null;
    });
    try {
      final share = await (client as ClientAssistance).createGuestShare(
        permissions: {SessionPermission.view, for (final a in _access) ...a.permissions},
        ttl: _lifetime,
      );
      if (!mounted) return;
      setState(() {
        _share = share;
        _stage = _Stage.result;
      });
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {});
        if (!widget.now().isBefore(share.expiresAt)) _tick?.cancel();
      });
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _stage = _Stage.form;
      });
      if (e.code == KdErrorCode.notSignedIn && promptSignIn) await _signInAndCreate();
    }
  }

  /// Asks the user to sign in; on success tries once more, without asking
  /// again if the account is still missing.
  Future<void> _signInAndCreate() async {
    final signedIn = await showSignInDialog(context);
    if (signedIn && mounted) await _create(promptSignIn: false);
  }

  void _another() {
    _tick?.cancel();
    setState(() {
      _share = null;
      _stage = _Stage.form;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final result = _stage == _Stage.result && _share != null;
    final busy = _stage == _Stage.creating;
    return KdDialog(
      title: l.hostShareTitle,
      icon: Icons.person_add_alt_1_outlined,
      maxWidth: 520,
      actions: result
          ? [
              TextButton(onPressed: _another, child: Text(l.hostShareAnother)),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l.actionDone),
              ),
            ]
          : [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                onPressed: busy ? null : _create,
                child: busy
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Text(l.hostShareCreating),
                        ],
                      )
                    : Text(l.hostShareCreate),
              ),
            ],
      child: result ? _Result(share: _share!, now: widget.now) : _form(context),
    );
  }

  Widget _form(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) ...[
          if (error.code == KdErrorCode.notSignedIn)
            KdBanner(
              tone: KdTone.warning,
              title: l.hostShareSignInTitle,
              message: l.hostShareSignInBody,
              actions: [
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(64, KdTokens.compactControlHeight),
                  ),
                  onPressed: () => unawaited(_signInAndCreate()),
                  child: Text(l.hostShareSignInAction),
                ),
              ],
            )
          else
            KdBanner(
              tone: KdTone.danger,
              title: l.hostShareFailedTitle,
              message: l.hostShareFailedBody,
            ),
          const SizedBox(height: KdTokens.s16),
        ],
        Text(l.hostShareIntro, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.hostShareAccess.toUpperCase()),
        Wrap(
          spacing: KdTokens.s8,
          runSpacing: KdTokens.s8,
          children: [
            PermissionToggleChip(
              icon: Icons.visibility_outlined,
              label: l.permissionView,
              selected: true,
              locked: true,
              lockedTooltip: l.hostPermissionLocked,
              onChanged: (_) {},
            ),
            for (final a in _Access.values)
              PermissionToggleChip(
                icon: a.icon,
                label: a.label(l),
                selected: _access.contains(a),
                onChanged: (on) => setState(() => on ? _access.add(a) : _access.remove(a)),
              ),
          ],
        ),
        const SizedBox(height: KdTokens.s20),
        KdSectionHeader(l.hostShareValidity.toUpperCase()),
        Align(
          alignment: Alignment.centerLeft,
          child: KdSegmented<Duration>(
            value: _lifetime,
            onChanged: (v) => setState(() => _lifetime = v),
            options: [
              KdSegment(_lifetimes[0], l.hostShareFiveMinutes),
              KdSegment(_lifetimes[1], l.hostShareFifteenMinutes),
              KdSegment(_lifetimes[2], l.hostShareOneHour),
            ],
          ),
        ),
        const SizedBox(height: KdTokens.s8),
      ],
    );
  }
}

class _Result extends StatelessWidget {
  const _Result({required this.share, required this.now});

  final GuestShare share;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final left = share.expiresAt.difference(now());
    final expired = left <= Duration.zero;
    final qr = Opacity(
      opacity: expired ? 0.3 : 1,
      child: KdQrCode(data: share.url, size: 168, semanticsLabel: l.hostShareQrLabel),
    );
    final link = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(l.hostShareLink.toUpperCase()),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            border: Border.all(color: t.outline),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SelectableText(
                  share.url,
                  maxLines: 4,
                  style: monoStyle(context, size: 12, weight: FontWeight.w400),
                ),
              ),
              KdCopyButton(
                text: () => share.url,
                tooltip: l.hostShareCopyLink,
                copiedTooltip: l.actionCopied,
              ),
            ],
          ),
        ),
        const SizedBox(height: KdTokens.s12),
        if (expired)
          Align(
            alignment: Alignment.centerLeft,
            child: KdStatusPill(label: l.hostShareExpired, tone: KdTone.danger),
          )
        else
          Row(
            children: [
              Icon(Icons.timer_outlined, size: 16, color: t.textTertiary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '${l.hostShareExpiresAt(formatClock(share.expiresAt))} · '
                  '${l.hostShareRemaining(formatElapsed(left))}',
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ),
            ],
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, c) => c.maxWidth >= 440
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    qr,
                    const SizedBox(width: KdTokens.s16),
                    Expanded(child: link),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(child: qr),
                    const SizedBox(height: KdTokens.s16),
                    link,
                  ],
                ),
        ),
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.hostShareGrants.toUpperCase()),
        Wrap(
          spacing: KdTokens.s8,
          runSpacing: KdTokens.s8,
          children: [
            for (final p in sessionTogglePermissions)
              if (share.permissions.contains(p))
                _GrantChip(icon: sessionPermissionIcon(p), label: sessionPermissionLabel(l, p)),
          ],
        ),
        const SizedBox(height: KdTokens.s16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.info_outline_rounded, size: 16, color: t.textTertiary),
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                l.hostShareOnce,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ),
          ],
        ),
        const SizedBox(height: KdTokens.s8),
      ],
    );
  }
}

class _GrantChip extends StatelessWidget {
  const _GrantChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: t.accent),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelMedium!.copyWith(color: t.textPrimary),
          ),
        ],
      ),
    );
  }
}
