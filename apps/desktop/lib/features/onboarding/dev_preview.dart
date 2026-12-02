// Development entry that shows the first-run wizard, the permission guide or
// the settings page inside the real window shell, with the mock client. It is
// not used by the application. Run with
//   flutter run -d macos -t lib/features/onboarding/dev_preview.dart
// and tune it with environment variables:
//   KD_PREVIEW_VIEW=onboarding|settings|permissions
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_PLATFORM=macos|windows
//   KD_PREVIEW_STEP=server|verify|http|permissions   (onboarding only: drive the
//       wizard to that step by calling the widgets, no pointer events needed)
//   KD_PREVIEW_SCROLL=<text>   (settings only: scroll the section that holds
//       the widget showing that localised text into view)
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../shell/settings_controller.dart';
import '../../windowing/multi_view_app.dart';
import '../../windowing/workspace.dart';
import '../settings/settings_page.dart';
import 'onboarding_page.dart';
import 'permission_guide.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final view = env['KD_PREVIEW_VIEW'] ?? 'onboarding';
  final platform = env['KD_PREVIEW_PLATFORM'] == 'windows'
      ? DevicePlatform.windows
      : DevicePlatform.macos;
  final client = MockKubeDeskClient(
    options: MockOptions(
      platform: platform,
      stepDelay: const Duration(milliseconds: 40),
      initialSettings: view == 'onboarding'
          ? const AppSettings()
          : const AppSettings(serverAddress: 'https://relay.example.com'),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  await SettingsController.instance.update(
    (s) => s.copyWith(
      theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
      language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
    ),
  );
  if (view == 'settings') {
    await client.setFixedPassword('already-set');
  }

  Workspace.instance = Workspace();
  await Workspace.instance.init();
  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      homeBuilder: (context) => _Preview(view: view),
    ),
  );
}

class _Preview extends StatefulWidget {
  const _Preview({required this.view});

  final String view;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  @override
  void initState() {
    super.initState();
    unawaited(_script());
  }

  Future<void> _script() async {
    final env = Platform.environment;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (widget.view == 'onboarding') {
      final step = env['KD_PREVIEW_STEP'] ?? 'server';
      if (step == 'server') return;
      _type(step == 'http' ? 'http://192.0.2.10' : 'relay.example.com');
      await _settle();
      _press<FilledButton>();
      await _settle();
      if (step == 'permissions') {
        _press<FilledButton>();
        await _settle();
      }
    } else if (widget.view == 'settings') {
      final text = env['KD_PREVIEW_SCROLL'];
      if (text != null) {
        final e = _findElement(
          (e) => e.widget is Text && (e.widget as Text).data == text,
        );
        if (e != null) {
          await Scrollable.ensureVisible(e, alignment: 0.1);
        }
      }
    }
  }

  Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 900));

  static Element? _findElement(bool Function(Element) test) {
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      if (test(e)) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  void _type(String text) {
    final e = _findElement((e) => e.widget is EditableText);
    (e?.widget as EditableText?)?.controller.text = text;
  }

  void _press<T extends ButtonStyleButton>() {
    final e = _findElement((e) => e.widget is T);
    (e?.widget as T?)?.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) => switch (widget.view) {
    'settings' => SettingsPage(onBack: () {}),
    'permissions' => const Scaffold(
      body: Padding(padding: EdgeInsets.all(32), child: PermissionGuide()),
    ),
    _ => OnboardingPage(onFinished: () {}, onSkip: () {}),
  };
}
