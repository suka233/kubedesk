import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// Home directory of the mac-style fake file systems.
final home = MockFileSystem.seeded(MockFsFlavor.mac).home;

MockRemoteSession session({
  String peer = 'mac-mini',
  DevicePlatform platform = DevicePlatform.macos,
  bool hold = false,
}) => MockRemoteSession(
  options: MockOptions.test(holdTransfers: hold),
  sessionId: 'f-1',
  peerId: peer,
  peerName: 'Peer',
  peerPlatform: platform,
);

TransferJob only(FileTransfer f, String id) => f.currentJobs.firstWhere((j) => j.id == id);

void main() {
  group('browsing', () {
    test('homes, separators and sorted listings', () async {
      final s = session();
      final f = s.files;
      expect(await f.localHome(), home);
      expect(await f.remoteHome(), home);
      expect(f.remoteSeparator, '/');
      final entries = await f.listRemote(home);
      final names = entries.map((e) => e.name).toList();
      expect(names, containsAll(['Documents', 'Pictures', 'Downloads', 'Desktop']));
      final firstFile = entries.indexWhere((e) => !e.isDir);
      expect(entries.take(firstFile).every((e) => e.isDir), isTrue);
      final docs = await f.listRemote('$home/Documents');
      expect(docs.map((e) => e.name), contains('项目计划.docx'));
      expect(docs.any((e) => e.name.contains(' ')), isTrue);
      expect(docs.firstWhere((e) => e.name == 'Quarterly report.xlsx').size, greaterThan(0));
      await s.close();
    });

    test('windows peers use backslashes and drive roots', () async {
      final s = session(peer: 'office-pc', platform: DevicePlatform.windows);
      final f = s.files;
      expect(f.remoteSeparator, r'\');
      expect(await f.remoteHome(), r'C:\Users\demo');
      expect((await f.listRemote(r'C:\Users\demo\Documents')).isNotEmpty, isTrue);
      // Forward slashes are accepted as well.
      expect(
        (await f.listRemote(r'C:\Users\demo\Documents'.replaceAll(r'\', '/'))).isNotEmpty,
        isTrue,
      );
      expect((await f.listRemote('')).map((e) => e.name), containsAll(['C:', 'D:']));
      await s.close();
    });

    test('unknown paths throw not_found', () async {
      final s = session();
      for (final call in [
        () => s.files.listRemote('/nope'),
        () => s.files.listLocal('$home/Documents/Quarterly report.xlsx'),
      ]) {
        await expectLater(
          call(),
          throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
        );
      }
      await s.close();
    });

    test('mkdir, rename and remove change the remote tree', () async {
      final s = session();
      final f = s.files;
      await f.mkdirRemote('$home/New folder');
      expect((await f.listRemote(home)).map((e) => e.name), contains('New folder'));
      await expectLater(
        f.mkdirRemote('$home/New folder'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'exists')),
      );
      await f.renameRemote('$home/New folder', '$home/Archive');
      expect((await f.listRemote(home)).map((e) => e.name), containsAll(['Archive']));
      await expectLater(
        f.renameRemote('$home/Archive', '$home/Documents'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'exists')),
      );
      await f.removeRemote('$home/Archive');
      expect((await f.listRemote(home)).map((e) => e.name), isNot(contains('Archive')));
      await expectLater(
        f.removeRemote('$home/Archive'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
      );
      await s.close();
    });
  });

  group('transfers', () {
    test('uploading a file finishes and the remote gains the entry', () async {
      final s = session();
      final f = s.files;
      final job = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      expect(job.state, TransferState.done);
      expect(job.totalBytes, 912);
      expect(job.doneBytes, 912);
      expect(job.direction, TransferDirection.upload);
      expect(job.target, '$home/Documents/todo.txt');
      expect((await f.listRemote('$home/Documents')).map((e) => e.name), contains('todo.txt'));
      await s.close();
    });

    test('folders are copied with everything below them and sized by their content', () async {
      final s = session();
      final f = s.files;
      final job = await f.download(['$home/Desktop/Projects'], '$home/Documents');
      expect(job.state, TransferState.done);
      expect(job.totalBytes, 6204 + 812 + 1950 + 3344);
      final sub = await f.listLocal('$home/Documents/Projects/demo-app/src');
      expect(sub.single.name, 'main.dart');
      await s.close();
    });

    test('a missing source or target fails right away', () async {
      final s = session();
      await expectLater(
        s.files.upload(['/nope'], home),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
      );
      await expectLater(
        s.files.upload(['$home/Desktop/todo.txt'], '/missing-dir'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
      );
      await s.close();
    });

    test('ask policy stops at the conflict, overwrite continues', () async {
      final s = session();
      final f = s.files;
      final first = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      expect(first.state, TransferState.done);
      final second = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      expect(second.state, TransferState.conflict);
      expect(second.conflict!.fileName, 'todo.txt');
      expect(second.conflict!.incomingSize, 912);
      expect(second.conflict!.existingSize, 912);
      await f.resolveConflict(second.id, ConflictPolicy.overwrite);
      expect(only(f, second.id).state, TransferState.done);
      expect(only(f, second.id).conflict, isNull);
      await s.close();
    });

    test('skip counts the file as done without touching the destination', () async {
      final s = session();
      final f = s.files;
      await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      final job = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      await f.resolveConflict(job.id, ConflictPolicy.skip);
      final done = only(f, job.id);
      expect(done.state, TransferState.done);
      expect(done.doneBytes, done.totalBytes);
      await s.close();
    });

    test('rename picks a free "name (1).ext" and keeps the original', () async {
      final s = session();
      final f = s.files;
      await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      final job = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      await f.resolveConflict(job.id, ConflictPolicy.rename);
      var names = (await f.listRemote('$home/Documents')).map((e) => e.name);
      expect(names, containsAll(['todo.txt', 'todo (1).txt']));
      final third = await f.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      await f.resolveConflict(third.id, ConflictPolicy.rename);
      names = (await f.listRemote('$home/Documents')).map((e) => e.name);
      expect(names, contains('todo (2).txt'));
      await s.close();
    });

    test('apply to all answers the remaining conflicts of a folder job', () async {
      final s = session();
      final f = s.files;
      await f.upload(['$home/Desktop/Projects'], '$home/Documents');
      final job = await f.upload(['$home/Desktop/Projects'], '$home/Documents');
      expect(job.state, TransferState.conflict);
      await f.resolveConflict(job.id, ConflictPolicy.skip, applyToAll: true);
      expect(only(f, job.id).state, TransferState.done);
      await s.close();
    });

    test('a policy given up front never asks', () async {
      final s = session();
      final f = s.files;
      await f.upload(['$home/Desktop/Projects'], '$home/Documents');
      final job = await f.upload(
        ['$home/Desktop/Projects'],
        '$home/Documents',
        policy: ConflictPolicy.overwrite,
      );
      expect(job.state, TransferState.done);
      await s.close();
    });

    test('sources with "broken" in the path fail with a network error', () async {
      final s = session();
      final job = await s.files.upload(['$home/Downloads/broken-sync.dat'], '$home/Documents');
      expect(job.state, TransferState.failed);
      expect(job.error, KdErrorCode.network);
      await s.close();
    });

    test('several paths become several jobs; the first one is returned', () async {
      final s = session();
      final job = await s.files.upload(
        ['$home/Desktop/todo.txt', '$home/Documents/Budget 2027.csv'],
        '$home/Pictures',
      );
      expect(s.files.currentJobs, hasLength(2));
      expect(s.files.currentJobs.first.id, job.id);
      expect(s.files.currentJobs.every((j) => j.state == TransferState.done), isTrue);
      await s.close();
    });

    test('jobs stream emits full lists', () async {
      final s = session();
      final lists = <List<TransferJob>>[];
      s.files.jobs.listen(lists.add);
      await s.files.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      await Future<void>.delayed(Duration.zero);
      expect(lists, isNotEmpty);
      expect(lists.last.single.state, TransferState.done);
      await s.close();
    });
  });

  group('transfer control with held transfers', () {
    test('progress, pause, resume, queueing and cancel', () async {
      final s = session(hold: true);
      final f = s.files;
      final a = await f.download(['$home/Downloads/archive.zip'], '$home/Documents');
      final b = await f.download(['$home/Downloads/readme.txt'], '$home/Documents');
      expect(a.state, TransferState.running);
      expect(a.totalBytes, 128450117);
      expect(a.doneBytes, 0);
      expect(b.state, TransferState.queued);

      s.files.debugAdvance(const Duration(seconds: 1));
      final progressed = only(f, a.id);
      expect(progressed.doneBytes, inInclusiveRange(6000000, 12000000));
      expect(progressed.bytesPerSecond, inInclusiveRange(6000000, 12000000));
      expect(progressed.progress, greaterThan(0));
      expect(progressed.state, TransferState.running);

      await f.pause(a.id);
      expect(only(f, a.id).state, TransferState.paused);
      // The queued job takes over while the first one is paused.
      expect(only(f, b.id).state, TransferState.running);
      final frozen = only(f, a.id).doneBytes;
      s.files.debugAdvance(const Duration(seconds: 1));
      expect(only(f, a.id).doneBytes, frozen);
      expect(only(f, b.id).state, TransferState.done);

      await f.resume(a.id);
      expect(only(f, a.id).state, TransferState.running);
      await f.cancel(a.id);
      expect(only(f, a.id).state, TransferState.failed);
      expect(only(f, a.id).error, 'cancelled');
      await s.close();
    });

    test('a held job completes when enough time passes', () async {
      final s = session(hold: true);
      final job = await s.files.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      expect(job.state, TransferState.running);
      s.files.debugAdvance();
      expect(only(s.files, job.id).state, TransferState.done);
      await s.close();
    });
  });
}
