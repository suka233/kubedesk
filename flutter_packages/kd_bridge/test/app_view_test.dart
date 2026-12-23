import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/native/native_app_view.dart';

const size = MatchWindowSize(
  width: 1280,
  height: 720,
  hiDpi: false,
  maxWidth: 1920,
  maxHeight: 1080,
);

MockRemoteSession viewer([MockOptions? options]) => MockRemoteSession(
  options: options ?? const MockOptions.test(remoteVirtualDisplays: true),
  sessionId: 'one',
  peerId: 'example',
  peerName: 'Example Mac',
  peerPlatform: DevicePlatform.macos,
);

Matcher errorCode(String code) => isA<KdError>().having((error) => error.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the JSON the native session speaks', () {
    test('lists windows, opens a selection and receives scoped inventory updates', () async {
      final requests = <Map<String, Object?>>[];
      final catalog = {
        'can_open_new_window': true,
        'windows': [
          {'window_id': 42, 'title': 'Two', 'frontmost': true, 'thumbnail_png': 'AQID'},
          {'window_id': 43, 'title': 'Three', 'frontmost': false},
        ],
      };
      final app = NativeAppView((request) async {
        requests.add(request);
        return switch (request['kind']) {
          'list_app_view_choices' => catalog,
          'start_app_view' => {
            'id': 3,
            'app_view_id': 7,
            'width': 1280,
            'height': 720,
            'hi_dpi': false,
            'app_name': 'Editor',
          },
          _ => null,
        };
      });
      addTearDown(app.dispose);
      final listed = await app.listChoices(2);
      expect(listed.canOpenNewWindow, isTrue);
      expect(listed.windows.first.thumbnailPng, [1, 2, 3]);
      expect(listed.windows.last.thumbnailPng, isNull);
      final view = await app.start(
        'start_app_view',
        2,
        size,
        selection: AppViewWindowSelection.windows([42]),
      );
      await app.openWindows(view.appViewId, const AppViewWindowSelection.newWindow());
      expect(requests[0], {'kind': 'list_app_view_choices', 'app_id': 2});
      expect(requests[1]['window_selection'], {
        'window_ids': [42],
      });
      expect(requests[2], {
        'kind': 'open_app_view_windows',
        'app_view_id': 7,
        'window_selection': {'new_window': true},
      });
      app.receive(
        jsonEncode({
          'supported': true,
          'multi_supported': true,
          'window_choice_supported': true,
          'window_catalogs': {'7': catalog},
        }),
      );
      expect(app.state.forView(7).windowChoiceSupported, isTrue);
      expect(app.state.forView(7).windowCatalogs[7]?.windows.first.title, 'Two');
      app.receive('{"supported":true}');
      expect(app.state.windowChoiceSupported, isFalse);
      expect(app.state.windowCatalogs, isEmpty);
    });

    test('takes the state event, with the key mapping and a reminder', () async {
      final app = NativeAppView((_) async => null);
      final states = <AppViewState>[];
      app.changes.listen(states.add);
      app.receive(
        jsonEncode({
          'supported': true,
          'available': true,
          'display': {
            'id': 3,
            'width': 1920,
            'height': 1080,
            'hi_dpi': false,
            'app_name': 'Chrome',
          },
          'unavailable_code': null,
          'failure_code': null,
          'occupant_participant_id': null,
          'taken_over_by_participant_id': null,
          'end_reason': null,
          'subscribed_display_ids': [1, 3],
          'key_mapping': {'applies': true, 'enabled': true, 'default': false},
          'notice': {
            'kind': 'system_window',
            'app_name': 'Chrome',
            'owner': 'SecurityAgent',
            'seq': 12,
          },
        }),
      );
      await Future<void>.value();
      final state = states.single;
      expect(state.active, isTrue);
      expect(
        state.display,
        const AppViewDisplay(id: 3, width: 1920, height: 1080, hiDpi: false, appName: 'Chrome'),
      );
      expect(
        state.keyMapping,
        const AppViewKeyMapping(applies: true, enabled: true, defaultEnabled: false),
      );
      expect(state.notice?.kind, AppViewNoticeKind.systemWindow);
      expect(state.notice?.seq, 12);
      // The reminder is about whoever owns the window, not the app on the screen.
      expect(state.notice?.appName, 'Chrome');
      expect(state.notice?.owner, 'SecurityAgent');
      expect(state.notice?.subject, 'SecurityAgent');
    });

    test('a reminder is about its owner, and says nothing of the app of the screen', () {
      const named = AppViewNotice(
        kind: AppViewNoticeKind.foregroundChanged,
        seq: 1,
        appName: 'Google Chrome',
        owner: 'Finder',
      );
      expect(named.subject, 'Finder');
      for (final owner in <String?>[null, '']) {
        final unnamed = AppViewNotice(
          kind: AppViewNoticeKind.foregroundChanged,
          seq: 2,
          appName: 'Google Chrome',
          owner: owner,
        );
        expect(unnamed.subject, isNull, reason: 'owner: $owner');
      }
    });

    test('an older host leaves the new fields out', () {
      final app = NativeAppView((_) async => null);
      app.receive(
        jsonEncode({
          'supported': true,
          'available': false,
          'display': null,
          'unavailable_code': 'app_view_disabled',
          'end_reason': 'app_exited',
        }),
      );
      expect(app.state.keyMapping, isNull);
      expect(app.state.notice, isNull);
      expect(app.state.unavailableCode, 'app_view_disabled');
      expect(app.state.endReason, AppViewEndReason.appExited);
    });

    test('sends the requests the way the host reads them', () async {
      final sent = <Map<String, Object?>>[];
      final app = NativeAppView((request) async {
        sent.add(request);
        return switch (request['kind']) {
          'list_app_view_apps' => {
            'apps': [
              {
                'id': 7,
                'name': 'Browser',
                'running': true,
                'launchable': true,
                'icon_png': base64Encode([1, 2, 3]),
                'identifier': null,
              },
            ],
          },
          'start_app_view' || 'resize_app_view' || 'take_over_app_view' => {
            'id': 3,
            'width': 1280,
            'height': 720,
            'hi_dpi': false,
            'app_name': 'Browser',
          },
          'set_app_view_key_mapping' => {'enabled': false, 'default': true},
          _ => null,
        };
      });
      final apps = await app.listApps();
      expect(apps.single.name, 'Browser');
      expect(apps.single.iconPng, [1, 2, 3]);
      expect((await app.start('start_app_view', 7, size)).id, 3);
      await app.resize(size);
      await app.end();
      await app.focus(3);
      await app.focus(null);
      final mapping = await app.setKeyMapping(false);
      expect(mapping?.enabled, isFalse);
      expect(mapping?.defaultEnabled, isTrue);
      expect(sent[1], {
        'kind': 'start_app_view',
        'app_id': 7,
        'size': {
          'width': 1280,
          'height': 720,
          'hi_dpi': false,
          'max_width': 1920,
          'max_height': 1080,
        },
      });
      expect(sent.map((request) => request['kind']), [
        'list_app_view_apps',
        'start_app_view',
        'resize_app_view',
        'end_app_view',
        'focus_app_view_display',
        'focus_app_view_display',
        'set_app_view_key_mapping',
      ]);
      expect(sent[4]['display_id'], 3);
      expect(sent[5]['display_id'], isNull);
    });
  });

  group('the mock host', () {
    test('opens an application on a screen of its own and gives the screen back', () async {
      final session = viewer();
      addTearDown(session.close);
      final access = session.appViewAccess!;
      expect(access.appViewState.available, isTrue);
      final apps = await access.listAppViewApps();
      expect(apps.any((app) => app.running), isTrue);
      final shown = await access.startAppView(apps.first.id, size);
      expect(shown.appName, apps.first.name);
      expect(
        session.currentDisplays.any((d) => d.id == shown.id && d.kind == RemoteDisplayKind.appView),
        isTrue,
      );
      expect(session.subscribedDisplayIds, contains(shown.id));
      final bigger = await access.resizeAppView(
        const MatchWindowSize(
          width: 2560,
          height: 1440,
          hiDpi: false,
          maxWidth: 3840,
          maxHeight: 2160,
        ),
      );
      expect(bigger.id, isNot(shown.id), reason: 'a size over the limit rebuilds the screen');
      expect(session.subscribedDisplayIds, contains(bigger.id));
      expect(session.subscribedDisplayIds, isNot(contains(shown.id)));
      await access.endAppView();
      expect(access.appViewState.display, isNull);
      expect(access.appViewState.endReason, AppViewEndReason.requested);
      expect(session.currentDisplays.any((d) => d.kind == RemoteDisplayKind.appView), isFalse);
    });

    test('says why it cannot be used', () async {
      final off = viewer(const MockOptions.test());
      addTearDown(off.close);
      expect(off.appViewAccess!.appViewState.unavailableCode, 'app_view_disabled');
      await expectLater(
        off.appViewAccess!.startAppView(1, size),
        throwsA(errorCode('app_view_disabled')),
      );
      final older = viewer(
        const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(supported: false),
        ),
      );
      addTearDown(older.close);
      expect(older.appViewAccess!.appViewState.supported, isFalse);
    });

    test('a phone chooses among the windows of an application', () async {
      MockRemoteSession phone([Map<int, List<AppViewWindowChoice>>? windowChoices]) {
        final session = viewer(
          MockOptions.test(
            platform: DevicePlatform.android,
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(windowChoices: windowChoices),
          ),
        );
        addTearDown(session.close);
        return session;
      }

      expect(phone().appViewAccess!.appViewState.supported, isFalse);
      final session = phone(const {
        1: [
          AppViewWindowChoice(windowId: 11, title: 'Report'),
          AppViewWindowChoice(windowId: 12, title: 'Notes'),
        ],
      });
      final access = session.appViewAccess!;
      expect(access.appViewState.windowChoiceSupported, isTrue);
      expect(access.appViewState.windowsSupported, isFalse);
      final shown = await access.startAppViewSelected(
        1,
        size,
        AppViewWindowSelection.windows([12]),
      );
      expect((await access.listAppViewChoices(1)).windows.map((window) => window.windowId), [
        12,
        11,
      ]);
      await access.openAppViewWindows(shown.appViewId, const AppViewWindowSelection.newWindow());
      expect((await access.listAppViewChoices(1)).windows.first.windowId, 13);
      await session.operateAppViewWindow(0, AppViewWindowAction.quitApplication);
      expect(access.appViewState.endReason, AppViewEndReason.appExited);
    });

    test('an occupied screen can be taken over, and the one who had it is told', () async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(occupantName: 'Other viewer'),
        ),
      );
      addTearDown(client.dispose);
      final session = await client.connect(const ConnectRequest(peerId: 'mac-mini'));
      final access = session.appViewAccess!;
      final occupant = session.collaboration!.state.participants.singleWhere(
        (p) => p.displayName == 'Other viewer',
      );
      expect(access.appViewState.unavailableCode, 'app_view_occupied');
      expect(access.appViewState.occupantParticipantId, occupant.id);
      final shown = await access.takeOverAppView(1, size);
      expect(shown.id, isPositive);
      expect(access.appViewState.occupantParticipantId, isNull);
      (session as MockRemoteSession).simulateAppViewTakenOver(occupant.id);
      expect(access.appViewState.endReason, AppViewEndReason.takenOver);
      expect(access.appViewState.takenOverByParticipantId, occupant.id);
    });

    test('key mapping and reminders follow the screen', () async {
      final session = viewer();
      addTearDown(session.close);
      final access = session.appViewAccess!;
      await access.startAppView(1, size);
      expect(access.appViewState.keyMapping?.enabled, isTrue);
      final mapping = await access.setAppViewKeyMapping(false);
      expect(mapping?.enabled, isFalse);
      session.simulateAppViewNotice(AppViewNoticeKind.inputBlocked, appName: 'Finder');
      expect(access.appViewState.notice?.kind, AppViewNoticeKind.inputBlocked);
      await access.focusAppViewDisplay(access.appViewState.display!.id);
      expect(session.appViewFocusedDisplay, access.appViewState.display!.id);
    });

    test('a host without the focus report answers that it is not valid', () async {
      final session = viewer(
        const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(focusSupported: false),
        ),
      );
      addTearDown(session.close);
      await expectLater(
        session.appViewAccess!.focusAppViewDisplay(1),
        throwsA(errorCode('invalid_argument')),
      );
    });

    test('the host panel shows the screen and ends it', () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final info = client.simulateHostSession(controllerName: 'Alex');
      const shown = AppViewDisplay(
        id: 3,
        width: 1920,
        height: 1080,
        hiDpi: false,
        appName: 'Chrome',
      );
      client.simulateHostAppView(info.sessionId, shown);
      expect(client.currentHostSessions.single.appView, shown);
      await client.hostAppViewAccess!.endHostAppView(info.sessionId);
      expect(client.currentHostSessions.single.appView, isNull);
    });
  });
}
