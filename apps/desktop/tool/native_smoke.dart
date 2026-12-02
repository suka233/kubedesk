import 'dart:async';
import 'dart:io';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_texture/kd_texture.dart';

import 'package:kubedesk_desktop/main.dart' as desktop;
import 'package:kubedesk_desktop/windowing/workspace.dart';

void check(bool value, String message) {
  if (!value) throw StateError(message);
  // ignore: avoid_print
  print('NATIVE_SMOKE PASS $message');
}

Future<void> main() async {
  final peer = Platform.environment['KD_SMOKE_PEER'];
  if (peer == null) {
    throw StateError('Set KD_SMOKE_PEER to a local test device');
  }
  await desktop.launchDesktop(
    initialConnection: ConnectRequest(
      peerId: peer,
      password: Platform.environment['KD_SMOKE_PASSWORD'],
    ),
  );
  final workspace = Workspace.instance;
  final tab = workspace.mainWindow.sessionTabs.single;
  final session = tab.session!;
  final originalTexture = session.textureId;
  check(
    originalTexture != null && session.frames == null && session.latestFrame == null,
    'native texture without Dart images',
  );
  session.sendMouseMove(80, 60);
  session.sendMouseButton(MouseButton.left, true);
  session.sendMouseButton(MouseButton.left, false);
  session.sendKey(0x70004, true);
  session.sendKey(0x70004, false);
  session.sendText('native input check');
  session.sendMouseWheel(0, 1, pixels: false);
  await session.releaseAllKeys();
  await session.selectDisplay(session.currentDisplays.first.id);
  await session.setQuality(QualityPreset.balanced);
  await session.setViewOnly(true);
  await session.setViewOnly(false);
  check(!session.viewOnly, 'ordered input and view-only operations');
  final echo = session.chat.changes.firstWhere(
    (messages) => messages.any(
      (message) => !message.fromMe && message.text == 'native chat check',
    ),
  );
  await session.chat.send('native chat check');
  await echo.timeout(const Duration(seconds: 10));
  check(true, 'encrypted chat echo');
  final directory = Directory(Platform.environment['KD_SMOKE_LOCAL_DIR']!);
  await directory.create(recursive: true);
  final home = Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME']!;
  final relative = directory.absolute.path
      .substring(home.length + 1)
      .replaceAll(Platform.pathSeparator, '/');
  final source = File('${directory.path}/native-upload.txt');
  await source.writeAsString('native file round trip');
  final remote = await session.files.remoteHome();
  Future<void> completed(TransferJob job) async {
    final current = session.files.currentJobs
        .where((j) => j.id == job.id && !j.isActive)
        .firstOrNull;
    if (current != null) {
      check(current.state == TransferState.done, 'file job completed');
      return;
    }
    final jobs = await session.files.jobs
        .firstWhere((jobs) => jobs.any((j) => j.id == job.id && !j.isActive))
        .timeout(const Duration(seconds: 30));
    check(jobs.firstWhere((j) => j.id == job.id).state == TransferState.done, 'file job completed');
  }

  await completed(
    await session.files.upload(
      ['$relative/native-upload.txt'],
      remote,
      policy: ConflictPolicy.overwrite,
    ),
  );
  check(
    (await session.files.listRemote(remote)).any((e) => e.name == 'native-upload.txt'),
    'uploaded file listed',
  );
  final output = Directory('${directory.path}/download');
  await output.create();
  final remoteFile = remote.endsWith('/')
      ? '${remote}native-upload.txt'
      : '$remote/native-upload.txt';
  await completed(
    await session.files.download(
      [remoteFile],
      '$relative/download',
      policy: ConflictPolicy.overwrite,
    ),
  );
  check(
    await File('${output.path}/native-upload.txt').readAsString() == 'native file round trip',
    'file upload/download contents match',
  );
  await Future<void>.delayed(const Duration(seconds: 8));
  final before = await KdTexture.diagnostics();
  check(
    (before['consumed']! as int) >= 30,
    'native raster consumes moving frames',
  );
  // ignore: avoid_print
  print('NATIVE_SMOKE HOLD main texture=$originalTexture diagnostics=$before');
  await Future<void>.delayed(const Duration(seconds: 8));
  final detached = await workspace.detachTab(tab.id);
  check(detached != null, 'single-engine session window created');
  check(
    identical(tab.session, session) && session.textureId == originalTexture,
    'same session and texture after detach',
  );
  await Future<void>.delayed(const Duration(seconds: 5));
  final after = await KdTexture.diagnostics();
  check(
    (after['consumed']! as int) > (before['consumed']! as int),
    'texture continues in another view',
  );
  // ignore: avoid_print
  print('NATIVE_SMOKE HOLD detached diagnostics=$after');
  await Future<void>.delayed(const Duration(seconds: 8));
  await workspace.moveTab(tab.id, workspace.mainWindow.viewId);
  check(session.textureId == originalTexture, 'texture retained after merge');
  await session.close();
  check(
    (await KdTexture.diagnostics())['textures'] == 0,
    'texture released after close',
  );
  await (KubeDeskClient.instance as NativeKubeDeskClient).dispose();
  // ignore: avoid_print
  print('NATIVE_SMOKE COMPLETE');
  await workspace.host.quit();
}
