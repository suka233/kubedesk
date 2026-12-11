import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/update_failure.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_zh.dart';

void main() {
  test('the stable reason chooses the copy and the diagnostic is kept verbatim', () {
    final en = AppLocalizationsEn();
    const raw = 'signature, permissions, or DNS\nworker diagnostic';
    for (final (kind, message, advice) in [
      (UpdateErrorKind.network, en.updateFailNetwork, en.updateFailNetworkAdvice),
      (UpdateErrorKind.verification, en.updateFailVerify, en.updateFailVerifyAdvice),
      (UpdateErrorKind.disk, en.updateFailDisk, en.updateFailDiskAdvice),
      (UpdateErrorKind.denied, en.updateFailDenied, en.updateFailDeniedAdvice),
      (UpdateErrorKind.serviceUnavailable, en.updateFailService, en.updateFailServiceAdvice),
      (UpdateErrorKind.other, en.updateFailGeneric, en.updateFailGenericAdvice),
      (null, en.updateFailGeneric, en.updateFailGenericAdvice),
    ]) {
      final failure = describeUpdateFailure(en, kind, raw);
      expect(failure.message, message, reason: '$kind');
      expect(failure.advice, advice, reason: '$kind');
      expect(failure.detail, raw, reason: '$kind');
    }
  });

  test('every kind says what happened and what to try, and no two say the same', () {
    for (final l in [AppLocalizationsEn(), AppLocalizationsZh()]) {
      final seen = <String>{};
      for (final kind in [...UpdateErrorKind.values, null]) {
        final failure = describeUpdateFailure(l, kind);
        expect(failure.message, isNotEmpty);
        expect(failure.advice, isNotEmpty);
        // The two generic kinds share their copy; the rest are told apart.
        final generic = kind == null || kind == UpdateErrorKind.other;
        expect(seen.add(failure.message) || generic, isTrue, reason: '${l.localeName} $kind');
      }
    }
  });

  test('only a network failure points to the proxy settings', () {
    final en = AppLocalizationsEn();
    for (final kind in [...UpdateErrorKind.values, null]) {
      expect(
        describeUpdateFailure(en, kind).action,
        kind == UpdateErrorKind.network ? UpdateFailureAction.proxySettings : isNull,
        reason: '$kind',
      );
    }
  });

  test('the reason is localized independently of the updater language', () {
    final zh = AppLocalizationsZh();
    final network = describeUpdateFailure(zh, UpdateErrorKind.network, 'transport failure');
    expect(network.message, '没能连上更新服务器');
    expect(network.advice, contains('代理'));
    expect(describeUpdateFailure(zh, null, 'DNS').message, '更新时出了点问题');
  });
}
