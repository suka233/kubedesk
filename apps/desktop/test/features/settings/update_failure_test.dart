import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/update_failure.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_zh.dart';

void main() {
  test('the stable reason chooses the copy and the diagnostic is kept verbatim', () {
    final en = AppLocalizationsEn();
    const raw = 'signature, permissions, or DNS\nworker diagnostic';
    for (final (kind, message) in [
      (UpdateErrorKind.network, en.updateFailNetwork),
      (UpdateErrorKind.verification, en.updateFailVerify),
      (UpdateErrorKind.disk, en.updateFailDisk),
      (UpdateErrorKind.denied, en.updateFailDenied),
      (UpdateErrorKind.serviceUnavailable, en.updateFailGeneric),
      (UpdateErrorKind.other, en.updateFailGeneric),
      (null, en.updateFailGeneric),
    ]) {
      final failure = describeUpdateFailure(en, kind, raw);
      expect(failure.message, message);
      expect(failure.detail, raw);
    }
  });

  test('the reason is localized independently of the updater language', () {
    final zh = AppLocalizationsZh();
    expect(
      describeUpdateFailure(zh, UpdateErrorKind.network, 'transport failure').message,
      '没能从更新服务器获取更新，请检查网络或代理后重试。',
    );
    expect(describeUpdateFailure(zh, null, 'DNS').message, '更新时出了点问题，请稍后重试。');
  });
}
