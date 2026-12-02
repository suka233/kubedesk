import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Whether [name] is a name the core accepts: 1 to 128 UTF-8 bytes without
/// control characters.
bool isValidDeviceName(String name) {
  final label = name.trim();
  return label.isNotEmpty &&
      utf8.encode(label).length <= 128 &&
      !label.runes.any((ch) => ch < 32 || (ch >= 127 && ch < 160));
}

/// Lets the user rename this device. True when the name was changed.
Future<bool> showDeviceNameSheet(BuildContext context) async {
  // The rename is behind the settings lock; ask before the form is shown.
  if (!await ensureUnlocked(context) || !context.mounted) return false;
  final changed = await showKdSheet<bool>(
    context,
    title: context.l10n.settingsDeviceNameSheetTitle,
    builder: (_) => const _DeviceNameForm(),
  );
  if (changed == true && context.mounted) {
    showKdToast(context, context.l10n.settingsDeviceNameSaved);
  }
  return changed == true;
}

class _DeviceNameForm extends StatefulWidget {
  const _DeviceNameForm();

  @override
  State<_DeviceNameForm> createState() => _DeviceNameFormState();
}

class _DeviceNameFormState extends State<_DeviceNameForm> {
  final TextEditingController _name = TextEditingController(
    text: KubeDeskClient.instance.localDevice.name,
  );
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
    _name.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _valid => isValidDeviceName(_name.text);

  Future<void> _save() async {
    if (!_valid || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final targets = KubeDeskClient.instance.connectTargets;
      final name = _name.text.trim();
      final done = await runUnlocked(context, () => targets.setDeviceName(name));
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
          _error = e.code == KdErrorCode.invalidArgument
              ? context.l10n.settingsDeviceNameInvalid
              : settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.settingsDeviceNameHint,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          TextField(
            key: const ValueKey('device-name'),
            controller: _name,
            autofocus: true,
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.settingsAboutDeviceName,
              errorText: _name.text.isNotEmpty && !_valid ? l.settingsDeviceNameInvalid : _error,
              errorMaxLines: 3,
            ),
          ),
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
                  key: const ValueKey('device-name-save'),
                  onPressed: _valid && !_busy ? () => unawaited(_save()) : null,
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
