import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The word tables of the collaboration and voice screens.
const _tables = ['collab', 'voice_group', 'follow', 'cancel_request', 'power_recheck'];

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
