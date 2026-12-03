import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../collaboration/participant_style.dart';

/// One line that says who has the matching: a small round picture in the colour
/// of the participant, and [text] with their [name] drawn in that colour too.
/// Text that does not contain the name is drawn as it is.
class MatchOccupantLine extends StatelessWidget {
  const MatchOccupantLine({
    super.key,
    required this.person,
    required this.name,
    required this.text,
    required this.style,
  });

  final CollaborationParticipant person;

  /// What the participant is called, as it is in [text].
  final String name;

  /// The whole line, for example "Mia is using it".
  final String text;

  /// The look of the line; the name is bolder and has the colour.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final colors = ParticipantStyle.of(context, person);
    final at = name.isEmpty ? -1 : text.indexOf(name);
    final spans = at < 0
        ? [TextSpan(text: text)]
        : [
            if (at > 0) TextSpan(text: text.substring(0, at)),
            TextSpan(
              text: name,
              style: TextStyle(color: colors.fill, fontWeight: FontWeight.w600),
            ),
            if (at + name.length < text.length) TextSpan(text: text.substring(at + name.length)),
          ];
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 14,
            height: 14,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: colors.fill),
            child: Text(
              participantInitial(person.displayName),
              style: TextStyle(
                fontSize: 9,
                height: 1,
                fontWeight: FontWeight.w700,
                color: colors.onFill,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text.rich(
              TextSpan(children: spans),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}
