import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'workspace_controller.dart';
import 'workspace_messages.dart';

/// How saving a picture to the phone's photo library ended.
enum PhotoSaveOutcome { saved, denied, noSpace, failed }

/// Puts a picture into the phone's photo library.
abstract interface class PhotoSaver {
  /// [png] is a complete PNG file. Asks for the permission the first time it
  /// is needed (no permission is needed on recent Android versions).
  Future<PhotoSaveOutcome> save(Uint8List png, {required String name});
}

/// The saver of the running app, replaced in tests.
abstract final class WorkspacePhotos {
  static PhotoSaver saver = const GalPhotoSaver();
}

/// Saves through the platform's photo library.
class GalPhotoSaver implements PhotoSaver {
  const GalPhotoSaver();

  @override
  Future<PhotoSaveOutcome> save(Uint8List png, {required String name}) async {
    try {
      if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
        return PhotoSaveOutcome.denied;
      }
      await Gal.putImageBytes(png, name: name);
      return PhotoSaveOutcome.saved;
    } on GalException catch (e) {
      return switch (e.type) {
        GalExceptionType.permissionDenied => PhotoSaveOutcome.denied,
        GalExceptionType.notEnoughSpace => PhotoSaveOutcome.noSpace,
        _ => PhotoSaveOutcome.failed,
      };
    } on Object {
      // No photo library on this platform, or the plugin is missing.
      return PhotoSaveOutcome.failed;
    }
  }
}

/// Where a screenshot of the window goes.
enum ScreenshotDestination { phone, hostClipboard }

/// Asks where the screenshot should go. Without the clipboard option there is
/// no choice to make, so it completes with the phone at once.
Future<ScreenshotDestination?> pickScreenshotDestination(
  BuildContext context, {
  required bool clipboardAvailable,
}) {
  if (!clipboardAvailable) return Future.value(ScreenshotDestination.phone);
  final l = context.l10n;
  return showKdSheet<ScreenshotDestination>(
    context,
    title: l.wsShotTitle,
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      child: KdListGroup(
        children: [
          KdNavRow(
            key: const ValueKey('ws-shot-phone'),
            icon: Icons.photo_library_outlined,
            title: l.wsShotToPhone,
            subtitle: l.wsShotToPhoneHint,
            onTap: () => Navigator.of(context).pop(ScreenshotDestination.phone),
          ),
          KdNavRow(
            key: const ValueKey('ws-shot-clipboard'),
            icon: Icons.content_paste_go_rounded,
            title: l.wsShotToClipboard,
            subtitle: l.wsShotToClipboardHint,
            onTap: () => Navigator.of(context).pop(ScreenshotDestination.hostClipboard),
          ),
        ],
      ),
    ),
  );
}

/// Takes the screenshot of the window now shown and delivers it. [say] shows a
/// short line (a failure, or "saved"); a missing photo permission opens a
/// sheet that explains how to give it.
Future<void> deliverScreenshot(
  BuildContext context, {
  required WorkspaceController controller,
  required ScreenshotDestination destination,
  required void Function(String message) say,
  DateTime Function() now = DateTime.now,
}) async {
  final l = context.l10n;
  final toClipboard = destination == ScreenshotDestination.hostClipboard;
  say(l.wsShotWorking);
  final result = await controller.screenshot(toHostClipboard: toClipboard);
  if (!result.succeeded) {
    say(
      workspaceFailureText(
            l,
            toClipboard ? WorkspaceAction.clipboard : WorkspaceAction.screenshot,
            result.status,
          ) ??
          l.wsShotFailed,
    );
    return;
  }
  if (toClipboard) {
    say(l.wsShotCopied);
    return;
  }
  final png = result.png;
  if (png == null || png.isEmpty) {
    say(l.wsShotFailed);
    return;
  }
  final outcome = await WorkspacePhotos.saver.save(png, name: _fileName(now()));
  switch (outcome) {
    case PhotoSaveOutcome.saved:
      say(l.wsShotSaved);
    case PhotoSaveOutcome.noSpace:
      say(l.wsShotNoSpace);
    case PhotoSaveOutcome.failed:
      say(l.wsShotSaveFailed);
    case PhotoSaveOutcome.denied:
      if (context.mounted) await _explainDenied(context);
  }
}

String _fileName(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return 'kubedesk-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// Says how to allow saving photos in the system settings.
Future<void> _explainDenied(BuildContext context) {
  final l = context.l10n;
  final t = context.kd;
  final ios = Theme.of(context).platform == TargetPlatform.iOS;
  return showKdSheet<void>(
    context,
    title: l.wsShotDeniedTitle,
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            ios ? l.wsShotDeniedIos : l.wsShotDeniedAndroid,
            key: const ValueKey('ws-shot-denied'),
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s20),
          FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.actionOk)),
        ],
      ),
    ),
  );
}
