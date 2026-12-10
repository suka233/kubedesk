import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_features.dart';

void main() {
  // On a Linux host an app-managed clipboard also follows the GTK selection over platform channels.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('visible roots map to protocol-relative paths in both file panes', () async {
    final calls = <Map<String, Object?>>[];
    final files = NativeFiles((request) async {
      calls.add(request);
      if (request['kind'] == 'local_home') return '';
      if (request['kind'] == 'remote_home') return 'home';
      if (request['kind'] == 'list_local' || request['kind'] == 'list_remote') return <dynamic>[];
      return null;
    });
    addTearDown(files.dispose);
    expect(await files.localHome(), '/');
    expect(await files.remoteHome(), '/home');
    await files.listLocal('/');
    await files.listRemote('/home');
    await files.mkdirRemote('/home/new');
    await files.renameRemote('/home/new', '/home/renamed');
    expect(calls[2]['path'], '');
    expect(calls[3]['path'], 'home');
    expect(calls[4]['path'], 'home/new');
    expect(calls[5]['target'], 'home/renamed');
  });
  test(
    'file namespace, batch policy, progress, conflict and cancellation preserve SDK meaning',
    () async {
      final calls = <Map<String, Object?>>[];
      final files = NativeFiles((request) async {
        calls.add(request);
        if (request['kind'] == 'list_local') {
          return [
            {'name': 'example.txt', 'directory': false, 'size': 3, 'modified': 0},
          ];
        }
        if (request['kind'] == 'upload') {
          return {
            'id': '9',
            'direction': 'upload',
            'sources': ['example.txt'],
            'target': 'home',
            'total': 3,
            'done': 0,
            'speed': 0,
            'state': 'queued',
            'error': null,
            'conflict': null,
          };
        }
        return null;
      });
      addTearDown(files.dispose);
      expect((await files.listLocal('')).single.name, 'example.txt');
      final job = await files.upload(['example.txt'], 'home', policy: ConflictPolicy.ask);
      expect(job.id, '9');
      files.receive(
        jsonEncode([
          {
            'id': '9',
            'direction': 'upload',
            'sources': ['example.txt'],
            'target': 'home',
            'total': 3,
            'done': 1,
            'speed': 12,
            'state': 'conflict',
            'error': null,
            'conflict': 'home/example.txt',
          },
        ]),
      );
      expect(files.currentJobs.single.conflict!.fileName, 'home/example.txt');
      expect(files.currentJobs.single.bytesPerSecond, 12);
      await files.resolveConflict('9', ConflictPolicy.rename, applyToAll: true);
      await files.pause('9');
      await files.resume('9');
      await files.cancel('9');
      expect(calls.map((c) => c['kind']), [
        'list_local',
        'upload',
        'conflict',
        'pause',
        'resume',
        'cancel',
      ]);
      expect(calls[2]['apply_all'], isTrue);
      files.receive(
        jsonEncode([
          {
            'id': '9',
            'direction': 'upload',
            'sources': ['example.txt'],
            'target': 'home',
            'total': 3,
            'done': 1,
            'speed': 0,
            'state': 'cancelled',
            'error': null,
            'conflict': null,
          },
        ]),
      );
      expect(files.currentJobs.single.isActive, isFalse);
      expect(files.currentJobs.single.error, contains('partial files retained'));
    },
  );
  test(
    'clipboard changes only after native acknowledgement and forwards both event directions',
    () async {
      final ack = Completer<Map<String, dynamic>>();
      final clipboard = NativeClipboard(
        (_) => ack.future,
        appManaged: false,
        sendContent: (_) async => fail('Desktop should not send app content'),
      );
      addTearDown(clipboard.dispose);
      final pending = clipboard.setEnabled(true);
      expect(clipboard.enabled, isFalse);
      ack.complete({'enabled': true, 'revision': 1});
      await pending;
      expect(clipboard.enabled, isTrue);
      clipboard.receive('{"format":"CLIPBOARD_FORMAT_TEXT","received":true}');
      expect(clipboard.last!.direction, ClipboardDirection.received);
      clipboard.receive('{"format":"CLIPBOARD_FORMAT_PNG","received":false}');
      expect(clipboard.last!.kind, ClipboardKind.image);
      expect(clipboard.last!.direction, ClipboardDirection.sent);
      clipboard.receiveState('{"enabled":false,"revision":2}');
      expect(clipboard.enabled, isFalse);
    },
  );

  test('a later native state wins over an in-flight switch request', () async {
    final response = Completer<Map<String, dynamic>>();
    final clipboard = NativeClipboard(
      (_) => response.future,
      appManaged: true,
      sendContent: (_) async {},
    );
    addTearDown(clipboard.dispose);
    final pending = clipboard.setEnabled(true);
    clipboard.receiveState('{"enabled":false,"revision":2}');
    response.complete({'enabled': true, 'revision': 1});
    await pending;
    expect(clipboard.enabled, isFalse);
  });
}
