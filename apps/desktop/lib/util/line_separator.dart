import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// What stands between the parts of a line of facts, such as "LAN · 12 ms · 30 fps".
///
/// English types a middle dot between two spaces. In Chinese the typed dot sits against
/// the word before it in the fonts that carry the Chinese glyphs, so a small round dot
/// is drawn instead, with the same room on both sides.
InlineSpan factSeparator(BuildContext context) {
  if (Localizations.localeOf(context).languageCode != 'zh') return const TextSpan(text: '  ·  ');
  return WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7),
      child: Container(
        key: const ValueKey('fact-dot'),
        width: 4,
        height: 4,
        decoration: BoxDecoration(shape: BoxShape.circle, color: context.kd.textTertiary),
      ),
    ),
  );
}

/// [parts] with [factSeparator] between each two of them.
List<InlineSpan> joinFacts(BuildContext context, List<InlineSpan> parts) => [
  for (var i = 0; i < parts.length; i++) ...[if (i > 0) factSeparator(context), parts[i]],
];
