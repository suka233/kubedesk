import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../features/account/address_book_page.dart';
import '../features/chat/chat_sheet.dart';
import '../features/files/files_page.dart';
import '../features/host/host_entry_page.dart';
import '../features/nearby/cast_send_sheet.dart';
import '../features/nearby/cast_tracker.dart';
import '../features/nearby/nearby_page.dart';
import '../features/scan/scan_page.dart';
import '../features/scan/scanner_backend.dart' show QrScannerBackend;
import '../features/session/open_session.dart';
import '../features/session/open_sessions.dart';
import '../features/session/session_page.dart';
import '../features/settings/settings_page.dart';

/// Navigation entry points shared by the features. Every page is a normal
/// route on the root navigator.
abstract final class AppRoutes {
  static Future<void> openSettings(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));

  static Future<void> openAddressBook(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const AddressBookPage()));

  static Future<void> openNearby(BuildContext context) => openNearbyOn(Navigator.of(context));

  static Future<void> openNearbyOn(NavigatorState navigator) => navigator.push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: nearbyRouteName),
      builder: (_) => const NearbyPage(),
    ),
  );

  /// Opens the scanner. A scanned cast code that prepared a cast for the system broadcast (an
  /// iPhone or iPad) leaves the scanner with that cast; its step is shown here, once the scanner
  /// has gone.
  static Future<void> openScan(
    BuildContext context, {
    ScanIntent intent = ScanIntent.any,
    @visibleForTesting QrScannerBackend Function()? backendFactory,
  }) async {
    final prepared = await Navigator.of(context).push<CastSending>(
      MaterialPageRoute<CastSending>(
        fullscreenDialog: true,
        builder: (_) => ScanPage(intent: intent, backendFactory: backendFactory),
      ),
    );
    if (prepared == null || !context.mounted) return;
    final tracker = CastTracker.maybeOf(context);
    if (tracker != null) {
      await showCastSendSheet(context, tracker: tracker, existing: prepared);
    }
  }

  static Future<void> openHostEntry(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HostEntryPage()));

  /// Adds [session] to the open sessions and shows its remote screen; [request] is how to
  /// connect to it again. Completes when the session page is left. [openApps] starts with the
  /// list of applications.
  static Future<void> openSession(
    BuildContext context,
    RemoteSession session, {
    ConnectRequest? request,
    bool replace = false,
    bool openApps = false,
  }) {
    final open = OpenSessions.instance.add(session, request: request);
    return showSession(context, open, replace: replace, openApps: openApps);
  }

  /// Shows the remote screen of [open]: in the session page that is there already, else in a
  /// new one, which takes the place of the current route with [replace]. A new page starts with
  /// the list of applications with [openApps].
  static Future<void> showSession(
    BuildContext context,
    OpenSession open, {
    bool replace = false,
    bool openApps = false,
  }) {
    final navigator = Navigator.of(context);
    open.appsWanted = openApps;
    OpenSessions.instance.show(open);
    final there = _sessionRoute;
    if (there != null && there.isActive) {
      navigator.popUntil((route) => route == there);
      return there.popped;
    }
    final route = _sessionRoute = MaterialPageRoute<void>(
      settings: const RouteSettings(name: sessionRouteName),
      builder: (_) => const OpenSessionPage(),
    );
    unawaited(replace ? navigator.pushReplacement(route) : navigator.push(route));
    return route.popped;
  }

  static MaterialPageRoute<void>? _sessionRoute;

  /// The file page is an ordinary screen: the system bars come back while it
  /// is open and go away again when the session page is shown.
  static Future<void> openFiles(BuildContext context, RemoteSession session) async {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => FilesPage(session: session)));
    if (context.mounted) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    }
  }

  static Future<void> openChat(BuildContext context, RemoteSession session) =>
      showChatSheet(context, session);

  /// Name of the session route, so that other code can pop back to it.
  static const sessionRouteName = 'session';
}
