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
import 'settings_write.dart';

/// Row summary of a proxy: "Off", or the kind and address.
String proxySummary(AppLocalizations l, ProxySettings p) {
  if (p.kind == ProxyKind.none) return l.settingsProxyOff;
  return '${_kindName(l, p.kind)} · ${p.host}:${p.port}';
}

String _kindName(AppLocalizations l, ProxyKind kind) => switch (kind) {
  ProxyKind.none => l.settingsProxyKindNone,
  ProxyKind.socks5 => l.settingsProxyKindSocks,
  ProxyKind.http => l.settingsProxyKindHttp,
};

/// Per-field problems of a proxy form, as the user should read them.
class ProxyFieldErrors {
  const ProxyFieldErrors({this.host, this.port, this.user});

  final String? host;
  final String? port;
  final String? user;

  bool get any => host != null || port != null || user != null;
}

/// Whether the shared proxy rules ([proxyUrl]) refuse [settings].
bool _refused(ProxySettings settings) {
  try {
    proxyUrl(settings);
    return false;
  } on KdError {
    return true;
  }
}

/// Checks the form before anything is sent so each problem is shown on the
/// field that has it. The rules are those of [proxyUrl], which judges the
/// whole form; each field is tried with the others known to be good, so this
/// holds no rules of its own beyond "the address is required". The core still
/// checks again when the settings are saved.
ProxyFieldErrors validateProxy(AppLocalizations l, ProxySettings p) {
  if (p.kind == ProxyKind.none) return const ProxyFieldErrors();
  const goodHost = 'proxy.example.com';
  const goodPort = 1080;
  String? host;
  String? port;
  String? user;
  final hostText = p.host.trim();
  if (hostText.isEmpty) {
    host = l.settingsProxyHostRequired;
  } else if (_refused(ProxySettings(kind: p.kind, host: hostText, port: goodPort))) {
    host = l.settingsProxyHostInvalid;
  }
  if (_refused(ProxySettings(kind: p.kind, host: goodHost, port: p.port))) {
    port = l.settingsProxyPortInvalid;
  }
  final login = ProxySettings(
    kind: p.kind,
    host: goodHost,
    port: goodPort,
    username: p.username,
    password: p.password,
  );
  if (_refused(login)) user = l.settingsProxyLoginInvalid;
  return ProxyFieldErrors(host: host, port: port, user: user);
}

/// Row that shows the proxy in use and opens the editor.
class ProxyRow extends StatelessWidget {
  const ProxyRow({super.key, required this.proxy});

  final ProxySettings proxy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdNavRow(
      key: const ValueKey('settings-proxy'),
      icon: Icons.alt_route_rounded,
      title: l.settingsProxyTitle,
      trailing: SettingsValueChevron(proxySummary(l, proxy), maxWidth: 150),
      onTap: () => unawaited(showProxySheet(context, proxy)),
    );
  }
}

Future<void> showProxySheet(BuildContext context, ProxySettings current) async {
  // Opening the editor already asks for the PIN, so nobody types a password
  // that cannot be saved.
  if (!await ensureUnlocked(context) || !context.mounted) return;
  final saved = await showKdSheet<_ProxyResult>(
    context,
    title: context.l10n.settingsProxyTitle,
    builder: (_) => _ProxyForm(current: current),
  );
  if (saved == null || !context.mounted) return;
  final l = context.l10n;
  showKdToast(
    context,
    saved == _ProxyResult.savedNoRoute ? l.settingsProxySavedNetwork : l.settingsProxySaved,
  );
}

enum _ProxyResult { saved, savedNoRoute }

class _ProxyForm extends StatefulWidget {
  const _ProxyForm({required this.current});

  final ProxySettings current;

  @override
  State<_ProxyForm> createState() => _ProxyFormState();
}

class _ProxyFormState extends State<_ProxyForm> {
  late ProxyKind _kind = widget.current.kind;
  late final TextEditingController _host = TextEditingController(text: widget.current.host);
  late final TextEditingController _port = TextEditingController(
    text: widget.current.port == 0 ? '' : '${widget.current.port}',
  );
  late final TextEditingController _user = TextEditingController(text: widget.current.username);
  late final TextEditingController _password = TextEditingController(
    text: widget.current.password,
  );
  bool _showPassword = false;
  bool _busy = false;
  bool _submitted = false;
  String? _failure;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  ProxySettings get _draft => ProxySettings(
    kind: _kind,
    host: _kind == ProxyKind.none ? '' : _host.text.trim(),
    port: _kind == ProxyKind.none ? 0 : int.tryParse(_port.text.trim()) ?? 0,
    username: _kind == ProxyKind.none ? '' : _user.text,
    password: _kind == ProxyKind.none ? '' : _password.text,
  );

