import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/settings/release_notes.dart';
import 'package:kubedesk_desktop/features/settings/release_notes_view.dart';
import 'package:kubedesk_desktop/util/open_link.dart';

import '../onboarding/_harness.dart';

void main() {
  group('reading the text', () {
    test('plain lines are one entry each, as they were written', () {
      final notes = ReleaseNotes.parse('Faster reconnects.\nSmaller installer.\n\n\nOne more');
      expect(notes.blocks.map((b) => b.kind), everyElement(NotesBlockKind.paragraph));
      expect(notes.blocks.map((b) => b.plainText), [
        'Faster reconnects.',
        'Smaller installer.',
        'One more',
      ]);
      expect(notes.itemCount, 3);
    });

    test('headings and lists, with the marker of each kind', () {
      final notes = ReleaseNotes.parse(
        '# Title\n'
        '## Section ##\n'
        '#### Deep\n'
        '- dash\n'
        '* star\n'
        '+ plus\n'
        '• dot\n'
        '1. first\n'
        '2) second\n'
        '#hashtag is not a heading\n',
      );
      expect(notes.blocks.map((b) => (b.kind, b.level, b.plainText)), [
        (NotesBlockKind.heading, 1, 'Title'),
        // The closing hashes are not part of the title, and the depth stops at three.
        (NotesBlockKind.heading, 2, 'Section'),
        (NotesBlockKind.heading, 3, 'Deep'),
        (NotesBlockKind.bullet, 0, 'dash'),
        (NotesBlockKind.bullet, 0, 'star'),
        (NotesBlockKind.bullet, 0, 'plus'),
        (NotesBlockKind.bullet, 0, 'dot'),
        (NotesBlockKind.numbered, 0, 'first'),
        (NotesBlockKind.numbered, 0, 'second'),
        (NotesBlockKind.paragraph, 0, '#hashtag is not a heading'),
      ]);
      expect(notes.blocks[7].number, 1);
      expect(notes.blocks[8].number, 2);
      expect(notes.itemCount, 7);
    });

    test('an indented item is nested, and an indented line goes on with the item above', () {
      final notes = ReleaseNotes.parse(
        '- parent that is long\n'
        '  and goes on here\n'
        '  - child\n'
        '    - grandchild\n'
        'after',
      );
      expect(notes.blocks.map((b) => (b.kind, b.level, b.plainText)), [
        (NotesBlockKind.bullet, 0, 'parent that is long and goes on here'),
        (NotesBlockKind.bullet, 1, 'child'),
        (NotesBlockKind.bullet, 2, 'grandchild'),
        (NotesBlockKind.paragraph, 0, 'after'),
      ]);
    });

    test('bold and links are runs of their own, and everything else stays as typed', () {
      final notes = ReleaseNotes.parse(
        'A **bold** and __also bold__ word, a [guide](https://example.com/g) and a *star*.',
      );
      expect(notes.blocks.single.spans, [
        const NotesSpan('A '),
        const NotesSpan('bold', bold: true),
        const NotesSpan(' and '),
        const NotesSpan('also bold', bold: true),
        const NotesSpan(' word, a '),
        NotesSpan('guide', href: Uri.parse('https://example.com/g')),
        const NotesSpan(' and a *star*.'),
      ]);
    });

    test('a bare address is a link, without the punctuation that ends the sentence', () {
      final notes = ReleaseNotes.parse('See https://example.com/notes, then (http://a.test/x).');
      expect(notes.blocks.single.spans, [
        const NotesSpan('See '),
        NotesSpan('https://example.com/notes', href: Uri.parse('https://example.com/notes')),
        const NotesSpan(', then ('),
        NotesSpan('http://a.test/x', href: Uri.parse('http://a.test/x')),
        const NotesSpan(').'),
      ]);
    });

    test('only web addresses are links; any other target keeps its words and loses the link', () {
      final notes = ReleaseNotes.parse(
        '[run it](javascript:alert(1)) [file](file:///etc/passwd) [app](kubedesk://open) '
        '[odd](https://) [fine](https://example.com)',
      );
      final spans = notes.blocks.single.spans;
      expect(spans.where((span) => span.href != null).map((span) => span.text), ['fine']);
      expect(notes.blocks.single.plainText, contains('run it'));
      expect(notes.blocks.single.plainText, contains('file'));
    });

    test('empty and white-space text has nothing in it', () {
      expect(ReleaseNotes.parse('').isEmpty, isTrue);
      expect(ReleaseNotes.parse(' \n\t\n  ').isEmpty, isTrue);
      expect(ReleaseNotes.parse('\r\n\r\n').summary(), '');
    });

    test('lines end the same way whatever system wrote them', () {
      expect(
        ReleaseNotes.parse('a\r\nb\rc\nd').blocks.map((b) => b.plainText),
        ['a', 'b', 'c', 'd'],
      );
    });
  });

  group('the part that is shown first', () {
    final notes = ReleaseNotes.parse(
      '## One\n- a\n- b\n## Two\n- c\n- d\n## Three\n- e',
    );

    test('takes entries, and the headings above them', () {
      final preview = notes.preview(3);
      expect(preview.blocks.map((b) => b.plainText), ['One', 'a', 'b', 'Two', 'c']);
      expect(preview.itemCount, 3);
    });

    test('leaves out a heading that no entry of is shown', () {
      final preview = notes.preview(4);
      expect(preview.blocks.map((b) => b.plainText), ['One', 'a', 'b', 'Two', 'c', 'd']);
      expect(notes.preview(2).blocks.map((b) => b.plainText), ['One', 'a', 'b']);
    });

    test('is the whole text when it is short', () {
      expect(notes.preview(20).blocks.length, notes.blocks.length);
      expect(notes.preview(20).itemCount, notes.itemCount);
    });

    test('stops early when the lines are long, but always keeps the first', () {
      final long = ReleaseNotes.parse('${'x' * 200}\n${'y' * 200}\nz');
      expect(long.preview(3).itemCount, 1);
      expect(ReleaseNotes.parse('${'x' * 500}\nz').preview(3).itemCount, 1);
      expect(long.preview(3, characters: 1000).itemCount, 3);
    });

    test('a heading-only text previews as nothing', () {
      expect(ReleaseNotes.parse('# Only\n## Titles').preview(3).isEmpty, isTrue);
    });
  });

  group('the one-line summary', () {
    test('joins the first entries without the full stop and the markup', () {
      final notes = ReleaseNotes.parse(
        '## Highlights\n- **Faster** reconnects.\n- Fixes [a crash](https://example.com).\n- More',
      );
      expect(notes.summary(), 'Faster reconnects · Fixes a crash');
      expect(notes.summary(items: 3), 'Faster reconnects · Fixes a crash · More');
      expect(notes.summary(items: 1), 'Faster reconnects');
    });

    test('a text of headings only gives the headings', () {
      expect(ReleaseNotes.parse('# One\n# Two\n# Three').summary(), 'One · Two');
    });

    test('keeps the sentences of Chinese notes whole, minus the closing mark', () {
      expect(ReleaseNotes.parse('- 重连更快。\n- 修复崩溃；').summary(), '重连更快 · 修复崩溃');
    });
  });

  group('the view', () {
    Future<void> pumpView(
      WidgetTester tester,
      String text, {
      bool dense = false,
      Brightness brightness = Brightness.light,
      Size size = const Size(520, 600),
    }) async {
      setTestSize(tester, size);
      await tester.pumpWidget(
        harness(
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ReleaseNotesView(notes: ReleaseNotes.parse(text), dense: dense),
          ),
          brightness: brightness,
        ),
      );
    }

    testWidgets('shows headings, bullets, numbers and plain lines without any markup', (
      tester,
    ) async {
      await pumpView(
        tester,
        '# Big\n## Medium\n### Small\n- bullet\n  - nested bullet\n1. numbered\nplain line',
      );
      for (final text in ['Big', 'Medium', 'Small', 'bullet', 'nested bullet', 'numbered']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.text('plain line'), findsOneWidget);
      expect(find.text('1.'), findsOneWidget);
      expect(find.textContaining('#'), findsNothing);
      // The nested bullet sits to the right of the one above it.
      expect(
        tester.getTopLeft(find.text('nested bullet')).dx,
        greaterThan(tester.getTopLeft(find.text('bullet')).dx),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('bold runs are bold', (tester) async {
      await pumpView(tester, 'A **strong** word');
      final paragraph = tester.widget<RichText>(find.byType(RichText).first);
      final spans = <TextSpan>[];
      paragraph.text.visitChildren((span) {
        if (span is TextSpan && span.text != null) spans.add(span);
        return true;
      });
      expect(spans.singleWhere((s) => s.text == 'strong').style?.fontWeight, FontWeight.w700);
      expect(spans.singleWhere((s) => s.text == 'A ').style?.fontWeight, isNull);
    });

    testWidgets('a link opens in the system browser', (tester) async {
      final opened = <Uri>[];
      final old = linkOpener;
      linkOpener = (url) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => linkOpener = old);
      await pumpView(tester, '- Read the [guide](https://example.com/guide) now');
      await tester.tapOnText(find.textRange.ofSubstring('guide'));
      await tester.pump();
      expect(opened, [Uri.parse('https://example.com/guide')]);
      // A tap on the words around it opens nothing.
      await tester.tapOnText(find.textRange.ofSubstring('Read'));
      await tester.pump();
      expect(opened, hasLength(1));
    });

    testWidgets('a bare address is a link as well', (tester) async {
      final opened = <Uri>[];
      final old = linkOpener;
      linkOpener = (url) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => linkOpener = old);
      await pumpView(tester, 'Details at https://example.com/changes.');
      await tester.tapOnText(find.textRange.ofSubstring('https://example.com/changes'));
      await tester.pump();
      expect(opened, [Uri.parse('https://example.com/changes')]);
    });

    testWidgets('a link that cannot be opened says where it goes', (tester) async {
      final old = linkOpener;
      linkOpener = (url) async => false;
      addTearDown(() => linkOpener = old);
      await pumpView(tester, '[guide](https://example.com/guide)');
      await tester.tapOnText(find.textRange.ofSubstring('guide'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Couldn’t open the browser. The link is https://example.com/guide'),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 4));
    });

    testWidgets('long lines wrap inside a narrow window, in the dark too', (tester) async {
      await pumpView(
        tester,
        '## ${'Heading ' * 12}\n- ${'A very long entry that goes on and on. ' * 6}\n1. ${'Numbered ' * 20}',
        brightness: Brightness.dark,
        size: const Size(280, 600),
        dense: true,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
