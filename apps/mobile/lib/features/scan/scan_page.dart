import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../account/account_support.dart';
import '../cast/ios_broadcast.dart';
import '../connect/connect_flow.dart';
import 'admin_block.dart';
import 'camera_scanner_backend.dart';
import 'scan_overlay.dart';
import 'scan_results.dart';
import 'scanner_backend.dart';

/// What the user wants to scan.
enum ScanIntent {
  /// Any KubeDesk code: the result decides what happens.
  any,

  /// A sign-in code shown by the web console.
  login,

  /// A connection code shown by another device.
  connect,
}

/// Starts a connection for a scanned code; replaces the scanner route.
typedef ScanConnectRunner = Future<void> Function(BuildContext context, ConnectRequest request);

Future<void> _runConnectFlow(BuildContext context, ConnectRequest request) =>
    ConnectFlow.run(context, request, replaceCurrentRoute: true);

/// Full-screen scanner: camera picture with a viewfinder, and the sheets that
/// confirm what a scanned code asks for (sign in a web page, connect to a
/// device). Devices without a camera, or without permission, can type the
/// code instead.
class ScanPage extends StatefulWidget {
  const ScanPage({
    super.key,
    this.intent = ScanIntent.any,
    this.backendFactory,
    this.connectRunner,
  });

  final ScanIntent intent;

  /// Creates the code source; the default reads the camera.
  final QrScannerBackend Function()? backendFactory;

