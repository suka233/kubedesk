import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Most entries the core keeps.
const int kMaxAllowlistEntries = 256;

/// Whether [value] is an IPv4 or IPv6 address, or such an address with a prefix
/// length (CIDR).
bool isValidNetwork(String value) {
  try {
    final parts = value.split('/');
    if (parts.length > 2) return false;
    final v6 = parts[0].contains(':');
    if (v6) {
      Uri.parseIPv6Address(parts[0]);
    } else {
      Uri.parseIPv4Address(parts[0]);
    }
    final max = v6 ? 128 : 32;
    if (parts.length == 1) return true;
    final prefix = int.tryParse(parts[1]);
    return prefix != null && prefix >= 0 && prefix <= max;
  } on FormatException {
    return false;
  }
}

/// Edits the IP allowlist. Nothing is stored until Save, because a wrong list
/// can lock out the people who need to connect.
Future<void> showAllowlistSheet(BuildContext context, HostSecuritySettings current) async {
  await showKdSheet<bool>(
    context,
    title: context.l10n.settingsAllowTitle,
    builder: (_) => _AllowlistForm(current: current),
  );
}

class _AllowlistForm extends StatefulWidget {
  const _AllowlistForm({required this.current});

  final HostSecuritySettings current;

  @override
  State<_AllowlistForm> createState() => _AllowlistFormState();
}

class _AllowlistFormState extends State<_AllowlistForm> {
  late final List<String> _entries = [...widget.current.ipAllowlist];
  final TextEditingController _field = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _busy = false;
  String? _fieldError;
  String? _saveError;

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _changed {
    final old = widget.current.ipAllowlist;
    if (old.length != _entries.length) return true;
    for (var i = 0; i < old.length; i++) {
      if (old[i] != _entries[i]) return true;
    }
    return false;
  }

  void _add() {
    final l = context.l10n;
    final value = _field.text.trim();
    if (value.isEmpty) return;
    String? error;
    if (!isValidNetwork(value)) {
      error = l.settingsAllowInvalid;
    } else if (_entries.contains(value)) {
      error = l.settingsAllowDuplicate;
    } else if (_entries.length >= kMaxAllowlistEntries) {
      error = l.settingsAllowFull;
    }
    setState(() {
      _fieldError = error;
      _saveError = null;
      if (error == null) {
        _entries.add(value);
        _field.clear();
      }
    });
    _focus.requestFocus();
  }

  Future<void> _save() async {
    final access = settingsLockAccess;
    if (_busy || access == null) return;
    // A typed but not yet added entry is kept rather than silently dropped.
    if (_field.text.trim().isNotEmpty) _add();
    if (_fieldError != null) return;
    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      final next = widget.current.copyWith(ipAllowlist: List.unmodifiable(_entries));
      final done = await runUnlocked(context, () => access.setHostSecurity(next));
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = e.code == KdErrorCode.invalidArgument
              ? context.l10n.settingsAllowInvalid
              : settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          KdBanner(
            key: const ValueKey('allowlist-warning'),
            tone: KdTone.warning,
            title: l.settingsAllowWarnTitle,
            message: l.settingsAllowWarn,
          ),
          const SizedBox(height: KdTokens.s16),
          Text(l.settingsAllowHint, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('allowlist-field'),
                  controller: _field,
                  focusNode: _focus,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() => _fieldError = null),
                  onSubmitted: (_) => _add(),
                  decoration: InputDecoration(
                    labelText: l.settingsAllowField,
                    hintText: '192.0.2.0/24',
                    errorText: _fieldError,
                    errorMaxLines: 3,
                  ),
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: FilledButton.tonal(
                  key: const ValueKey('allowlist-add'),
                  style: FilledButton.styleFrom(minimumSize: const Size(72, 48)),
                  onPressed: _busy || _field.text.trim().isEmpty ? null : _add,
                  child: Text(l.settingsAllowAdd),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          if (_entries.isEmpty)
            Text(
              l.settingsAllowEmpty,
              key: const ValueKey('allowlist-empty'),
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            )
          else ...[
            Text(l.settingsAllowOnly, style: text.labelMedium!.copyWith(color: t.textTertiary)),
            const SizedBox(height: KdTokens.s8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  border: Border.all(color: t.outline),
                ),
                child: ListView.separated(
                  key: const ValueKey('allowlist-entries'),
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: _entries.length,
                  separatorBuilder: (_, _) => Divider(height: 1, color: t.outline),
                  itemBuilder: (context, i) => ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Row(
                      children: [
                        const SizedBox(width: KdTokens.s16),
                        Expanded(
                          child: Text(
                            _entries[i],
                            style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                              fontFamily: 'Menlo',
                              fontFamilyFallback: const ['Roboto Mono', 'monospace'],
                              fontSize: 14,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: l.settingsAllowRemove(_entries[i]),
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _entries.removeAt(i);
                                  _saveError = null;
                                }),
                          icon: Icon(Icons.close_rounded, color: t.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (_saveError != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(_saveError!, style: text.bodyMedium!.copyWith(color: t.danger)),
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
                  key: const ValueKey('allowlist-save'),
                  onPressed: _changed && !_busy ? () => unawaited(_save()) : null,
                  child: Text(l.actionSave),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
