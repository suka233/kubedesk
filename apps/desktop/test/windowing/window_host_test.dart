import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the auxiliary window passes its minimization preference to the runner',
    () async {
      const channel = MethodChannel('kubedesk/windows');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final options = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'createWindow') return null;
        options.add((call.arguments as Map<Object?, Object?>)['minimizable']);
        return {'viewId': options.length};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final workspace = Workspace(host: NativeWindowHost());
      await workspace.openAuxWindow(
        title: 'Confirm',
        size: const Size(300, 200),
        builder: (_) => const SizedBox(),
      );
      await workspace.openAuxWindow(
        title: 'In control',
        size: const Size(300, 200),
        minimizable: true,
        builder: (_) => const SizedBox(),
      );
      expect(options, [false, true]);
    },
  );
}
