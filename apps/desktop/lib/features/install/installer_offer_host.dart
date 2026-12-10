import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../host/host_notice_bar.dart';
import 'installer_offer_dialog.dart';

/// Answers an installer that the user opened while the app is installed, and
/// reports how the last install ended. Put it in the main window only.
///
/// A newer or older installer opens a dialog ([InstallerOfferDialog]); the same
/// version only shows a quiet notice with a way to reinstall. A file that is
/// not an installer, and the outcome of the previous install, show a notice as
/// well. Renders nothing where the client has no installer offers.
class InstallerOfferHost extends StatefulWidget {
  const InstallerOfferHost({super.key});

  @override
  State<InstallerOfferHost> createState() => _InstallerOfferHostState();
}

enum _Kind { same, unrecognized, updated, cancelled, failed }

class _Notice {
  const _Notice(this.kind, {this.version = '', this.error = ''});

  final _Kind kind;

  /// Of the installer (same version) or of the install that was tried.
  final String version;
  final String error;

  /// How long it stays before it goes by itself; null: until it is closed.
  Duration? get lifetime => switch (kind) {
    _Kind.same => const Duration(seconds: 20),
    _Kind.unrecognized => const Duration(seconds: 10),
    _Kind.updated => const Duration(seconds: 12),
    _Kind.cancelled || _Kind.failed => null,
  };
}

enum _Reinstall { idle, preparing, busy, failed }

class _InstallerOfferHostState extends State<InstallerOfferHost> {
  InstallerOffers? _offers;
  StreamSubscription<InstallerOffer?>? _changes;
  StreamSubscription<KdError>? _failures;

  _Notice? _notice;
  Timer? _lifetime;
  _Reinstall _reinstall = _Reinstall.idle;
  String _reinstallError = '';

  // The open dialog. Both are null once it is closed, by the user or by us.
  DialogRoute<void>? _dialog;
  ValueNotifier<InstallerOffer>? _dialogOffer;

