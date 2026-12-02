// Debug-only preview of the file manager and the chat panel with the mock
// client. Not referenced by the application; run it with
//   flutter run -d macos -t lib/features/files/dev_preview.dart
// Environment switches (read at start): KD_PREVIEW_THEME=light|dark,
// KD_PREVIEW_VIEW=files|chat|both, KD_PREVIEW_SCENARIO=none|queue|conflict,
// KD_PREVIEW_LANG=en|zh, KD_PREVIEW_CLICKS=1 (scripted selection and hover).
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../chat/chat_panel.dart';
import 'file_manager.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final client = MockKubeDeskClient();
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  final session = await client.connect(const ConnectRequest(peerId: 'demo'));
  await _scenario(session, env['KD_PREVIEW_SCENARIO'] ?? 'none');
  // The macOS runner hosts the window as an additional view of the engine, so
  // every view the engine reports gets the preview.
  if (env['KD_PREVIEW_CLICKS'] == '1') {
    unawaited(_scriptedClicks());
  }
  runWidget(
    _Views(
      child: _Preview(
        session: session,
        dark: env['KD_PREVIEW_THEME'] == 'dark',
        view: env['KD_PREVIEW_VIEW'] ?? 'both',
        zh: env['KD_PREVIEW_LANG'] == 'zh',
      ),
    ),
  );
}

/// Injects pointer events so that a screenshot can show selection, hover and
/// the focus ring without anybody touching the mouse. Positions assume the
/// default 1100 x 720 window with both panes and the chat visible.
Future<void> _scriptedClicks() async {
  await Future<void>.delayed(const Duration(seconds: 3));
  final views = WidgetsBinding.instance.platformDispatcher.views.toList();
  debugPrint(
    'preview views: ${views.map((v) => v.viewId).toList()} sizes ${views.map((v) => v.physicalSize).toList()}',
  );
  final id = views.last.viewId;
  var t = 0;
  Duration stamp() => Duration(milliseconds: t += 120);
  void send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  Future<void> click(Offset p) async {
    send(
      PointerHoverEvent(
        viewId: id,
        timeStamp: stamp(),
        position: p,
        kind: PointerDeviceKind.mouse,
      ),
    );
    send(
      PointerDownEvent(
        viewId: id,
        timeStamp: stamp(),
        position: p,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    send(
      PointerUpEvent(
        viewId: id,
        timeStamp: stamp(),
        position: p,
        kind: PointerDeviceKind.mouse,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }

  send(
    PointerAddedEvent(
      viewId: id,
      timeStamp: stamp(),
      position: const Offset(300, 300),
      kind: PointerDeviceKind.mouse,
    ),
  );
  await click(const Offset(110, 209));
  await click(const Offset(500, 337));
  debugPrint(
    'preview focus: ${FocusManager.instance.primaryFocus?.debugLabel}',
  );
  send(
    PointerHoverEvent(
      viewId: id,
      timeStamp: stamp(),
      position: const Offset(500, 241),
      kind: PointerDeviceKind.mouse,
    ),
  );
}

class _Views extends StatefulWidget {
  const _Views({required this.child});

  final Widget child;

  @override
  State<_Views> createState() => _ViewsState();
}

class _ViewsState extends State<_Views> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => setState(() {});

  @override
  Widget build(BuildContext context) => ViewCollection(
    views: [
      for (final v in WidgetsBinding.instance.platformDispatcher.views)
        View(view: v, child: widget.child),
    ],
  );
}

Future<void> _scenario(RemoteSession session, String name) async {
  final files = session.files;
  final home = await files.localHome();
  String local(String rel) =>
      '$home${files.localSeparator}${rel.replaceAll('/', files.localSeparator)}';
  final remoteHome = await files.remoteHome();
  switch (name) {
    case 'queue':
      final a = await files.upload([
        local('Downloads/archive.zip'),
      ], remoteHome);
      await files.upload([local('Downloads/screen recording.mov')], remoteHome);
      await files.upload([
        local('Documents/Quarterly report.xlsx'),
      ], remoteHome);
      await files.download([
        '$remoteHome${files.remoteSeparator}Pictures',
      ], home);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await files.pause(a.id);
    case 'conflict':
      await files.upload([local('welcome.txt')], remoteHome);
  }
  final chat = session as MockRemoteSession;
  chat.simulateRemoteChat(
    'Hi! Could you drop the quarterly report on my desktop?',
  );
  await session.chat.send('Sure, uploading it now.');
  chat.simulateRemoteChat(
    'Thanks. Also please check the share folder, the path is easy to miss and sometimes long enough to wrap onto several lines.',
  );
}

class _Preview extends StatelessWidget {
  const _Preview({
    required this.session,
    required this.dark,
    required this.view,
    required this.zh,
  });

  final RemoteSession session;
  final bool dark;
  final String view;
  final bool zh;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: KdTheme.light(),
      darkTheme: KdTheme.dark(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      locale: zh ? const Locale('zh') : const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) => Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 28),
            child: Row(
              children: [
                if (view != 'chat') Expanded(child: FileManagerPanel(session: session)),
                if (view == 'both') VerticalDivider(width: 1, color: context.kd.outline),
                if (view != 'files')
                  SizedBox(
                    width: view == 'chat' ? 420 : 340,
                    child: ChatPanel(chat: session.chat),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
