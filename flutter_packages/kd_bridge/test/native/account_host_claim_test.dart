import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/src/native/native_account.dart';

const _user = {
  'id': 'example-account',
  'username': 'example',
  'display_name': 'Example',
  'role': 'user',
  'totp_enabled': false,
};

void main() {
  for (final useQr in [false, true]) {
    test(
      '${useQr ? 'QR' : 'password'} sign-in skips auto-claim when hosting is unavailable',
      () async {
        final calls = <String>[];
        var canHost = false;
        final account = NativeAccount(
          server: () => 'https://example.com',
          canClaimDevice: () => canHost,
          call: (payload) async {
            final kind = (jsonDecode(payload) as Map<String, dynamic>)['kind'] as String;
            calls.add(kind);
            return jsonEncode(switch (kind) {
              'sign_in' || 'qr_sign_in_poll' => _user,
              'claim_this_device' => 'added',
              _ => null,
            });
          },
        );
        addTearDown(account.dispose);

        Future<void> signIn() async {
          final user = useQr
              ? await account.pollQrSignIn('example-qr')
              : await account.signIn(username: 'example', password: 'example-password');
          expect(user?.id, 'example-account');
        }

        await signIn();
        expect(calls, isNot(contains('claim_this_device')));
        expect(account.lastDeviceClaimResult, isNull);

        canHost = true;
        await signIn();
        expect(calls.where((kind) => kind == 'claim_this_device'), hasLength(1));
      },
    );
  }
}