  @override
  void initState() {
    super.initState();
    final offers = _offers = KubeDeskClient.instance.desktopMaintenance?.installerOffers;
    if (offers == null) return;
    _changes = offers.installerOfferChanges.listen(_onOffer);
    _failures = offers.installerOfferFailures.listen(
      (_) => _show(const _Notice(_Kind.unrecognized)),
    );
    // After the first frame: the dialog needs the window's navigator.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final outcome = offers.takeInstallOutcome();
      if (outcome != null) _show(_outcomeNotice(outcome));
      _onOffer(offers.currentInstallerOffer);
    });
  }

  @override
  void dispose() {
    _lifetime?.cancel();
    unawaited(_changes?.cancel());
    unawaited(_failures?.cancel());
    super.dispose();
  }

  static _Notice _outcomeNotice(InstallOutcome outcome) => outcome.succeeded
      ? _Notice(_Kind.updated, version: outcome.version)
      : _Notice(
          outcome.cancelled ? _Kind.cancelled : _Kind.failed,
          version: outcome.version,
          error: outcome.error,
        );

  /// The offer waiting for an answer changed, or there is none any more.
  void _onOffer(InstallerOffer? offer) {
    if (!mounted) return;
    if (offer == null) {
      _closeDialog();
      if (_notice?.kind == _Kind.same) _hide();
    } else if (offer.kind == InstallerOfferKind.same) {
      _closeDialog();
      _reinstall = _Reinstall.idle;
      _show(_Notice(_Kind.same, version: offer.version));
    } else {
      // The new installer is asked about now; a notice about the old one goes.
      if (_notice?.kind == _Kind.same) _hide();
      unawaited(_ask(offer));
    }
  }

  void _show(_Notice notice) {
    // Another notice takes the place of the same-version one: nobody can
    // answer that offer any more.
    if (_notice?.kind == _Kind.same && notice.kind != _Kind.same) unawaited(_forget());
    _lifetime?.cancel();
    final lifetime = notice.lifetime;
    if (lifetime != null) _lifetime = Timer(lifetime, _close);
    setState(() => _notice = notice);
  }

  void _hide() {
    _lifetime?.cancel();
    setState(() {
      _notice = null;
      _reinstall = _Reinstall.idle;
    });
  }

  /// The user closed the notice, or its time ran out. The copy of a same-version
  /// installer is not needed any more.
  void _close() {
    if (!mounted) return;
    if (_notice?.kind == _Kind.same) unawaited(_forget());
    _hide();
  }

  Future<void> _forget() async {
    try {
      await _offers!.dismissOffer();
    } on Object {
      // The copy is only a cache; there is nothing to tell the user.
    }
  }

  Future<void> _ask(InstallerOffer offer) async {
    final open = _dialogOffer;
    if (open != null) {
      open.value = offer;
      return;
    }
    final shown = _dialogOffer = ValueNotifier(offer);
    final route = _dialog = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => InstallerOfferDialog(offers: _offers!, offer: shown),
    );
    await Navigator.of(context).push(route);
    shown.dispose();
    // Closed by the user (later, keep, Esc) rather than by _closeDialog: the
    // answer is no, so the offer and its copy go.
    if (identical(_dialog, route)) {
      _dialog = null;
      _dialogOffer = null;
      if (mounted) unawaited(_forget());
    }
  }

  /// Closes the dialog because the offer it is about is gone or changed kind.
  void _closeDialog() {
    final route = _dialog;
    if (route == null) return;
    _dialog = null;
    _dialogOffer = null;
    if (route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _startReinstall() async {
    _lifetime?.cancel();
    setState(() => _reinstall = _Reinstall.preparing);
    try {
      await _offers!.installOffer();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _reinstall = isInstallerOfferBusy(error) ? _Reinstall.busy : _Reinstall.failed;
        _reinstallError = installerOfferErrorDetail(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_offers == null) return const SizedBox.shrink();
    final notice = _notice;
    return HostNoticeSlot(
      child: notice == null
          ? null
          : KeyedSubtree(
              key: const ValueKey('installer-offer-notice'),
              child: _bar(context, notice),
            ),
    );
  }

  Widget _bar(BuildContext context, _Notice notice) {
    final l = context.l10n;
    final t = context.kd;
    final (message, icon, color) = switch (notice.kind) {
      _Kind.same => (
        switch (_reinstall) {
          _Reinstall.idle => l.installerOfferSame(notice.version),
          _Reinstall.preparing => l.installerOfferPreparing,
          _Reinstall.busy => l.installerOfferReinstallBusy,
          _Reinstall.failed =>
            _reinstallError.isEmpty
                ? l.installerOfferFailedTitle
                : l.installerOfferFailedWith(_reinstallError),
        },
        _reinstall == _Reinstall.idle || _reinstall == _Reinstall.preparing
            ? Icons.info_outline_rounded
            : Icons.error_outline_rounded,
        _reinstall == _Reinstall.idle || _reinstall == _Reinstall.preparing ? t.accent : t.warning,
      ),
      _Kind.unrecognized => (
        l.installerOfferUnrecognized,
        Icons.help_outline_rounded,
        t.warning,
      ),
      _Kind.updated => (
        l.installerOutcomeSucceeded(Brand.productName, notice.version),
        Icons.check_circle_rounded,
        t.success,
      ),
      _Kind.cancelled => (
        l.installerOutcomeCancelled(notice.version),
        Icons.block_rounded,
        t.warning,
      ),
      _Kind.failed => (
        notice.error.isEmpty
            ? l.installerOutcomeFailed(notice.version)
            : l.installerOutcomeFailedWith(notice.version, notice.error),
        Icons.error_outline_rounded,
        t.warning,
      ),
    };
    return HostNoticeBar(
      message: message,
      icon: icon,
      iconColor: color,
      quiet: notice.kind == _Kind.unrecognized,
      onDismiss: _close,
      action: notice.kind == _Kind.same ? _reinstallAction(context) : null,
    );
  }

  Widget _reinstallAction(BuildContext context) {
    final l = context.l10n;
    if (_reinstall == _Reinstall.preparing) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return TextButton(
      key: const ValueKey('installer-offer-reinstall'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
      ),
      onPressed: () => unawaited(_startReinstall()),
      child: Text(
        _reinstall == _Reinstall.failed ? l.installerOfferRetry : l.installerOfferReinstall,
      ),
    );
  }
}
