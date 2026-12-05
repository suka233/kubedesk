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
  const MockDemo({required this.chinese, this.elapsed, this.fontFamily, this.rasterScale = 1})
    : assert(rasterScale >= 1);

  final bool chinese;
  final Duration Function()? elapsed;
  final String? fontFamily;

  /// Number of bitmap pixels drawn per remote pixel along each axis.
  final int rasterScale;

  static const serverHost = 'server.desk.usekube.com';
  static const oneTimePassword = 'm3k8p7';
  static final epoch = DateTime.utc(2026, 11, 24, 10, 8);

  /// The same wall clock time as [epoch] without a time zone, so that a
  /// recording shows 10:08 on every machine.
  static final wallEpoch = DateTime(2026, 11, 24, 10, 8);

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

/// What a file of the demonstration looks like in a listing.
enum MockDemoFileKind { image, folder, document, sheet }

/// A file or folder shared by the fictional desktop and the file manager.
typedef MockDemoFile = ({String en, String zh, MockDemoFileKind kind, int bytes});

/// The assets folder of the fictional launch, newest first.
const mockDemoLaunchFiles = <MockDemoFile>[
  (en: 'Poster final', zh: '海报 终稿', kind: MockDemoFileKind.image, bytes: 3482091),
  (en: 'Key visual v3', zh: '主视觉 v3', kind: MockDemoFileKind.image, bytes: 2864410),
  (en: 'Product photos', zh: '产品照片', kind: MockDemoFileKind.folder, bytes: 0),
  (en: 'Brand guide', zh: '品牌手册', kind: MockDemoFileKind.document, bytes: 1204552),
  (en: 'Run of show', zh: '发布会流程', kind: MockDemoFileKind.document, bytes: 235880),
  (en: 'Sales summary', zh: '销售汇总', kind: MockDemoFileKind.sheet, bytes: 482113),
];
