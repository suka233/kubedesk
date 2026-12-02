import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// Longest device name the core accepts, in UTF-8 bytes.
const int kMaxDeviceNameBytes = 128;

/// Whether [name] is a name the core will take: 1 to 128 bytes of printable text.
bool isValidDeviceName(String name) {
  final label = name.trim();
  return label.isNotEmpty &&
      utf8.encode(label).length <= kMaxDeviceNameBytes &&
      !label.runes.any((ch) => ch < 32 || (ch >= 127 && ch < 160));
}

/// Opens the rename dialog. Returns true when the name was changed. The device
/// ID is never editable here.
Future<bool> showDeviceNameDialog(BuildContext context) async {
  if (!await ensureUnlocked(context) || !context.mounted) return false;
  final saved = await showDialog<bool>(context: context, builder: (_) => const _NameDialog());
  if (saved == true && context.mounted) {
    showKdToast(context, context.l10n.settingsDeviceNameSaved);
  }
  return saved == true;
}

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _name = TextEditingController(
    text: KubeDeskClient.instance.localDevice.name,
  );
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !isValidDeviceName(_name.text)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final client = KubeDeskClient.instance;
    try {
      final done = await runUnlocked(
        context,
        () => client.connectTargets.setDeviceName(_name.text),
      );
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.code == KdErrorCode.invalidArgument
            ? context.l10n.settingsDeviceNameInvalid
            : settingsErrorText(context.l10n, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final valid = isValidDeviceName(_name.text);
    return KdDialog(
      title: l.settingsDeviceNameTitle,
      icon: Icons.badge_outlined,
      maxWidth: 440,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('device-name-save'),
          onPressed: valid && !_busy ? () => unawaited(_save()) : null,
          child: Text(l.actionSave),
        ),
      ],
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
            key: const ValueKey('device-name-field'),
            controller: _name,
            autofocus: true,
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.settingsDeviceNameLabel,
              errorText:
                  _error ?? (_name.text.isNotEmpty && !valid ? l.settingsDeviceNameInvalid : null),
              errorMaxLines: 2,
            ),
          ),
        ],
      ),
    );
  }
}

/// The "Device name" row of the server section.
class DeviceNameTile extends StatefulWidget {
  const DeviceNameTile({super.key});

  @override
  State<DeviceNameTile> createState() => _DeviceNameTileState();
}

class _DeviceNameTileState extends State<DeviceNameTile> {
  Future<void> _rename() async {
    final saved = await showDeviceNameDialog(context);
    if (saved && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final name = KubeDeskClient.instance.localDevice.name;
    return SettingTile(
      title: l.settingsDeviceNameTitle,
      hint: l.settingsDeviceNameRowHint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ProtectedMark(),
          const SizedBox(width: KdTokens.s8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              name,
              key: const ValueKey('settings-device-name'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          OutlinedButton(
            key: const ValueKey('settings-device-name-edit'),
            style: OutlinedButton.styleFrom(foregroundColor: t.textPrimary),
            onPressed: () => unawaited(_rename()),
            child: Text(l.settingsDeviceNameEdit),
          ),
        ],
      ),
    );
  }
}
