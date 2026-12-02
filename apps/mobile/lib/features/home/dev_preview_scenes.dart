// Scripted scenes of the home page for the debug preview entry (the application
// never imports this file): suggestions under the ID field, the actions sheet of
// a recent connection, the alias sheet, the address book flow and the address
// book page (book, book-out, book-actions, book-sheet, book-picker).
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// Scene names handled by [playHomeScene].
const homeScenes = {
  'connect-candidates',
  'connect-duplicates',
  'connect-notfound',
  'recent-list',
  'recent-actions',
  'recent-alias',
  'recent-addbook',
  'recent-addbook-signin',
  'recent-addbook-none',
  'book',
  'book-out',
  'book-actions',
  'book-sheet',
  'book-picker',
};

Element? _find(bool Function(Widget w) test) {
  Element? found;
  void visit(Element e) {
    if (found != null) return;
    if (test(e.widget)) {
      found = e;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

Element? _byKey(String key) => _find((w) => w.key == ValueKey<String>(key));

Future<void> _wait([int ms = 500]) => Future<void>.delayed(Duration(milliseconds: ms));

/// The element with [key], once it exists.
Future<Element?> _until(String key, {int ms = 10000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    final element = _byKey(key);
    if (element != null) return element;
    await _wait(100);
  }
  return null;
}

/// Taps the middle of [element] like a finger would, once it stopped moving
/// (a scroll or a sheet animation may still be running).
Future<void> _press(Element? element, [int after = 600]) async {
  Offset? last;
  for (var i = 0; i < 60; i++) {
    final box = element?.renderObject;
    if (box is RenderBox && box.attached && box.hasSize) {
      final at = box.localToGlobal(box.size.center(Offset.zero));
      if (last != null && (at - last).distance < 0.5) {
        final binding = GestureBinding.instance;
        binding.handlePointerEvent(PointerDownEvent(position: at));
        await _wait(60);
        binding.handlePointerEvent(PointerUpEvent(position: at));
        await _wait(after);
        return;
      }
      last = at;
    }
    await _wait(200);
  }
}

Future<void> _tap(String key) async => _press(await _until(key));

Future<void> _tapMore(String peerId) async {
  Element? button;
  void visit(Element e) {
    if (button != null) return;
    final w = e.widget;
    if (w is Icon && w.icon == Icons.more_horiz_rounded) {
      button = e;
      return;
    }
    e.visitChildren(visit);
  }

  (await _until('recent-$peerId'))?.visitChildren(visit);
  await _press(button);
}

/// Types [text] into the field with [key] and focuses it.
Future<void> _type(String text, {String key = 'connect-id'}) async {
  final field = (await _until(key))?.widget;
  if (field is! TextField) return;
  field.focusNode?.requestFocus();
  field.controller!.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  // The mock account answers after its simulated delays.
  await _wait(key == 'connect-id' ? 2600 : 600);
}

/// Presses the "more" button of the address book entry with [key].
Future<void> _tapEntryMore(String key) async {
  Element? button;
  void visit(Element e) {
    if (button != null) return;
    final w = e.widget;
    if (w is Icon && w.icon == Icons.more_horiz_rounded) {
      button = e;
      return;
    }
    e.visitChildren(visit);
  }

  (await _until(key))?.visitChildren(visit);
  await _press(button);
}

Future<void> _showRecents(String peerId) async {
  final row = await _until('recent-$peerId');
  if (row == null) return;
  unawaited(
    Scrollable.ensureVisible(row, alignment: 0.35, duration: const Duration(milliseconds: 250)),
  );
  await _wait(600);
}

/// Scrolls the element with [key] into view.
Future<void> _showKey(String key) async {
  final element = await _until(key);
  if (element == null) return;
  unawaited(
    Scrollable.ensureVisible(element, alignment: 0.3, duration: const Duration(milliseconds: 250)),
  );
  await _wait(500);
}

/// Opens the address book page from the button of "My devices".
Future<void> _openBook() async {
  await _showKey('address-book-link');
  await _tap('address-book-link');
}

/// Plays [scene] on the home page of the running preview, then logs
/// `KD_SCENE_READY` so a screenshot script knows when to capture.
Future<void> playHomeScene(String scene, MockKubeDeskClient client) async {
  await _play(scene, client);
  await _wait(800);
  debugPrint('KD_SCENE_READY $scene');
}

Future<void> _play(String scene, MockKubeDeskClient client) async {
  switch (scene) {
    case 'connect-candidates':
      await client.setRecentAlias('mac-mini', 'Living room Mac');
      await client.setRecentAlias('design-imac', 'Mac studio');
      await _type('mac');
    case 'connect-duplicates':
      await client.setRecentAlias('build-box', 'Dev');
      await client.setRecentAlias('front-desk', 'Dev');
      await _type('dev');
      await _tap('connect-button');
    case 'connect-notfound':
      await _type('Nonexistent box');
      await _tap('connect-button');
    case 'recent-list' || 'recent-actions' || 'recent-alias':
      await client.setRecentAlias('mac-mini', 'Living room Mac');
      await client.setRecentPinned('design-imac', true);
      await client.setRecentPinned('mac-mini', true);
      await _wait(400);
      await _showRecents('design-imac');
      if (scene == 'recent-list') return;
      await _tapMore('mac-mini');
      await _until('action-alias');
      if (scene == 'recent-actions') return;
      await _tap('action-alias');
      await _type('Dad\'s Mac', key: 'alias-field');
    case 'recent-addbook' || 'recent-addbook-signin' || 'recent-addbook-none':
      if (scene == 'recent-addbook-signin') client.signedInAccount = null;
      if (scene == 'recent-addbook-none') {
        for (final book in await client.addressBooks()) {
          await client.deleteAddressBook(book.id);
        }
      }
      await _wait(400);
      await _showRecents('build-box');
      await _tapMore('build-box');
      await _tap('action-add-book');
      // The books are listed once loaded; the other two sheets show at once.
      await _until(switch (scene) {
        'recent-addbook-signin' => 'book-sign-in',
        'recent-addbook-none' => 'book-new-name',
        _ => 'book-book-1',
      });
      await _wait(600);
    case 'book' || 'book-out' || 'book-actions' || 'book-sheet' || 'book-picker':
      if (scene == 'book-out') {
        client.signedInAccount = null;
      } else {
        // A device the server cannot tell the state of: no dot and no word.
        final zh = client.options.initialSettings.language == LanguageSetting.zh;
        await client.addEntry('book-1', deviceId: 'lab-nas-07', alias: zh ? '实验室 NAS' : 'Lab NAS');
      }
      await _wait(400);
      await _openBook();
      if (scene == 'book-out') {
        await _until('book-sign-in');
        return;
      }
      await _until('entry-entry-1');
      await _wait(800);
      switch (scene) {
        case 'book-actions':
          await _tapEntryMore('entry-entry-1');
          await _until('entry-alias');
        case 'book-sheet':
          await _tap('book-bar');
          await _until('book-book-2');
        case 'book-picker':
          await _tap('book-add-recent');
          await _until('pick-mac-mini');
          await _tap('pick-mac-mini');
          await _tap('pick-front-desk');
      }
      await _wait(600);
  }
}
