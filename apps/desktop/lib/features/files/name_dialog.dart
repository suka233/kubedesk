import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Asks for a file or folder name. Pops with the trimmed name, or null.
class NameDialog extends StatefulWidget {
  const NameDialog({
    super.key,
    required this.title,
    required this.confirmLabel,
    required this.initial,
    required this.exists,
    this.icon = Icons.drive_file_rename_outline_rounded,
  });

  final String title;
  final String confirmLabel;
  final String initial;
  final IconData icon;

  /// Whether another entry already uses a name (the initial name is exempt).
  final bool Function(String name) exists;

  @override
  State<NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<NameDialog> {
  late final TextEditingController _controller;
  String? _error;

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

  void _submit() {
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
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return KdDialog(
      title: widget.title,
      icon: widget.icon,
      maxWidth: 420,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
      child: TextField(
        controller: _controller,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          labelText: l10n.filesNameLabel,
          errorText: _error,
        ),
      ),
    );
  }
}
