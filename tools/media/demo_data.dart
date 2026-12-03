import 'dart:convert';
import 'dart:io';

// Keep the fixture export runnable before resolving the Flutter workspace.
// ignore: avoid_relative_lib_imports
import '../../flutter_packages/kd_bridge/lib/src/mock/mock_demo.dart';

void main() {
  stdout.write(
    jsonEncode({
      'server': MockDemo.serverHost,
      'epoch': MockDemo.epoch.millisecondsSinceEpoch,
      'people': [
        for (final person in MockDemo.people)
          {'username': person.username, 'en': person.en, 'zh': person.zh},
      ],
      'devices': [
        for (final device in MockDemo.devices)
          {
            'id': device.id,
            'en': device.en,
            'zh': device.zh,
            'platform': device.platform,
            'owner': device.owner,
            'online': device.online,
          },
      ],
    }),
  );
}
