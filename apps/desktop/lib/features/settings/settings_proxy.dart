import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// What is wrong with a proxy form, so the message can sit under the right field.
enum ProxyProblem { host, port, login }

/// Whether the shared proxy rules ([proxyUrl]) refuse [settings].
bool _refused(ProxySettings settings) {
  try {
    proxyUrl(settings);
    return false;
  } on KdError {
    return true;
  }
}

/// Every problem of [settings], so the form can mark all the wrong fields at
/// once. The rules are those of [proxyUrl], which judges the whole form and says
/// no more than "invalid"; each field is tried with the others known to be good,
/// so nothing is copied here. The core still checks again when it saves.
Set<ProxyProblem> proxyProblems(ProxySettings settings) {
  if (settings.kind == ProxyKind.none) return const {};
  const goodHost = 'proxy.example.com';
  const goodPort = 1080;
  return {
    if (_refused(ProxySettings(kind: settings.kind, host: settings.host, port: goodPort)))
      ProxyProblem.host,
    if (_refused(ProxySettings(kind: settings.kind, host: goodHost, port: settings.port)))
      ProxyProblem.port,
    if (_refused(
      ProxySettings(
        kind: settings.kind,
        host: goodHost,
        port: goodPort,
        username: settings.username,
        password: settings.password,
      ),
    ))
      ProxyProblem.login,
  };
}

/// The first problem of [settings], or null when it is valid.
ProxyProblem? proxyProblem(ProxySettings settings) => proxyProblems(settings).firstOrNull;

/// The "Network proxy" row of the server section: a summary and an edit button.
class ProxyTile extends StatelessWidget {
  const ProxyTile({super.key, required this.proxy});

  final ProxySettings proxy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final on = proxy.kind != ProxyKind.none;
    final summary = !on
        ? l.settingsProxyOff
        : '${proxy.kind == ProxyKind.socks5 ? 'SOCKS5' : 'HTTP'} · ${proxy.host}:${proxy.port}';
    return SettingTile(
      title: l.settingsProxyTitle,
      hint: on ? l.settingsProxyOnHint : l.settingsProxyHint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ProtectedMark(),
          const SizedBox(width: KdTokens.s8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: KdStatusPill(
              key: const ValueKey('settings-proxy-summary'),
              label: summary,
              tone: on ? KdTone.accent : KdTone.neutral,
              dot: false,
              icon: on ? Icons.alt_route_rounded : null,
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          OutlinedButton(
            key: const ValueKey('settings-proxy-edit'),
            style: OutlinedButton.styleFrom(foregroundColor: t.textPrimary),
            onPressed: () => unawaited(showProxyDialog(context)),
            child: Text(l.settingsProxyEdit),
          ),
        ],
      ),
    );
  }
}

