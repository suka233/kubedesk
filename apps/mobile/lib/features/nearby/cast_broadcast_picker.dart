import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// The system button that starts the screen broadcast of an iPhone or iPad. The system draws it
/// and handles the tap, so it is only there on iOS. Anywhere else, and in tests, a button of the
/// same size stands in for it, so that the step looks the same and nothing is missing from it.
class CastBroadcastPicker extends StatelessWidget {
  const CastBroadcastPicker({super.key});

  /// The name of the native view that holds the system's picker.
  static const String viewType = 'com.usekube.kubedesk/broadcast_picker';

  /// Draws the stand-in even on iOS (tests of the step cannot create a native view).
  @visibleForTesting
  static bool standIn = false;

  /// Side of the button.
  static const double size = 56;

  @override
  Widget build(BuildContext context) {
    final system = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && !standIn;
    return SizedBox.square(
      dimension: size,
      child: system ? const UiKitView(viewType: viewType) : const _StandIn(),
    );
  }
}

class _StandIn extends StatelessWidget {
  const _StandIn();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      key: const ValueKey('cast-broadcast-picker'),
      button: true,
      label: context.l10n.castBroadcastPickerSemantics,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.accentSoft,
          shape: BoxShape.circle,
          border: Border.all(color: t.accent.withValues(alpha: 0.5), width: 1.5),
        ),
        child: Center(
          child: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: t.accent, width: 2.5),
            ),
            child: Center(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
