import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/open_link.dart';

/// Opens the privacy page (in the app's language) in the browser, and says
/// where it is when the browser cannot be started.
Future<void> openPrivacyPage(BuildContext context) async {
  final l = context.l10n;
  final url = l.privacyPageUrl;
  final opened = await openLink(Uri.parse(url));
  if (!opened && context.mounted) showKdToast(context, l.privacyLinkFailed(url));
}

/// A quiet line with a small icon: what the app sends to servers the user may
/// not have chosen, ending in a link to the privacy page (in the app's language).
class PrivacyNote extends StatelessWidget {
  const PrivacyNote({super.key, required this.text});

  /// The sentence before the link.
  final String text;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.privacy_tip_outlined, size: 14, color: t.textTertiary),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: '$text ',
                style: style,
                children: [
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: Tooltip(
                      message: l.privacyPageUrl,
                      child: Semantics(
                        link: true,
                        child: InkWell(
                          key: const ValueKey('privacy-link'),
                          borderRadius: BorderRadius.circular(3),
                          onTap: () => unawaited(openPrivacyPage(context)),
                          child: Text(
                            l.privacyLinkLabel,
                            style: style.copyWith(
                              color: t.accent,
                              decoration: TextDecoration.underline,
                              decorationColor: t.accent,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
