import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';

/// Longest alias that can be typed.
const int kAliasMaxLength = 64;

/// Content of the sheet that sets or clears the local alias of a recent
/// connection. Pops with the new alias (empty when it was removed), or null
/// when the sheet was dismissed.
class RecentAliasSheet extends StatefulWidget {
  const RecentAliasSheet({super.key, required this.recent});

  final RecentConnection recent;

  @override
  State<RecentAliasSheet> createState() => _RecentAliasSheetState();
}

class _RecentAliasSheetState extends State<RecentAliasSheet> {
  late final TextEditingController _alias = TextEditingController(text: widget.recent.alias);
  bool _busy = false;
  bool _failed = false;

  String get _text => _alias.text.trim();
  bool get _hadAlias => widget.recent.alias.trim().isNotEmpty;
  bool get _changed => _text != widget.recent.alias.trim();

  @override
  void initState() {
    super.initState();
    _alias.addListener(() => setState(() => _failed = false));
  }

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_changed) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await KubeDeskClient.instance.connectTargets.setRecentAlias(widget.recent.peerId, _text);
      if (mounted) Navigator.of(context).pop(_text);
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final recent = widget.recent;
    final removing = _text.isEmpty && _hadAlias;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('alias-field'),
            controller: _alias,
            enabled: !_busy,
            autofocus: true,
            autocorrect: false,
            maxLength: kAliasMaxLength,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.targetsAliasLabel,
              hintText: l.targetsAliasHint,
              helperText: l.targetsAliasHelper(nameOrId(recent.name, recent.peerId)),
              helperMaxLines: 3,
              errorText: _failed ? l.targetsAliasFailed : null,
              prefixIcon: const Icon(Icons.label_outline_rounded),
            ),
          ),
          const SizedBox(height: KdTokens.s16),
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
                  key: const ValueKey('alias-save'),
                  style: removing
                      ? FilledButton.styleFrom(
                          backgroundColor: context.kd.danger,
                          foregroundColor: context.kd.isDark
                              ? const Color(0xFF2A0A12)
                              : Colors.white,
                        )
                      : null,
                  onPressed: _busy || !_changed ? null : () => unawaited(_save()),
                  child: _busy
                      ? SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: context.kd.textTertiary,
                          ),
                        )
                      : Text(removing ? l.targetsAliasRemove : l.actionSave),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
