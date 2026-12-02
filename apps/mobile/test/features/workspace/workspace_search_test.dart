import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/workspace/pinyin_table.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_search.dart';

void main() {
  final search = WorkspaceSearch();

  bool finds(String query, String name) => search.matches(query, [name]);

  group('Chinese names', () {
    test('the characters themselves', () {
      expect(finds('微信', '微信'), isTrue);
      expect(finds('微', '微信'), isTrue);
      expect(finds('信', '微信'), isTrue);
      expect(finds('钉钉', '微信'), isFalse);
    });

    test('full pinyin, whole or in part', () {
      expect(finds('weixin', '微信'), isTrue);
      expect(finds('wei', '微信'), isTrue);
      expect(finds('xin', '微信'), isTrue);
      expect(finds('WeiXin', '微信'), isTrue);
      expect(finds('weixing', '微信'), isFalse);
    });

    test('the first letters of the pinyin', () {
      expect(finds('wx', '微信'), isTrue);
      expect(finds('WX', '微信'), isTrue);
      expect(finds('bwl', '备忘录'), isTrue);
      expect(finds('wx', '备忘录'), isFalse);
    });

    test('common app names match by pinyin and initials', () {
      const names = [
        ('微信', 'weixin', 'wx'),
        ('钉钉', 'dingding', 'dd'),
        ('记事本', 'jishiben', 'jsb'),
        ('终端', 'zhongduan', 'zd'),
      ];
      for (final (name, pinyin, initials) in names) {
        expect(finds(pinyin, name), isTrue, reason: name);
        expect(finds(initials, name), isTrue, reason: name);
      }
    });

    test('uses the first reading of each character', () {
      expect(finds('zhongqing', '重庆'), isTrue);
      expect(finds('zq', '重庆'), isTrue);
      expect(finds('chongqing', '重庆'), isFalse);
      expect(pinyinOf('乾'.runes.single), 'qian');
    });

    test('a ü is written as v, as on a pinyin keyboard', () {
      expect(finds('lvse', '绿色'), isTrue);
    });

    test('table boundaries and code points without a reading', () {
      expect(pinyinOf(0x4dff), isNull);
      expect(pinyinOf(0x4e00), 'yi');
      expect(pinyinOf(0x5159), isNull);
      expect(pinyinOf(0x9fff), 'xing');
      expect(pinyinOf(0xa000), isNull);
      expect(pinyinOf(0x20000), isNull);
    });
  });

  group('Latin and mixed names', () {
    test('substring, ignoring case', () {
      expect(finds('term', 'Terminal'), isTrue);
      expect(finds('NOTES', 'Project notes'), isTrue);
      expect(finds('xyz', 'Terminal'), isFalse);
    });

    test('the first letters of the words', () {
      expect(finds('vsc', 'Visual Studio Code'), isTrue);
      expect(finds('visualstudio', 'Visual Studio Code'), isTrue);
    });

    test('Chinese and Latin in one name', () {
      expect(finds('wxm', '微信 Mac'), isTrue);
      expect(finds('weixinmac', '微信 Mac'), isTrue);
      expect(finds('mac', '微信 Mac'), isTrue);
    });

    test('Chinese, Latin and digits with adjacent words', () {
      const name = 'Mac2微信Pro-64';
      expect(finds('mac2weixinpro64', name), isTrue);
      expect(finds('mwxp6', name), isTrue);
      expect(finds('Pro-64', name), isTrue);
    });

    test('characters without pinyin still match as text and separate words', () {
      const name = 'Ab\u3400CD\u{20000}Ef\u5159GH';
      expect(finds('abcdefgh', name), isTrue);
      expect(finds('aceg', name), isTrue);
      expect(finds('\u3400', name), isTrue);
      expect(finds('\u{20000}', name), isTrue);
      expect(finds('\u5159', name), isTrue);
    });
  });

  group('queries', () {
    test('an empty query finds everything', () {
      expect(search.matches('', ['x']), isTrue);
      expect(search.matches('   ', ['x']), isTrue);
    });

    test('every word has to match, in any of the names', () {
      // A window: its title and the name of its app.
      expect(search.matches('wx 文档', ['文档1.docx', '微信']), isTrue);
      expect(search.matches('wx 表格', ['文档1.docx', '微信']), isFalse);
    });

    test('words are separated by any white space', () {
      expect(search.matches('wx\t文档', ['文档', '微信']), isTrue);
    });
  });
}
