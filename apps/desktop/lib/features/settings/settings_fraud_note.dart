import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// A short scam reminder inside a settings page or dialog, never a pop-up of its own.
class FraudNote extends StatelessWidget {
  const FraudNote({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => KdBanner(
    tone: KdTone.warning,
    title: context.l10n.settingsFraudNoteTitle,
    message: message,
  );
}
