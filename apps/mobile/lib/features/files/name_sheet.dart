import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Asks for a file or folder name and runs [submit] with it. The sheet stays
/// open while [submit] runs, and shows its failure inline (an existing name
/// is told apart from other failures). Resolves to the accepted name, or null.
Future<String?> showNameSheet(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  required String initial,
  required bool Function(String name) exists,
  required Future<void> Function(String name) submit,
}) => showKdSheet<String>(
  context,
  title: title,
  builder: (_) => NameSheet(
    confirmLabel: confirmLabel,
    initial: initial,
    exists: exists,
    submit: submit,
  ),
);

/// Content of the name sheet.
class NameSheet extends StatefulWidget {
  const NameSheet({
    super.key,
    required this.confirmLabel,
    required this.initial,
    required this.exists,
    required this.submit,
  });

  final String confirmLabel;
  final String initial;

  /// Whether another entry already uses a name (the initial name is exempt).
  final bool Function(String name) exists;
  final Future<void> Function(String name) submit;

  @override
  State<NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<NameSheet> {
  late final TextEditingController _controller;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final dot = widget.initial.lastIndexOf('.');
    _controller = TextEditingController(text: widget.initial)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: dot > 0 ? dot : widget.initial.length,
      );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l10n = context.l10n;
    final name = _controller.text.trim();
    String? error;
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/') || name.contains(r'\')) {
      error = l10n.filesNameInvalid;
    } else if (name != widget.initial && widget.exists(name)) {
      error = l10n.filesNameExists;
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    if (name == widget.initial) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.submit(name);
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.code == KdErrorCode.exists ? l10n.filesNameExists : l10n.filesOpFailed;
      });
      return;
    }
    if (mounted) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_submit()),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(labelText: l10n.filesNameLabel, errorText: _error),
          ),
          const SizedBox(height: KdTokens.s16),
          FilledButton(
            onPressed: _busy ? null : () => unawaited(_submit()),
            child: Text(widget.confirmLabel),
          ),
          const SizedBox(height: KdTokens.s8),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(l10n.actionCancel),
          ),
        ],
      ),
    );
  }
}
