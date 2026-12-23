import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every event that a session handles is passed on to it', () {
    String source(String file) => File('lib/src/native/$file').readAsStringSync();
    Set<String> kinds(Iterable<String> cases) => {
      for (final text in cases)
        for (final kind in RegExp("'([a-z_]+)'").allMatches(text)) kind[1]!,
    };
    // The cases of the outer switch, up to the colon that ends their list.
    final handler = source('native_session.dart').split('void handleEvent(')[1].split('\n  }\n')[0];
    final handled = kinds(
      RegExp(r'^      case ([^:]+):', multiLine: true).allMatches(handler).map((m) => m[1]!),
    );
    final routed = kinds([
      source(
        'native_client.dart',
      ).split('final session = _sessions[event.sessionId];')[0].split("case 'health'")[1],
      "'health'",
    ]);
    expect(handled, containsAll(['forward', 'closed', 'collaboration_signal']));
    expect(handled.difference(routed), isEmpty);
  });
}
