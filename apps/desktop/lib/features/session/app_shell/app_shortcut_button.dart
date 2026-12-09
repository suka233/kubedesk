import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../shell/app_desktop_memory.dart';
import 'app_target.dart';
import 'remote_app_shell.dart';

/// How long the button shows what became of the last thing it did, before it goes
/// back to saying where the shortcut is.
const Duration kShortcutFlashTime = Duration(milliseconds: 2200);

/// What the button last did, for as long as [kShortcutFlashTime].
enum _Flash { none, added, removed, failed }

/// The button that puts a shortcut of a remote app where the person starts apps: in
/// the Start menu and on the desktop (on a Mac, in Applications), and takes it away
/// again. It says whether there is one: the pin is filled and in the accent colour
/// where it is, and what a click did shows in the button for a moment (the menu is
/// gone by then, and the window that has the button may have nowhere to say it).
///
/// There is nothing to show where the program has no desktop to put shortcuts on, or
/// where the app cannot have a link (the computer is not told by an ID).
class AppShortcutButton extends StatefulWidget {
  const AppShortcutButton({
    super.key,
    required this.target,
    this.shell,
    this.onOpenChanged,
    this.size = KdTokens.compactControlHeight,
    this.iconSize = 18,
  });

  final AppTarget target;

  /// The shell that makes the shortcuts; the one of the process where none is given.
  final RemoteAppShell? shell;

  /// The menu was opened or closed. A toolbar that hides by itself stays while it is open.
  final ValueChanged<bool>? onOpenChanged;
  final double size;
  final double iconSize;

  @override
  State<AppShortcutButton> createState() => _AppShortcutButtonState();
}

class _AppShortcutButtonState extends State<AppShortcutButton> {
  final MenuController _menu = MenuController();
  RemoteAppShell? _shell;
  _Flash _flash = _Flash.none;
  Timer? _flashTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow(widget.shell ?? RemoteAppShell.instance);
  }

  @override
  void didUpdateWidget(AppShortcutButton old) {
    super.didUpdateWidget(old);
    _follow(widget.shell ?? RemoteAppShell.instance);
  }

  void _follow(RemoteAppShell? shell) {
    if (identical(shell, _shell)) return;
    _shell?.removeListener(_changed);
    _shell = shell?..addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _shell?.removeListener(_changed);
    _flashTimer?.cancel();
    super.dispose();
  }

  void _flashed(_Flash flash) {
    _flashTimer?.cancel();
    if (!mounted) return;
    setState(() => _flash = flash);
    _flashTimer = Timer(kShortcutFlashTime, () {
      if (mounted) setState(() => _flash = _Flash.none);
    });
  }

  Future<void> _add({required bool desktop}) async {
    final shell = _shell;
    if (shell == null) return;
    final ok = await shell.addShortcut(widget.target, desktop: desktop);
    _flashed(ok ? _Flash.added : _Flash.failed);
  }

  Future<void> _remove() async {
    final shell = _shell;
    if (shell == null) return;
    final ok = await shell.removeShortcut(widget.target);
    _flashed(ok ? _Flash.removed : _Flash.failed);
  }

  @override
  Widget build(BuildContext context) {
    final shell = _shell;
    if (shell == null || !widget.target.canLink) return const SizedBox.shrink();
    final l = context.l10n;
    final placement = shell.shortcutOf(widget.target);
    final (icon, tone, tooltip) = switch (_flash) {
      _Flash.added => (Icons.check_rounded, KdTone.success, l.appShortcutDone),
      _Flash.removed => (Icons.check_rounded, KdTone.neutral, l.appShortcutRemoved),
      _Flash.failed => (Icons.error_outline_rounded, KdTone.danger, l.appShortcutFailed),
      _Flash.none => (
        placement.exists ? Icons.push_pin_rounded : Icons.push_pin_outlined,
        KdTone.neutral,
        placement.exists ? l.appShortcutTooltipAdded : l.appShortcutTooltip,
      ),
    };
    return MenuAnchor(
      controller: _menu,
      onOpen: () => widget.onOpenChanged?.call(true),
      onClose: () => widget.onOpenChanged?.call(false),
      menuChildren: _items(context, shell, placement),
      builder: (context, controller, _) => KdIconButton(
        key: const ValueKey('app-shortcut-button'),
        icon: icon,
        tooltip: tooltip,
        size: widget.size,
        iconSize: widget.iconSize,
        selected: _flash == _Flash.none && placement.exists,
        tone: tone,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  List<Widget> _items(BuildContext context, RemoteAppShell shell, ShortcutPlacement placement) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    Widget done(Key key, String label) => MenuItemButton(
      key: key,
      leadingIcon: Icon(Icons.check_rounded, size: 18, color: t.success),
      onPressed: null,
      child: Text(label),
    );
    Widget add(Key key, String label, IconData icon, {required bool desktop}) => MenuItemButton(
      key: key,
      leadingIcon: Icon(icon, size: 18),
      onPressed: () => unawaited(_add(desktop: desktop)),
      child: Text(label),
    );
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: SizedBox(
          width: 252,
          child: Text(
            shell.isMac ? l.appShortcutHintMac : l.appShortcutHint,
            key: const ValueKey('app-shortcut-hint'),
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          ),
        ),
      ),
      const Divider(height: 8),
      if (shell.isMac)
        placement.exists
            ? done(const ValueKey('app-shortcut-in-applications'), l.appShortcutInApplications)
            : add(
                const ValueKey('app-shortcut-add-applications'),
                l.appShortcutAddApplications,
                Icons.apps_rounded,
                desktop: false,
              )
      else ...[
        placement.exists
            ? done(const ValueKey('app-shortcut-in-menu'), l.appShortcutInMenu)
            : add(
                const ValueKey('app-shortcut-add-menu'),
                l.appShortcutAddMenu,
                Icons.grid_view_rounded,
                desktop: false,
              ),
        placement == ShortcutPlacement.menuAndDesktop
            ? done(const ValueKey('app-shortcut-on-desktop'), l.appShortcutOnDesktop)
            : add(
                const ValueKey('app-shortcut-add-desktop'),
                l.appShortcutAddDesktop,
                Icons.desktop_windows_outlined,
                desktop: true,
              ),
      ],
      if (placement.exists) ...[
        const Divider(height: 8),
        MenuItemButton(
          key: const ValueKey('app-shortcut-remove'),
          leadingIcon: Icon(Icons.link_off_rounded, size: 18, color: t.danger),
          onPressed: () => unawaited(_remove()),
          child: Text(l.appShortcutRemove, style: TextStyle(color: t.danger)),
        ),
      ],
    ];
  }
}
