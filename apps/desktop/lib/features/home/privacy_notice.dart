import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../onboarding/privacy_note.dart';
import 'home_styles.dart';

/// A calm, one-time notice at the top of the home page for builds that ship a
/// default server, while the app uses it: what passes through the project's
/// public server, and where to change that. It stays until the person closes
/// it, and never comes back after that. Shows nothing for an own server.
class PrivacyNotice extends StatefulWidget {
  const PrivacyNotice({super.key, required this.gap});

  /// Space kept below the notice while it is shown.
  final double gap;

  @override
  State<PrivacyNotice> createState() => _PrivacyNoticeState();
}

class _PrivacyNoticeState extends State<PrivacyNotice> {
  bool _closed = false;

  /// Closes the notice at once; if the choice cannot be saved it shows again
  /// at the next start.
  Future<void> _dismiss() async {
    setState(() => _closed = true);
    try {
      await SettingsController.instance.update((s) => s.copyWith(privacyNoticeDismissed: true));
    } on Object {
      // Nothing to repair: the notice is shown once more.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: SettingsController.instance,
      builder: (context, _) {
        final show =
            !_closed &&
            !SettingsController.instance.value.privacyNoticeDismissed &&
            KubeDeskClient.instance.usingDefaultServer;
        return Reveal(
          show: show,
          child: Padding(
            padding: EdgeInsets.only(bottom: widget.gap),
            child: KdBanner(
              key: const ValueKey('home-privacy-notice'),
              tone: KdTone.neutral,
              icon: Icons.privacy_tip_outlined,
              title: l.privacyNoticeTitle,
              message: l.privacyNoticeBody,
              actions: [
                OutlinedButton(
                  key: const ValueKey('home-privacy-dismiss'),
                  onPressed: () => unawaited(_dismiss()),
                  child: Text(l.privacyNoticeDismiss),
                ),
                TextButton(
                  key: const ValueKey('home-privacy-link'),
                  onPressed: () => unawaited(openPrivacyPage(context)),
                  child: Text(l.privacyLinkLabel),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
