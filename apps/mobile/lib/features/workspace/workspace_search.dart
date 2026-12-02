import 'pinyin_table.dart';

/// The forms of a name that a search can match: the text itself, its pinyin
/// without tones (Latin letters and digits stay as they are), and the first
/// letters (of each pinyin syllable and of each Latin word).
///
/// "微信 Mac" is matched by `微信`, `mac`, `weixin`, `weixinmac`, `wx`, `wxm`.
class SearchKey {
  const SearchKey._(this.text, this.pinyin, this.initials);

  static final _alphanumeric = RegExp(r'[a-z0-9]');

  factory SearchKey.of(String source) {
    final pinyin = StringBuffer();
    final initials = StringBuffer();
    var wordOpen = false;

    for (final codePoint in source.runes) {
      final syllable = pinyinOf(codePoint);
      if (syllable != null) {
        pinyin.write(syllable);
        initials.write(syllable[0]);
        wordOpen = false;
        continue;
      }
      final lower = String.fromCharCode(codePoint).toLowerCase();
      if (_alphanumeric.hasMatch(lower)) {
        pinyin.write(lower);
        if (!wordOpen) initials.write(lower);
        wordOpen = true;
      } else {
        wordOpen = false;
      }
    }
    return SearchKey._(source.toLowerCase(), pinyin.toString(), initials.toString());
  }

  final String text;
  final String pinyin;
  final String initials;

  /// [token] is lower case and has no spaces.
  bool matches(String token) =>
      text.contains(token) || pinyin.contains(token) || initials.contains(token);
}

/// Matches a search query against names. Every word of the query has to match
/// one of the names (by text, pinyin or first letters). Each name's search key
/// is cached.
class WorkspaceSearch {
  final Map<String, SearchKey> _keys = {};

  /// The words of [query], lower case.
  static List<String> tokens(String query) =>
      query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

  SearchKey _key(String name) => _keys.putIfAbsent(name, () => SearchKey.of(name));

  /// Whether [query] finds something with these [names] (for a window its
  /// title and its app's name). An empty query matches everything.
  bool matches(String query, Iterable<String> names) {
    final words = tokens(query);
    if (words.isEmpty) return true;
    final keys = [for (final name in names) _key(name)];
    return words.every((word) => keys.any((key) => key.matches(word)));
  }
}
