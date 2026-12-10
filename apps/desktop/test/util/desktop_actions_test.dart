import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/util/desktop_process.dart';
import 'package:kubedesk_desktop/util/open_link.dart';
import 'package:kubedesk_desktop/util/reveal_in_folder.dart';

void main() {
  late Directory directory;
  late List<(String, List<String>)> calls;
  late int result;
  late bool hasFileManagerService;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('desktop-utils-');
    calls = [];
    result = 0;
    hasFileManagerService = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    desktopProcess = (executable, arguments) async {
      calls.add((executable, arguments));
      if (!hasFileManagerService && executable == 'gdbus') {
        throw const ProcessException('gdbus', []);
      }
      return ProcessResult(1, result, '', '');
    };
  });

  tearDown(() {
    desktopProcess = Process.run;
    debugDefaultTargetPlatformOverride = null;
    directory.deleteSync(recursive: true);
  });

  test('opens HTTP links through xdg-open and rejects other schemes', () async {
    final url = Uri.parse('https://example.com/path?q=a%20b&next=test');
    expect(await openLink(url), isTrue);
    expect(await openLink(Uri.file('/tmp/example')), isFalse);
    expect(calls.single.$1, 'xdg-open');
    expect(calls.single.$2, [url.toString()]);

    result = 1;
    expect(await openLink(url), isFalse);
  });

  test('selects an existing file through FileManager1 with a URI argument', () async {
    final file = File('${directory.path}/file with a quote \' and ü.png')..createSync();
    expect(canRevealInFolder, isTrue);
    expect(await revealInFolder(file.path), isTrue);
    expect(calls.single.$1, 'gdbus');
    expect(calls.single.$2, contains('org.freedesktop.FileManager1.ShowItems'));
    expect(jsonDecode(calls.single.$2[calls.single.$2.length - 2]), [file.uri.toString()]);
  });

  test('opens the parent folder if the file does not exist', () async {
    expect(await revealInFolder('${directory.path}/missing'), isTrue);
    expect(calls.single.$1, 'xdg-open');
    expect(calls.single.$2, [directory.path]);
  });

  test('opens the parent folder when ShowItems fails or gdbus is missing', () async {
    final file = File('${directory.path}/example')..createSync();
    result = 1;
    expect(await revealInFolder(file.path), isFalse);
    expect(calls.map((call) => call.$1), ['gdbus', 'xdg-open']);
    expect(calls.last.$2, [directory.path]);

    calls.clear();
    result = 0;
    hasFileManagerService = false;
    expect(await revealInFolder(file.path), isTrue);
    expect(calls.map((call) => call.$1), ['gdbus', 'xdg-open']);
    expect(calls.last.$2, [directory.path]);
  });
}