  void _edited() => setState(() => _failure = null);

  Future<void> _save() async {
    final l = context.l10n;
    setState(() => _submitted = true);
    if (validateProxy(l, _draft).any || _busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    final draft = _draft;
    try {
      final saved = await writeSettings(context, (s) => s.copyWith(proxy: draft));
      if (!mounted) return;
      if (saved) {
        Navigator.of(context).pop(_ProxyResult.saved);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.network) {
        // The new proxy is stored; only the first contact through it failed.
        await SettingsController.instance.load();
        if (mounted) Navigator.of(context).pop(_ProxyResult.savedNoRoute);
        return;
      }
      setState(() {
        _busy = false;
        _failure = e.code == KdErrorCode.invalidArgument
            ? l.settingsProxyInvalidArg
            : settingsErrorText(l, e);
      });
    }
  }

  Widget _field({
    required Key key,
    required TextEditingController controller,
    required String label,
    String? error,
    TextInputType? type,
    List<TextInputFormatter>? formatters,
    TextInputAction action = TextInputAction.next,
    Widget? suffix,
    bool obscure = false,
    ValueChanged<String>? onSubmitted,
  }) => TextField(
    key: key,
    controller: controller,
    enabled: !_busy,
    keyboardType: type,
    textInputAction: action,
    inputFormatters: formatters,
    autocorrect: false,
    enableSuggestions: false,
    obscureText: obscure,
    onChanged: (_) => _edited(),
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      labelText: label,
      errorText: error,
      errorMaxLines: 4,
      suffixIcon: suffix,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final errors = _submitted ? validateProxy(l, _draft) : const ProxyFieldErrors();
    final on = _kind != ProxyKind.none;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsChoice<ProxyKind>(
            key: const ValueKey('proxy-kind'),
            semanticLabel: l.settingsProxyTitle,
            value: _kind,
            onChanged: _busy
                ? (_) {}
                : (v) => setState(() {
                    _kind = v;
                    _failure = null;
                  }),
            options: [
              SettingsChoiceOption(ProxyKind.none, l.settingsProxyKindNone),
              SettingsChoiceOption(ProxyKind.socks5, l.settingsProxyKindSocks),
              SettingsChoiceOption(ProxyKind.http, l.settingsProxyKindHttp),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          Text(l.settingsProxyNote, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          if (on) ...[
            const SizedBox(height: KdTokens.s16),
            _field(
              key: const ValueKey('proxy-host'),
              controller: _host,
              label: l.settingsProxyHost,
              error: errors.host,
              type: TextInputType.url,
            ),
            const SizedBox(height: KdTokens.s12),
            _field(
              key: const ValueKey('proxy-port'),
              controller: _port,
              label: l.settingsProxyPort,
              error: errors.port,
              type: TextInputType.number,
              formatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(5),
              ],
            ),
            const SizedBox(height: KdTokens.s12),
            _field(
              key: const ValueKey('proxy-user'),
              controller: _user,
              label: l.settingsProxyUser,
              error: errors.user,
            ),
            const SizedBox(height: KdTokens.s12),
            _field(
              key: const ValueKey('proxy-password'),
              controller: _password,
              label: l.settingsProxyPassword,
              obscure: !_showPassword,
              action: TextInputAction.done,
              onSubmitted: (_) => unawaited(_save()),
              suffix: IconButton(
                tooltip: _showPassword ? l.actionHide : l.actionShow,
                onPressed: () => setState(() => _showPassword = !_showPassword),
                icon: Icon(
                  _showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                ),
              ),
            ),
          ],
          if (_failure != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(
              _failure!,
              key: const ValueKey('proxy-failure'),
              style: text.bodyMedium!.copyWith(color: t.danger),
            ),
          ],
          const SizedBox(height: KdTokens.s20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(l.actionCancel),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('proxy-save'),
                  onPressed: _busy ? null : () => unawaited(_save()),
                  child: _busy
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.4),
                        )
                      : Text(l.actionSave),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
