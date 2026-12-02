import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kubedesk_mobile/features/scan/scanner_backend.dart';

/// Scanner source driven by the test: [emit] plays a scanned text.
class FakeScannerBackend extends QrScannerBackend {
  FakeScannerBackend({this.afterStart = ScannerStatus.ready, bool torch = true})
    : _torchSupported = torch;

  /// Status the next [start] ends in.
  ScannerStatus afterStart;
  final bool _torchSupported;
  final StreamController<String> _codes = StreamController.broadcast();
  ScannerStatus _status = ScannerStatus.stopped;
  bool _torchOn = false;

  int startCalls = 0;
  int stopCalls = 0;
  final List<bool> torchCalls = [];

  @override
  ScannerStatus get status => _status;
  @override
  bool get torchSupported => _torchSupported;
  @override
  bool get torchOn => _torchOn;
  @override
  Stream<String> get codes => _codes.stream;

  void emit(String text) => _codes.add(text);

  @override
  Future<void> start() async {
    startCalls++;
    _status = afterStart;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _status = ScannerStatus.stopped;
    notifyListeners();
  }

  @override
  Future<void> setTorch({required bool on}) async {
    torchCalls.add(on);
    _torchOn = on;
    notifyListeners();
  }

  @override
  Widget buildPreview(BuildContext context) =>
      const ColoredBox(key: ValueKey('fake-preview'), color: Color(0xFF223344));

  @override
  void dispose() {
    unawaited(_codes.close());
    super.dispose();
  }
}
