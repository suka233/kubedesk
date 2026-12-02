import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../home/home_styles.dart';

/// A small caption above a value, as the request windows list who is asking.
class HostRequestField extends StatelessWidget {
  const HostRequestField({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: Theme.of(
            context,
          ).textTheme.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
        ),
        const SizedBox(height: 4),
        child,
      ],
    );
  }
}

/// A value in the monospaced face, selectable.
class HostRequestMono extends StatelessWidget {
  const HostRequestMono(this.value, {super.key});

  final String value;

  @override
  Widget build(BuildContext context) => SelectableText(
    value,
    style: monoStyle(context, size: 14.5, weight: FontWeight.w500),
  );
}

/// The fingerprint in two rows of groups, easy to compare by eye.
class HostRequestFingerprint extends StatelessWidget {
  const HostRequestFingerprint(this.fingerprint, {super.key});

  final String fingerprint;

  @override
  Widget build(BuildContext context) {
    final groups = fingerprint.split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
    final half = (groups.length / 2).ceil();
    final rows = [groups.take(half).join('  '), groups.skip(half).join('  ')];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final row in rows)
          if (row.isNotEmpty)
            SelectableText(
              row,
              style: monoStyle(context, size: 13, weight: FontWeight.w400, letterSpacing: 0.4),
            ),
      ],
    );
  }
}
