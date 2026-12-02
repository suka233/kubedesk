import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The word tables of the collaboration, voice and host voice screens.
const _tables = [
  'collaboration',
  'voice',
  'voice_group',
  'host_voice_group',
  'follow',
  'power_recheck',
  'host_agent',
];

void main() {
  group('the Chinese words of collaboration and voice', () {
    for (final table in _tables) {
      test('have no typed middle dot: $table', () {
        final words =
            jsonDecode(File('lib/l10n/src/$table.json').readAsStringSync()) as Map<String, dynamic>;
        final typed = [
          for (final entry in words.entries)
            if (entry.value is Map && (entry.value as Map)['zh'] is String)
              if (((entry.value as Map)['zh'] as String).contains('·')) entry.key,
        ];
        // A pause in a Chinese sentence is a comma; a drawn dot stands where one is wanted.
        expect(typed, isEmpty);
      });
    }
  });
}