/// Opens the proxy editor once the settings are unlocked.
Future<void> showProxyDialog(BuildContext context) async {
  if (!await ensureUnlocked(context) || !context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => const _ProxyDialog());
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog();

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late ProxyKind _kind;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _user;
  late final TextEditingController _password;
  bool _obscure = true;
  bool _busy = false;
  bool _submitted = false;
  bool _savedButUnreachable = false;
  String? _generalError;

  @override
  void initState() {
    super.initState();
    final p = SettingsController.instance.value.proxy;
    _kind = p.kind;
    _host = TextEditingController(text: p.host);
    _port = TextEditingController(text: p.port == 0 ? '' : '${p.port}');
    _user = TextEditingController(text: p.username);
    _password = TextEditingController(text: p.password);
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  ProxySettings get _draft => _kind == ProxyKind.none
      ? const ProxySettings()
      : ProxySettings(
          kind: _kind,
          host: _host.text.trim(),
          port: int.tryParse(_port.text.trim()) ?? 0,
          username: _user.text,
          password: _password.text,
        );

  Set<ProxyProblem> get _problems => _submitted ? proxyProblems(_draft) : const {};

  void _edited() => setState(() {
    _generalError = null;
    _savedButUnreachable = false;
  });

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _submitted = true;
      _generalError = null;
      _savedButUnreachable = false;
    });
    final draft = _draft;
    if (proxyProblems(draft).isNotEmpty) return;
    setState(() => _busy = true);
    final l = context.l10n;
    try {
      final done = await runUnlocked(
        context,
        () => SettingsController.instance.update((s) => s.copyWith(proxy: draft)),
      );
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop();
        showKdToast(
          context,
          draft.kind == ProxyKind.none ? l.settingsProxySavedOff : l.settingsProxySaved,
        );
        return;
      }
      setState(() => _busy = false);
    } on KdError catch (error) {
      // A network failure after the change was stored: the proxy is saved, the
      // server just cannot be reached through it yet.
      if (error.code == KdErrorCode.network) {
        await SettingsController.instance.load();
        if (mounted) {
          setState(() {
            _busy = false;
            _savedButUnreachable = true;
          });
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _generalError = settingsErrorText(l, error);
      });
    }
  }

  String? _hostError(AppLocalizations l) =>
      _problems.contains(ProxyProblem.host) ? l.settingsProxyErrHost : null;
  String? _portError(AppLocalizations l) =>
      _problems.contains(ProxyProblem.port) ? l.settingsProxyErrPort : null;
  String? _loginError(AppLocalizations l) =>
      _problems.contains(ProxyProblem.login) ? l.settingsProxyErrLogin : null;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final on = _kind != ProxyKind.none;
    return KdDialog(
      title: l.settingsProxyTitle,
      icon: Icons.alt_route_rounded,
      maxWidth: 480,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(_savedButUnreachable ? l.actionDone : l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('settings-proxy-save'),
          onPressed: _busy ? null : () => unawaited(_save()),
          child: _busy
              ? SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                )
              : Text(l.actionSave),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          KdSegmented<ProxyKind>(
            key: const ValueKey('settings-proxy-kind'),
            expand: true,
            value: _kind,
            onChanged: (k) => setState(() {
              _kind = k;
              _generalError = null;
              _savedButUnreachable = false;
            }),
            options: [
              KdSegment(ProxyKind.none, l.settingsProxyKindNone),
              const KdSegment(ProxyKind.socks5, 'SOCKS5'),
              const KdSegment(ProxyKind.http, 'HTTP'),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          Text(
            l.settingsProxyRelayNote,
            style: text.bodySmall!.copyWith(color: t.textSecondary),
          ),
          if (on) ...[
            const SizedBox(height: KdTokens.s16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('settings-proxy-host'),
                    controller: _host,
                    autofocus: true,
                    enabled: !_busy,
                    enableSuggestions: false,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    onChanged: (_) => _edited(),
                    decoration: InputDecoration(
                      labelText: l.settingsProxyHost,
                      hintText: 'proxy.example.com',
                      errorText: _hostError(l),
                    ),
                  ),
                ),
                const SizedBox(width: KdTokens.s12),
                SizedBox(
                  width: 104,
                  child: TextField(
                    key: const ValueKey('settings-proxy-port'),
                    controller: _port,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(5),
                    ],
                    textInputAction: TextInputAction.next,
                    onChanged: (_) => _edited(),
                    decoration: InputDecoration(
                      labelText: l.settingsProxyPort,
                      hintText: _kind == ProxyKind.socks5 ? '1080' : '8080',
                      errorText: _portError(l),
                      errorMaxLines: 3,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: KdTokens.s12),
            TextField(
              key: const ValueKey('settings-proxy-user'),
              controller: _user,
              enabled: !_busy,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              onChanged: (_) => _edited(),
              decoration: InputDecoration(
                labelText: l.settingsProxyUser,
                helperText: l.settingsProxyOptional,
                errorText: _loginError(l),
                errorMaxLines: 4,
              ),
            ),
            const SizedBox(height: KdTokens.s12),
            TextField(
              key: const ValueKey('settings-proxy-password'),
              controller: _password,
              enabled: !_busy,
              obscureText: _obscure,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onChanged: (_) => _edited(),
              onSubmitted: (_) => unawaited(_save()),
              decoration: InputDecoration(
                labelText: l.settingsProxyPassword,
                helperText: l.settingsProxyOptional,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _obscure ? l.actionShow : l.actionHide,
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                ),
              ),
            ),
          ],
          if (_savedButUnreachable) ...[
            const SizedBox(height: KdTokens.s16),
            KdBanner(
              key: const ValueKey('settings-proxy-saved-unreachable'),
              tone: KdTone.warning,
              title: l.settingsProxySavedUnreachableTitle,
              message: l.settingsProxySavedUnreachableBody,
            ),
          ] else if (_generalError != null) ...[
            const SizedBox(height: KdTokens.s16),
            KdBanner(
              key: const ValueKey('settings-proxy-error'),
              tone: KdTone.danger,
              title: _generalError!,
            ),
          ],
        ],
      ),
    );
  }
}