  /// Starts a connection; the default runs the connection flow.
  final ScanConnectRunner? connectRunner;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final QrScannerBackend _backend = (widget.backendFactory ?? CameraScannerBackend.new)();
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );
  StreamSubscription<String>? _codes;
  Timer? _noticeTimer;
  bool _busy = false;
  String? _notice;

  /// Texts the scanner must not react to again before the given time.
  final Map<String, DateTime> _quiet = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _codes = _backend.codes.listen(_onCode);
    unawaited(_backend.start());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      unawaited(_sweep.repeat(reverse: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _noticeTimer?.cancel();
    unawaited(_codes?.cancel());
    _sweep.dispose();
    _backend.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden || AppLifecycleState.detached:
        unawaited(_backend.stop());
      case AppLifecycleState.resumed:
        unawaited(_backend.start());
      case AppLifecycleState.inactive:
        break;
    }
  }

  // Handling a code ---------------------------------------------------------

  void _hush(String text, [Duration d = const Duration(seconds: 4)]) =>
      _quiet[text] = DateTime.now().add(d);

  void _showNotice(String message) {
    _noticeTimer?.cancel();
    setState(() => _notice = message);
    _noticeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  Future<void> _onCode(String text) async {
    if (_busy || !mounted) return;
    final quiet = _quiet[text];
    if (quiet != null && DateTime.now().isBefore(quiet)) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final uri = Uri.tryParse(text);
      if (widget.intent != ScanIntent.login && uri?.scheme == 'kubedesk' && uri?.host == 'cast') {
        final cast = KubeDeskClient.instance.cast;
        final displays = await cast.sources();
        final source = displays
            .where((source) => source.kind == CastSourceKind.display)
            .firstOrNull;
        if (!mounted) return;
        if (source == null) throw const KdError(KdErrorCode.castUnsupported);
        await _backend.stop();
        try {
          final sending = await cast.startCastFromQr(text, CastOptions(source: source)).result;
          if (Platform.isIOS) {
            if (mounted) {
              await showIosBroadcast(context, sending);
            } else {
              await sending.stop();
            }
          }
        } on Object {
          if (mounted) unawaited(_backend.start());
          rethrow;
        }
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final action = await KubeDeskClient.instance.resolveQr(text);
      if (!mounted) return;
      unawaited(HapticFeedback.mediumImpact());
      await _present(text, action);
    } on KdError catch (e) {
      if (!mounted) return;
      // The same bad code stays in front of the camera: do not nag about it.
      _hush(text, const Duration(seconds: 6));
      // An administrator code this account may not even look at gets an explanation that stays
      // until it is closed, not a notice that fades.
      final block = switch (e.code) {
        KdErrorCode.qrApproverUntrusted => adminBlockFor(
          accountServiceOrNull()?.currentUser,
          refused: true,
        ),
        AccountErrorCode.forbidden => AdminBlock.notAdmin,
        KdErrorCode.notSignedIn => AdminBlock.notSignedIn,
        _ => null,
      };
      if (block != null) {
        await showAdminBlocked(context, block);
        return;
      }
      final l = context.l10n;
      _showNotice(switch (e.code) {
        KdErrorCode.invalidQr => l.scanNoticeInvalid,
        KdErrorCode.qrExpired => l.scanNoticeExpired,
        _ => l.scanNoticeGeneric(e.code),
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _present(String text, QrAction action) async {
    final l = context.l10n;
    final intent = widget.intent;
    if (intent == ScanIntent.login && action is! QrWebLogin) {
      _hush(text);
      _showNotice(l.scanNoticeNeedLogin);
      return;
    }
    if (intent == ScanIntent.connect && action is! QrConnect) {
      _hush(text);
      _showNotice(l.scanNoticeNeedConnect);
      return;
    }
    switch (action) {
      case QrWebLogin():
        final outcome = await showLoginConfirm(context, action);
        if (!mounted) return;
        if (outcome == null) {
          _hush(text);
        } else {
          Navigator.of(context).pop();
        }
      case QrConnect():
        final connect = await showConnectConfirm(context, action);
        if (!mounted) return;
        if (connect != true) {
          _hush(text);
          return;
        }
        final request = ConnectRequest(
          peerId: action.peerId,
          password: action.password,
          connectCode: action.connectCode,
        );
        await (widget.connectRunner ?? _runConnectFlow)(context, request);
        if (mounted) _hush(text);
    }
  }

  Future<void> _enterManually() async {
    final text = await showManualEntry(context);
    if (text != null && mounted) {
      _quiet.remove(text);
      await _onCode(text);
    }
  }

  // Build -------------------------------------------------------------------

  String _title(AppLocalizations l) => switch (widget.intent) {
    ScanIntent.any => l.scanTitleAny,
    ScanIntent.login => l.scanTitleLogin,
    ScanIntent.connect => l.scanTitleConnect,
  };

  String _hint(AppLocalizations l) => switch (widget.intent) {
    ScanIntent.any => l.scanHintAny,
    ScanIntent.login => l.scanHintLogin,
    ScanIntent.connect => l.scanHintConnect,
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _backend,
      builder: (context, _) => switch (_backend.status) {
        ScannerStatus.denied || ScannerStatus.noCamera || ScannerStatus.failed => _unavailable(
          context,
        ),
        _ => _camera(context),
      },
    );
  }

  Widget _unavailable(BuildContext context) {
    final l = context.l10n;
    final status = _backend.status;
    final (icon, title, body) = switch (status) {
      ScannerStatus.denied => (Icons.no_photography_outlined, l.scanDeniedTitle, l.scanDeniedBody),
      ScannerStatus.noCamera => (
        Icons.videocam_off_outlined,
        l.scanNoCameraTitle,
        l.scanNoCameraBody,
      ),
      _ => (Icons.error_outline_rounded, l.scanFailedTitle, l.scanFailedBody),
    };
    final canRetry = status != ScannerStatus.noCamera;
    return KdPage(
      title: _title(l),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(KdTokens.s16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: KdEmptyState(icon: icon, title: title, message: body),
          ),
        ),
      ),
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (canRetry)
            FilledButton(
              onPressed: () => unawaited(_backend.start()),
              child: Text(status == ScannerStatus.denied ? l.scanDeniedRetry : l.actionRetry),
            ),
          if (canRetry) const SizedBox(height: KdTokens.s8),
          if (canRetry)
            OutlinedButton(onPressed: _enterManually, child: Text(l.scanEnterManually))
          else
            FilledButton(onPressed: _enterManually, child: Text(l.scanEnterManually)),
        ],
      ),
    );
  }

  Widget _camera(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final ready = _backend.status == ScannerStatus.ready;
    final starting = _backend.status == ScannerStatus.starting;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      backgroundColor: Colors.black,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            final pad = MediaQuery.paddingOf(context);
            final hole = viewfinderRect(size, pad);
            final status = _busy
                ? _StatusPill(busy: true, text: l.scanResolving)
                : _notice != null
                ? ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: KdBanner(tone: KdTone.warning, title: _notice!),
                  )
                : _StatusPill(text: starting ? l.scanCameraStarting : _hint(l));
            return Stack(
              fit: StackFit.expand,
              children: [
                if (ready) Positioned.fill(child: _backend.buildPreview(context)),
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: ViewfinderPainter(
                        hole: hole,
                        scan: ready && !reduceMotion && !_busy ? _sweep : null,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: hole.left,
                  top: hole.top,
                  width: hole.width,
                  height: hole.height,
                  child: starting
                      ? const Center(
                          child: SizedBox.square(
                            dimension: 28,
                            child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white70),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                Positioned(
                  top: hole.bottom + KdTokens.s16,
                  left: KdTokens.s16,
                  right: KdTokens.s16,
                  child: Align(alignment: Alignment.topCenter, child: status),
                ),
                Positioned(
                  top: pad.top + KdTokens.s8,
                  left: KdTokens.s12 + pad.left,
                  right: KdTokens.s12 + pad.right,
                  child: Row(
                    children: [
                      _CameraButton(
                        icon: Icons.close_rounded,
                        tooltip: l.scanClose,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const Spacer(),
                      if (ready && _backend.torchSupported)
                        _CameraButton(
                          icon: _backend.torchOn
                              ? Icons.flashlight_off_rounded
                              : Icons.flashlight_on_rounded,
                          tooltip: _backend.torchOn ? l.scanTorchOff : l.scanTorchOn,
                          selected: _backend.torchOn,
                          onPressed: () => unawaited(_backend.setTorch(on: !_backend.torchOn)),
                        ),
                    ],
                  ),
                ),
                Positioned(
                  left: KdTokens.s16 + pad.left,
                  right: KdTokens.s16 + pad.right,
                  bottom: pad.bottom + KdTokens.s16,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: Semantics(
                          button: true,
                          label: l.scanEnterManually,
                          excludeSemantics: true,
                          child: Material(
                            color: const Color(0x73000000),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(KdTokens.rControl),
                              side: const BorderSide(color: Color(0x33FFFFFF)),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: _enterManually,
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.keyboard_alt_outlined, color: Colors.white),
                                    const SizedBox(width: KdTokens.s8),
                                    Flexible(
                                      child: Text(
                                        l.scanEnterManually,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: text.labelLarge!.copyWith(
                                          color: Colors.white,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Dark translucent label under the viewfinder.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.text, this.busy = false});

  final String text;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x73000000),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
              const SizedBox(width: KdTokens.s8),
            ],
            Flexible(
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Round translucent icon button for the top corners of the camera view.
class _CameraButton extends StatelessWidget {
  const _CameraButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.selected = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: selected,
        label: tooltip,
        excludeSemantics: true,
        child: Material(
          color: selected ? const Color(0xE6FFFFFF) : const Color(0x73000000),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox.square(
              dimension: 48,
              child: Icon(icon, color: selected ? Colors.black : Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
