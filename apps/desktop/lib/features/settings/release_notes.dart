import 'package:flutter/foundation.dart';

/// What a line of release notes is.
enum NotesBlockKind { heading, paragraph, bullet, numbered }

/// A run of text in one style. [href] is set for a link, and is always an
/// http(s) address: any other target is shown as plain text.
@immutable
class NotesSpan {
  const NotesSpan(this.text, {this.bold = false, this.href});

  final String text;
  final bool bold;
  final Uri? href;

  @override
  bool operator ==(Object other) =>
      other is NotesSpan && other.text == text && other.bold == bold && other.href == href;

  @override
  int get hashCode => Object.hash(text, bold, href);

  @override
  String toString() => 'NotesSpan($text${bold ? ', bold' : ''}${href == null ? '' : ', $href'})';
}

/// One line of release notes with its meaning.
@immutable
class NotesBlock {
  const NotesBlock(
    this.kind,
    this.spans, {
    this.level = 0,
    this.number,
  });

  final NotesBlockKind kind;
  final List<NotesSpan> spans;

  /// Heading depth (1 is the largest) or how far a list item is nested (0 is the
  /// top level).
  final int level;

  /// The number of a numbered item, as written.
  final int? number;

  /// The text without its styling.
  String get plainText => spans.map((span) => span.text).join();

  bool get isItem => kind != NotesBlockKind.heading;
}

/// The release notes of a signed update, read from the plain text that the
/// channel carries. They are written in the Markdown style, but only a small part of
/// it is understood: headings (`#`), list items (`-`, `*`, `+` or `1.`), bold
/// (`**text**`) and links (`[text](https://…)`, or a bare address). Anything else
/// stays as typed, so a note that is no Markdown at all reads the same as before:
/// one line, one entry.
@immutable
class ReleaseNotes {
  const ReleaseNotes(this.blocks);

  /// The blocks of [text], in order; blank lines only separate.
  factory ReleaseNotes.parse(String text) {
    final blocks = <NotesBlock>[];
    for (final raw in text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) continue;
      if (_heading.firstMatch(line) case final match?) {
        blocks.add(
          NotesBlock(
            NotesBlockKind.heading,
            _inline(match.group(2)!.replaceFirst(_closingHashes, '')),
            level: match.group(1)!.length.clamp(1, 3),
          ),
        );
      } else if (_bullet.firstMatch(line) case final match?) {
        blocks.add(
          NotesBlock(
            NotesBlockKind.bullet,
            _inline(match.group(2)!),
            level: _depth(match.group(1)!),
          ),
        );
      } else if (_numbered.firstMatch(line) case final match?) {
        blocks.add(
          NotesBlock(
            NotesBlockKind.numbered,
            _inline(match.group(3)!),
            level: _depth(match.group(1)!),
            number: int.parse(match.group(2)!),
          ),
        );
      } else if (blocks.isNotEmpty && blocks.last.isItem && _continuation.hasMatch(line)) {
        // A wrapped list item: an indented line that goes on with the one above.
        final last = blocks.removeLast();
        blocks.add(
          NotesBlock(
            last.kind,
            [...last.spans, ..._inline(' ${line.trim()}')],
            level: last.level,
            number: last.number,
          ),
        );
      } else {
        blocks.add(NotesBlock(NotesBlockKind.paragraph, _inline(line.trim())));
      }
    }
    return ReleaseNotes(blocks);
  }

  final List<NotesBlock> blocks;

  bool get isEmpty => blocks.isEmpty;

  /// How many entries there are: the list items and plain lines, not the headings.
  int get itemCount => blocks.where((block) => block.isItem).length;

  /// The first [items] entries with the headings above them, stopping early
  /// once [characters] have been used (the first entry always stays). A heading
  /// of which none of the entries made it is left out.
  ReleaseNotes preview(int items, {int characters = 360}) {
    final taken = <NotesBlock>[];
    var count = 0;
    var used = 0;
    for (final block in blocks) {
      if (block.isItem) {
        if (count == items || (count > 0 && used + block.plainText.length > characters)) break;
        count++;
        used += block.plainText.length;
      }
      taken.add(block);
    }
    while (taken.isNotEmpty && !taken.last.isItem) {
      taken.removeLast();
    }
    return ReleaseNotes(taken);
  }

  /// One quiet line for a small space: the first [items] entries as plain text, joined
  /// with a dot, each without the full stop that ends it. A text with headings
  /// only gives the headings.
  String summary({int items = 2}) {
    final entries = blocks.where((block) => block.isItem);
    final used = entries.isNotEmpty ? entries : blocks;
    return used.take(items).map((block) => block.plainText.replaceFirst(_closing, '')).join(' · ');
  }

  static final _closing = RegExp(r'[.。;；\s]+$');
  static final _heading = RegExp(r'^\s{0,3}(#{1,6})\s+(.*\S)\s*$');
  static final _closingHashes = RegExp(r'\s+#+$');
  static final _bullet = RegExp(r'^(\s*)[-*+•]\s+(.*\S)\s*$');
  static final _numbered = RegExp(r'^(\s*)(\d{1,3})[.)]\s+(.*\S)\s*$');
  static final _continuation = RegExp(r'^\s{2,}\S');

  /// Two spaces (or a tab) of indent are one level, up to two levels.
  static int _depth(String indent) => (indent.replaceAll('\t', '  ').length ~/ 2).clamp(0, 2);

  static final _inlineToken = RegExp(
    r'\[([^\]\n]+)\]\(([^)\s]+)\)' // [text](target)
    r'|\*\*(.+?)\*\*|__(.+?)__' // bold
    r'|(https?://[^\s<>\]]+)', // a bare address
  );

  /// Splits [text] into styled runs.
  static List<NotesSpan> _inline(String text) {
    final spans = <NotesSpan>[];
    var from = 0;
    void plain(int to) {
      if (to > from) spans.add(NotesSpan(text.substring(from, to)));
    }

    for (final match in _inlineToken.allMatches(text)) {
      if (match.group(1) != null) {
        plain(match.start);
        final href = _web(match.group(2)!);
        // A target that is not a web address is not offered; the words stay.
        spans.add(NotesSpan(match.group(1)!, href: href));
        from = match.end;
      } else if ((match.group(3) ?? match.group(4)) case final bold?) {
        plain(match.start);
        spans.add(NotesSpan(bold, bold: true));
        from = match.end;
      } else if (match.group(5) case final bare?) {
        // Punctuation that ends the sentence is not part of the address.
        final address = bare.replaceFirst(RegExp(r'[.,;:!?)”’"\x27]+$'), '');
        plain(match.start);
        spans.add(NotesSpan(address, href: _web(address)));
        from = match.start + address.length;
      }
    }
    plain(text.length);
    return spans;
  }

  static Uri? _web(String target) {
    final uri = Uri.tryParse(target);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    return uri.scheme == 'https' || uri.scheme == 'http' ? uri : null;
  }
}
