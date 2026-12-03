/// A localized device from the public demonstration.
typedef MockDemoDevice = ({
  String id,
  String en,
  String zh,
  String platform,
  bool online,
  String owner,
});

/// A person and their account in the public demonstration.
typedef MockDemoPerson = ({String username, String en, String zh});

/// Shared fictional data for the apps and the admin media generator.
class MockDemo {
  const MockDemo({required this.chinese, this.elapsed, this.fontFamily});

  final bool chinese;
  final Duration Function()? elapsed;
  final String? fontFamily;

  static const serverHost = 'server.desk.usekube.com';
  static const oneTimePassword = 'm3k8p7';
  static final epoch = DateTime.utc(2025, 6, 12, 10);

  static const MockDemoPerson mia = (username: 'mia', en: 'Mia Chen', zh: '林悦');
  static const MockDemoPerson leo = (username: 'leo', en: 'Leo Zhou', zh: '周远');
  static const people = [mia, leo];

  static const MockDemoDevice macBook = (
    id: 'm12345678',
    en: 'Design MacBook',
    zh: '设计部的 MacBook',
    platform: 'macos',
    online: true,
    owner: 'mia',
  );
  static const MockDemoDevice frontDesk = (
    id: 'w23456789',
    en: 'Front Desk PC',
    zh: '前台电脑',
    platform: 'windows',
    online: true,
    owner: 'leo',
  );
  static const MockDemoDevice phone = (
    id: 'a34567890',
    en: "Mia's Phone",
    zh: '林悦的手机',
    platform: 'android',
    online: true,
    owner: 'mia',
  );
  static const MockDemoDevice server = (
    id: 'x45678901',
    en: 'Lab Server',
    zh: '机房服务器',
    platform: 'linux',
    online: false,
    owner: 'leo',
  );
  static const devices = [macBook, frontDesk, phone, server];

  /// Returns the display name for the selected language.
  String deviceName(MockDemoDevice device) => chinese ? device.zh : device.en;

  /// Returns the display name for the selected language.
  String personName(MockDemoPerson person) => chinese ? person.zh : person.en;
}
