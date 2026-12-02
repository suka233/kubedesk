import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_security_section.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Longest idle time the core accepts, in minutes (one day).
const int kMaxIdleMinutes = 1440;

/// Edits the idle disconnect time. Saves through the host-security access, so
/// the settings lock applies.
Future<void> showIdleSheet(BuildContext context, HostSecuritySettings current) async {
  await showKdSheet<bool>(
    context,
    title: context.l10n.settingsIdleTitle,
    builder: (_) => _IdleForm(current: current),
  );
}

class _IdleForm extends StatefulWidget {
  const _IdleForm({required this.current});

  final HostSecuritySettings current;

  @override
  State<_IdleForm> createState() => _IdleFormState();
}

class _IdleFormState extends State<_IdleForm> {
  late final TextEditingController _minutes = TextEditingController(
    text: '${widget.current.idleDisconnectMinutes}',
  );
  bool _busy = false;
  String? _error;

  static const _presets = [0, 15, 30, 60];

  @override
  void initState() {
    super.initState();
    _minutes.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  int? get _value {
    final n = int.tryParse(_minutes.text);
    return n != null && n >= 0 && n <= kMaxIdleMinutes ? n : null;
  }

  Future<void> _save() async {
    final value = _value;
    final access = settingsLockAccess;
    if (value == null || _busy || access == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = widget.current.copyWith(idleDisconnectMinutes: value);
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
          _error = settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final value = _value;
    final server = widget.current.serverIdleDisconnectMinutes;
    final effective = effectiveIdleMinutes(
      widget.current.copyWith(idleDisconnectMinutes: value ?? 0),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.settingsIdleHint, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s16),
          TextField(
            key: const ValueKey('idle-minutes'),
            controller: _minutes,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4),
            ],
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.settingsIdleField,
              errorText: _minutes.text.isNotEmpty && value == null ? l.settingsIdleInvalid : _error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          Wrap(
            spacing: KdTokens.s8,
            runSpacing: KdTokens.s8,
            children: [
              for (final m in _presets)
                ChoiceChip(
                  key: ValueKey('idle-preset-$m'),
                  label: Text(idleLabel(l, m)),
                  selected: value == m,
                  onSelected: _busy ? null : (_) => _minutes.text = '$m',
                ),
            ],
          ),
          if (server > 0) ...[
            const SizedBox(height: KdTokens.s16),
            Container(
              key: const ValueKey('idle-policy'),
              padding: const EdgeInsets.all(KdTokens.s12),
              decoration: BoxDecoration(
                color: t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.settingsIdleServer(idleLabel(l, server)),
                    style: text.bodyMedium!.copyWith(color: t.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l.settingsIdleEffective(idleLabel(l, effective)),
                    style: text.bodyMedium!.copyWith(
                      color: t.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l.settingsIdleEffectiveNote,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ),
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
                  key: const ValueKey('idle-save'),
                  onPressed: value != null && !_busy ? () => unawaited(_save()) : null,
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
