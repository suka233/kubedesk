import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'src/dart_error_deduplicator.dart';
import 'src/native/generated/frb_generated.dart';
import 'src/native/native_client.dart';

/// Logs Flutter errors through the native bridge and installs a small release fallback.
void installDartErrorReporting() {
  final clock = Stopwatch()..start();
  final deduplicator = DartErrorDeduplicator();

  void report(FlutterErrorDetails details) {
    if (!KdRust.instance.initialized) return;

    try {
      final message = '${details.exception.runtimeType}: ${details.exceptionAsString()}';
      final repeats = deduplicator.record(message, clock.elapsed);
      if (repeats == null) return;
      if (repeats > 0) {
        final headline = LineSplitter.split(message).first;
        NativeKubeDeskClient.logDartError(
          '$headline (repeated $repeats time${repeats == 1 ? '' : 's'})',
        );
        return;
      }

      NativeKubeDeskClient.logDartError(
        [
          message,
          if (details.library case final library?) 'library=$library',
          if (details.context case final context?) 'context=${context.toDescription()}',
          if (details.stack case final stack?) ...LineSplitter.split(stack.toString()).take(20),
        ].join('\n'),
      );
    } on Object {
      // An error in diagnostics must not interrupt the existing error handlers.
    }
  }

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    report(details);
  };

  final dispatcher = PlatformDispatcher.instance;
  final previousOnError = dispatcher.onError;
  dispatcher.onError = (error, stack) {
    report(FlutterErrorDetails(exception: error, stack: stack));
    return previousOnError?.call(error, stack) ?? false;
  };

  if (kReleaseMode) {
    ErrorWidget.builder = (_) => const Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: 48,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Icon(
            Icons.warning_amber_rounded,
            color: Color(0xffc46a00),
            size: 24,
            textDirection: TextDirection.ltr,
          ),
        ),
      ),
    );
  }
}
