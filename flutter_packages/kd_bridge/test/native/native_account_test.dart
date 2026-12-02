import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_account.dart';
import 'package:kd_bridge/src/recent_targets.dart';

const user = {
  'id': 'user-one',
  'username': 'example',
  'display_name': 'Example',
  'role': 'user',
  'totp_enabled': true,
};

void main() {
  test('captcha, retry seconds and recent login records cross the bridge', () async {
    final calls = <Map<String, dynamic>>[];
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        calls.add(request);
        if (request['kind'] == 'sign_in') {
          throw request['captcha_id'] == null
              ? const rust.BridgeError(code: 'captcha_required', message: 'Verification required')
              : const rust.BridgeError(code: 'login_locked', message: 'Wait', retryAfter: 17);
        }
        return jsonEncode(switch (request['kind']) {
          'configure' => user,
          'login_captcha' => {
            'captcha_id': 'challenge-one',
            'image_base64': 'iVBORw==',
            'content_type': 'image/png',
            'expires_at': '2026-01-01T00:02:00Z',
          },
          'recent_logins' => [
            {
              'id': 'login-one',
              'at': '2026-01-01T00:00:00Z',
              'username': 'example',
              'ip': '192.0.2.1',
              'user_agent': 'Test client',
              'method': 'password',
              'result': 'login_locked',
              'reason': 'cooldown',
            },
          ],
          _ => null,
        });
      },
    );
    addTearDown(adapter.dispose);
    await expectLater(
      adapter.signIn(username: 'example', password: 'test-password'),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.captchaRequired)),
    );
    final captcha = await adapter.loginCaptcha();
    expect(captcha.imageBytes, [137, 80, 78, 71]);
    expect(captcha.contentType, 'image/png');
    expect(captcha.expiresAt, DateTime.utc(2026, 1, 1, 0, 2));
    await expectLater(
      adapter.signIn(
        username: 'example',
        password: 'test-password',
        captchaId: captcha.captchaId,
        captchaAnswer: 'B72KE',
      ),
      throwsA(
        isA<KdError>()
            .having((e) => e.code, 'code', KdErrorCode.loginLocked)
            .having((e) => e.retryAfter, 'retryAfter', 17),
      ),
    );
    expect(calls.last['captcha_id'], 'challenge-one');
    expect(calls.last['captcha_answer'], 'B72KE');
    final entry = (await adapter.recentLogins(limit: 1)).single;
    expect(calls.last, {'kind': 'recent_logins', 'limit': 1});
    expect(entry.at, DateTime.utc(2026));
    expect(entry.ip, '192.0.2.1');
    expect(entry.userAgent, 'Test client');
    expect(entry.result, 'login_locked');
    expect(entry.reason, 'cooldown');
  });

  test('restoration, two-step retry and sign-out follow SDK identities and errors', () async {
    final calls = <Map<String, dynamic>>[];
    var restored = false;
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        calls.add(request);
        if (request['kind'] == 'configure') return restored ? jsonEncode(user) : 'null';
        if (request['kind'] == 'sign_in' && request['totp'] == null) {
          throw const rust.BridgeError(code: 'totp_required', message: 'Verification required');
        }
        if (request['kind'] == 'sign_in') return jsonEncode(user);
        if (request['kind'] == 'claim_this_device') return '"added"';
        return 'null';
      },
    );
    addTearDown(adapter.dispose);
    final changes = <AccountUser?>[];
    final subscription = adapter.userChanges.listen(changes.add);
    addTearDown(subscription.cancel);
    await adapter.configure();
    expect(adapter.currentUser, isNull);
    await expectLater(
      adapter.signIn(username: 'example', password: 'test-password'),
      throwsA(isA<KdError>().having((value) => value.code, 'code', 'totp_required')),
    );
    expect(adapter.currentUser, isNull);
    final signedIn = await adapter.signIn(
      username: 'example',
      password: 'test-password',
      totp: '123456',
    );
    expect(signedIn.totpEnabled, isTrue);
    expect(signedIn.isAdmin, isFalse);
    expect(signedIn.adminTrusted, isFalse);
    expect(calls[calls.length - 2]['totp'], '123456');
    expect(calls.last, {'kind': 'claim_this_device', 'user_id': 'user-one'});
    expect(adapter.lastDeviceClaimResult, DeviceClaimResult.added);
    await adapter.signOut();
    expect(adapter.currentUser, isNull);
    restored = true;
    final next = NativeAccount(call: adapter.call, server: adapter.server);
    addTearDown(next.dispose);
    await next.configure();
    expect(next.currentUser?.displayName, 'Example');
    await Future<void>.delayed(Duration.zero);
    expect(changes.any((value) => value?.id == 'user-one'), isTrue);
    expect(changes.last, isNull);
    expect(
      calls.every(
        (call) => !call.containsKey('access_token') && !call.containsKey('refresh_token'),
      ),
      isTrue,
    );
  });

  test('passes server session trust through restoration and sign-in', () async {
    final admin = {...user, 'role': 'admin'};
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        return jsonEncode({...admin, 'admin_trusted': request['kind'] == 'configure'});
      },
    );
    addTearDown(adapter.dispose);

    await adapter.configure();
    expect(adapter.currentUser?.isAdmin, isTrue);
    expect(adapter.currentUser?.adminTrusted, isTrue);

    final signedIn = await adapter.signIn(
      username: 'example',
      password: 'test-password',
      claimThisDevice: false,
    );
    expect(signedIn.isAdmin, isTrue);
    expect(signedIn.adminTrusted, isFalse);
  });

  test('password and QR sign-in honor the opt-out and publish claim results', () async {
    final calls = <Map<String, dynamic>>[];
    var approved = false;
    var nextQr = 0;
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        calls.add(request);
        return jsonEncode(switch (request['kind']) {
          'sign_in' => user,
          'qr_sign_in_start' => {
            'qr_id': 'login-${++nextQr}',
            'qr_payload': 'kubedesk://login/login-$nextQr',
            'expires_at': '2026-01-01T00:02:00Z',
          },
          'qr_sign_in_poll' => approved ? user : null,
          'claim_this_device' => 'pending',
          'devices' => [
            {
              'id': 'local',
              'name': 'Local',
              'platform': 'ios',
              'online': true,
              'is_local': true,
              'owner': {'id': 'user-one'},
              'tags': <String>[],
            },
          ],
          _ => null,
        });
      },
    );
    addTearDown(adapter.dispose);
    await adapter.signIn(username: 'example', password: 'test-password', claimThisDevice: false);
    expect(calls.last['kind'], 'sign_in');
    expect(adapter.lastDeviceClaimResult, isNull);
    final qr = await adapter.startQrSignIn();
    expect(qr.payload, 'kubedesk://login/login-1');
    expect(await adapter.pollQrSignIn(qr.id), isNull);
    expect(calls.last['kind'], 'qr_sign_in_poll');
    approved = true;
    await adapter.pollQrSignIn(qr.id, claimThisDevice: false);
    expect(calls.last['kind'], 'qr_sign_in_poll');
    final next = await adapter.startQrSignIn();
    await adapter.pollQrSignIn(next.id);
    expect(calls.last, {'kind': 'claim_this_device', 'user_id': 'user-one'});
    expect(adapter.lastDeviceClaimResult, DeviceClaimResult.pending);

    final recovered = adapter.deviceClaimResults.first;
    adapter.receive(
      const rust.NativeEvent(
        kind: 'account_device_claim',
        text: '{"user_id":"another-user","result":"failed"}',
        operationId: '',
        sessionId: '',
        peerId: '',
        permissions: [],
      ),
    );
    adapter.receive(
      const rust.NativeEvent(
        kind: 'account_device_claim',
        text: '{"user_id":"user-one","result":"added"}',
        operationId: '',
        sessionId: '',
        peerId: '',
        permissions: [],
      ),
    );
    expect(await recovered, DeviceClaimResult.added);
    expect(adapter.lastDeviceClaimResult, DeviceClaimResult.added);
    final device = (await adapter.devices()).single;
    expect(device.isLocal, isTrue);
    expect(device.platform, 'ios');
    expect(device.ownerId, 'user-one');
    await adapter.releaseDevice(device.id);
    expect(calls.last, {'kind': 'device_release', 'device_id': 'local'});
    await adapter.signOut();
    expect(adapter.lastDeviceClaimResult, isNull);
  });

  test('a claim failure is reported independently from a successful sign-in', () async {
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        switch (jsonDecode(payload)['kind']) {
          case 'sign_in':
            return jsonEncode(user);
          case 'claim_this_device':
            throw const rust.BridgeError(code: 'permission_denied', message: 'Unavailable');
          default:
            return 'null';
        }
      },
    );
    addTearDown(adapter.dispose);
    final outcome = adapter.deviceClaimResults.first;
    expect((await adapter.signIn(username: 'example', password: 'test-password')).id, user['id']);
    expect(await outcome, DeviceClaimResult.failed);
    await expectLater(
      adapter.claimThisDevice(),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.permissionDenied)),
    );
  });

  test('two-step enrollment data, codes and updated identities cross the bridge', () async {
    final calls = <Map<String, dynamic>>[];
    final admin = {...user, 'role': 'admin', 'totp_enabled': false, 'admin_trusted': false};
    const secret = 'JBSWY3DPEHPK3PXP';
    const uri = 'otpauth://totp/Example?secret=$secret';
    final adapter = NativeAccount(
      server: () => 'https://example.com',
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        calls.add(request);
        if (request['code'] == '000000') {
          throw const rust.BridgeError(code: 'invalid_credentials', message: 'Invalid code');
        }
        return jsonEncode(switch (request['kind']) {
          'configure' || 'totp_disable' => admin,
          'totp_setup' => {'secret': secret, 'otpauth_url': uri, 'expires_in': 600},
          'totp_enable' => {...admin, 'totp_enabled': true},
          _ => throw StateError('Unexpected account request'),
        });
      },
    );
    addTearDown(adapter.dispose);

    final setup = await adapter.totpSetup();
    expect(calls.last, {'kind': 'totp_setup'});
    expect(setup.secret, secret);
    expect(setup.otpauthUrl, uri);
    expect(setup.extra, {'expires_in': 600});
    await expectLater(
      adapter.totpEnable('000000'),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'invalid_credentials')),
    );
    expect(adapter.currentUser?.totpEnabled, isFalse);

    final enabledChange = adapter.userChanges.first;
    final enabled = await adapter.totpEnable('123456');
    expect(calls.last, {'kind': 'totp_enable', 'code': '123456'});
    expect(enabled.totpEnabled, isTrue);
    expect(enabled.adminTrusted, isFalse);
    expect(adapter.currentUser, same(enabled));
    expect(await enabledChange, same(enabled));

    final disabledChange = adapter.userChanges.first;
    final disabled = await adapter.totpDisable('234567');
    expect(calls.last, {'kind': 'totp_disable', 'code': '234567'});
    expect(disabled.totpEnabled, isFalse);
    expect(disabled.adminTrusted, isFalse);
    expect(adapter.currentUser, same(disabled));
    expect(await disabledChange, same(disabled));
  });

  test(
    'device and address-book CRUD preserve optional fields and password-free requests',
    () async {
      final calls = <Map<String, dynamic>>[];
      final entry = {
        'id': 'entry-one',
        'device_id': 'device-one',
        'alias': 'Desk',
        'tags': ['saved'],
        'note': 'Note',
      };
      final adapter = NativeAccount(
        server: () => 'https://example.com',
        call: (payload) async {
          final request = jsonDecode(payload) as Map<String, dynamic>;
          calls.add(request);
          return jsonEncode(switch (request['kind']) {
            'configure' => user,
            'devices' => [
              {
                'id': 'device-one',
                'name': 'Desktop',
                'alias': null,
                'platform': 'macos',
                'online': true,
                'last_seen_at': '2026-11-17T00:00:00Z',
                'tags': ['owned'],
              },
            ],
            'books' => [
              {'id': 'book-one', 'name': 'Work'},
            ],
            'book_create' => {'id': 'book-one', 'name': request['name']},
            'entries' => [
              {
                ...entry,
                'online': true,
                'platform': 'macos',
                'device_name': 'Desktop',
              },
              {
                ...entry,
                'id': 'entry-two',
                'device_id': 'other-device',
                'online': false,
                'platform': 'windows',
                'device_name': 'Rendering Station',
              },
              {...entry, 'id': 'entry-three'},
            ],
            'entry_add' || 'entry_update' => entry,
            _ => null,
          });
        },
      );
      addTearDown(adapter.dispose);
      final device = (await adapter.devices()).single;
      expect(device.alias, isNull);
      expect(device.tags, ['owned']);
      expect(device.lastSeenAt?.isUtc, isTrue);
      expect((await adapter.addressBooks()).single.name, 'Work');
      expect((await adapter.createAddressBook('New')).name, 'New');
      await adapter.deleteAddressBook('book-one');
      expect(calls.last['kind'], 'book_delete');
      final entries = await adapter.entries('book-one');
      expect(entries.first.note, 'Note');
      expect(entries.map((entry) => entry.online), [true, false, null]);
      expect(entries.map((entry) => entry.platform), [
        DevicePlatform.macos,
        DevicePlatform.windows,
        null,
      ]);
      expect(entries.map((entry) => entry.deviceName), [
        'Desktop',
        'Rendering Station',
        null,
      ]);
      final addressMatch = (await resolveTargets(
        'rendering station',
        {},
        [],
        adapter,
      )).single;
      expect(addressMatch.matchKind, ConnectMatchKind.exact);
      expect(addressMatch.matchField, ConnectMatchField.deviceName);
      expect(addressMatch.source, 'addressBook');
      expect(addressMatch.platform, DevicePlatform.windows);
      expect(addressMatch.label, 'Desk');
      expect(addressMatch.online, isFalse);
      await adapter.addEntry('book-one', deviceId: 'device-one');
      expect(calls.last, {
        'kind': 'entry_add',
        'book_id': 'book-one',
        'device_id': 'device-one',
        'alias': '',
        'tags': [],
        'note': '',
      });
      await adapter.updateEntry('book-one', 'entry-one', note: '', tags: []);
      expect(calls.last.containsKey('alias'), isFalse);
      expect(calls.last['note'], '');
      await adapter.removeEntry('book-one', 'entry-one');
      expect(calls.last['entry_id'], 'entry-one');
      expect(calls.every((request) => !request.containsKey('password')), isTrue);
    },
  );

  test(
    'revocation and context changes clear cached identity and preserve transport errors',
    () async {
      var server = 'https://example.com';
      final adapter = NativeAccount(
        server: () => server,
        call: (payload) async {
          final request = jsonDecode(payload) as Map<String, dynamic>;
          if (request['kind'] == 'configure') {
            if (request['server'] == 'http://192.0.2.1') {
              throw const rust.BridgeError(code: 'insecure_transport', message: 'Use HTTPS');
            }
            return jsonEncode(user);
          }
          throw const rust.BridgeError(code: 'not_signed_in', message: 'Session revoked');
        },
      );
      addTearDown(adapter.dispose);
      await adapter.configure();
      expect(adapter.currentUser, isNotNull);
      await expectLater(
        adapter.devices(),
        throwsA(isA<KdError>().having((value) => value.code, 'code', 'not_signed_in')),
      );
      expect(adapter.currentUser, isNull);
      server = 'http://192.0.2.1';
      await expectLater(
        adapter.signIn(username: 'example', password: 'test-password'),
        throwsA(isA<KdError>().having((value) => value.code, 'code', 'insecure_transport')),
      );
      expect(adapter.currentUser, isNull);
    },
  );

  group('restoring', () {
    /// Collects `(user, restoring)` after every change of [adapter].
    List<(String?, bool)> track(NativeAccount adapter) {
      final seen = <(String?, bool)>[];
      final subscription = adapter.userChanges.listen(
        (value) => seen.add((value?.id, adapter.restoring)),
      );
      addTearDown(subscription.cancel);
      return seen;
    }

    test('is true until the saved account came back, then shows it', () async {
      final reply = Completer<String>();
      final adapter = NativeAccount(server: () => 'https://example.com', call: (_) => reply.future);
      addTearDown(adapter.dispose);
      final seen = track(adapter);
      expect(adapter.restoring, isFalse);

      final restore = adapter.configure();
      expect(adapter.restoring, isTrue);
      expect(adapter.currentUser, isNull);
      reply.complete(jsonEncode(user));
      await restore;
      await Future<void>.delayed(Duration.zero);

      expect(adapter.restoring, isFalse);
      expect(adapter.currentUser?.id, 'user-one');
      expect(seen, [(null, true), ('user-one', false)]);
    });

    test('ends without a user when nobody was signed in', () async {
      final adapter = NativeAccount(server: () => 'https://example.com', call: (_) async => 'null');
      addTearDown(adapter.dispose);
      final seen = track(adapter);

      await adapter.configure();
      await Future<void>.delayed(Duration.zero);

      expect(adapter.restoring, isFalse);
      expect(adapter.currentUser, isNull);
      expect(seen, [(null, true), (null, false)]);
    });

    for (final code in [KdErrorCode.network, KdErrorCode.timeout]) {
      test('stays restoring after $code and retries when the server comes online', () async {
        final calls = <String>[];
        final adapter = NativeAccount(
          server: () => 'https://example.com',
          call: (payload) async {
            final kind = jsonDecode(payload)['kind'] as String;
            calls.add(kind);
            if (kind == 'configure') {
              throw rust.BridgeError(code: code, message: 'Unreachable');
            }
            return jsonEncode(user);
          },
        );
        addTearDown(adapter.dispose);
        final seen = track(adapter);

        await expectLater(adapter.configure(), throwsA(isA<KdError>()));
        expect(adapter.restoring, isTrue);
        expect(seen, [(null, true)]);
        final restored = adapter.userChanges.firstWhere((user) => user != null);
        adapter.serverOnline();
        expect((await restored)?.id, 'user-one');
        expect(adapter.restoring, isFalse);
        expect(calls, ['configure', 'restore']);
      });
    }

    test('keeps a known user until the server rejects the saved login', () async {
      var down = false;
      final adapter = NativeAccount(
        server: () => 'https://example.com',
        call: (payload) async {
          if (jsonDecode(payload)['kind'] == 'restore') {
            throw const rust.BridgeError(code: 'not_signed_in', message: 'Session revoked');
          }
          if (down) {
            throw const rust.BridgeError(code: 'network', message: 'Unreachable');
          }
          return jsonEncode(user);
        },
      );
      addTearDown(adapter.dispose);
      await adapter.configure();
      down = true;
      await expectLater(adapter.configure(refresh: true), throwsA(isA<KdError>()));
      expect(adapter.currentUser?.id, 'user-one');
      expect(adapter.restoring, isTrue);
      final revoked = adapter.userChanges.firstWhere((user) => user == null);
      adapter.serverOnline();
      await revoked;
      expect(adapter.currentUser, isNull);
      expect(adapter.restoring, isFalse);
    });

    test('an account event during the restoration does not end it', () async {
      final reply = Completer<String>();
      final adapter = NativeAccount(server: () => 'https://example.com', call: (_) => reply.future);
      addTearDown(adapter.dispose);

      final restore = adapter.configure();
      adapter.receive(
        const rust.NativeEvent(
          kind: 'account_user',
          sessionId: '',
          operationId: '',
          text: 'null',
          permissions: [],
          peerId: '',
        ),
      );
      expect(adapter.restoring, isTrue);
      reply.complete('null');
      await restore;
      expect(adapter.restoring, isFalse);
    });

    test('a changed server restores again', () async {
      var server = 'https://example.com';
      final adapter = NativeAccount(server: () => server, call: (_) async => jsonEncode(user));
      addTearDown(adapter.dispose);
      await adapter.configure();
      expect(adapter.currentUser, isNotNull);

      server = 'https://example.org';
      final restore = adapter.configure();
      expect(adapter.restoring, isTrue);
      expect(adapter.currentUser, isNull);
      await restore;
      expect(adapter.restoring, isFalse);
      expect(adapter.currentUser, isNotNull);
    });
  });
}
