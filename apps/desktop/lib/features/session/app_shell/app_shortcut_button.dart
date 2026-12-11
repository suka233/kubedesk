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

/// What the button and the submenu share: following the shell, doing what an entry
/// asks of it, and what became of it (a flash of [kShortcutFlashTime]).
mixin _ShortcutFlow<T extends StatefulWidget> on State<T> {
  AppTarget get _target;
  RemoteAppShell? get _shellGiven;

  RemoteAppShell? _shell;
  _Flash _flash = _Flash.none;
  Timer? _flashTimer;

  void _followShell() {
    final shell = _shellGiven ?? RemoteAppShell.instance;
    if (identical(shell, _shell)) return;
    _shell?.removeListener(_shellChanged);
    _shell = shell?..addListener(_shellChanged);
  }

  void _shellChanged() {
    if (mounted) setState(() {});
  }

  void _leaveShell() {
    _shell?.removeListener(_shellChanged);
    _flashTimer?.cancel();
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
    final ok = await shell.addShortcut(_target, desktop: desktop);
    _flashed(ok ? _Flash.added : _Flash.failed);
  }

  Future<void> _remove() async {
    final shell = _shell;
    if (shell == null) return;
    final ok = await shell.removeShortcut(_target);
    _flashed(ok ? _Flash.removed : _Flash.failed);
  }
}

class _AppShortcutButtonState extends State<AppShortcutButton> with _ShortcutFlow {
  final MenuController _menu = MenuController();

  @override
  AppTarget get _target => widget.target;
  @override
  RemoteAppShell? get _shellGiven => widget.shell;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followShell();
  }

  @override
  void didUpdateWidget(AppShortcutButton old) {
    super.didUpdateWidget(old);
    _followShell();
  }

  @override
  void dispose() {
    _leaveShell();
    super.dispose();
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
      menuChildren: appShortcutMenuItems(
        context,
        shell: shell,
        placement: placement,
        tokens: context.kd,
        onAdd: _add,
        onRemove: _remove,
      ),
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
}

/// The entries of the menu of shortcuts: what there is to do (put the shortcut in the Start
/// menu, on the desktop, take it away) and what is done. [onAdd] and [onRemove] do it. With
/// [closeOnActivate] off, an entry that was used stays open and turns into what it did,
/// which is how a menu that closes by itself says it. [hintWidth] is how wide the words
/// at the top may be, which is as wide as the menu is.
List<Widget> appShortcutMenuItems(
  BuildContext context, {
  required RemoteAppShell shell,
  required ShortcutPlacement placement,
  required KdTokens tokens,
  required Future<void> Function({required bool desktop}) onAdd,
  required Future<void> Function() onRemove,
  bool closeOnActivate = true,
  double hintWidth = 252,
}) {
  final l = context.l10n;
  final t = tokens;
  final text = Theme.of(context).textTheme;
  Widget done(Key key, String label) => MenuItemButton(
    key: key,
    leadingIcon: Icon(Icons.check_rounded, size: 18, color: t.success),
    onPressed: null,
    child: Text(label),
  );
  Widget add(Key key, String label, IconData icon, {required bool desktop}) => MenuItemButton(
    key: key,
    closeOnActivate: closeOnActivate,
    leadingIcon: Icon(icon, size: 18),
    onPressed: () => unawaited(onAdd(desktop: desktop)),
    child: Text(label),
  );
  return [
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: hintWidth),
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
        closeOnActivate: closeOnActivate,
        leadingIcon: Icon(Icons.link_off_rounded, size: 18, color: t.danger),
        onPressed: () => unawaited(onRemove()),
        child: Text(l.appShortcutRemove, style: TextStyle(color: t.danger)),
      ),
    ],
  ];
}

/// The same entries as the button has, as one entry of a menu that has others (the menu
/// of the island of a remote app's window): "Shortcut" with the entries under it. The menu
/// stays open while an entry is used, and the entry turns into what it did; what became
/// of it is told at the end of the entries for a moment ([kShortcutFlashTime]).
///
/// There is nothing where the program has no desktop to put shortcuts on, or where the
/// app cannot have a link.
class AppShortcutSubmenu extends StatefulWidget {
  const AppShortcutSubmenu({super.key, required this.target, this.shell, this.tokens});

  final AppTarget target;

  /// The shell that makes the shortcuts; the one of the process where none is given.
  final RemoteAppShell? shell;

  /// The colours of the menu this is in, where that is not the one of the theme.
  final KdTokens? tokens;

  @override
  State<AppShortcutSubmenu> createState() => _AppShortcutSubmenuState();
}

class _AppShortcutSubmenuState extends State<AppShortcutSubmenu> with _ShortcutFlow {
  @override
  AppTarget get _target => widget.target;
  @override
  RemoteAppShell? get _shellGiven => widget.shell;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followShell();
  }

  @override
  void didUpdateWidget(AppShortcutSubmenu old) {
    super.didUpdateWidget(old);
    _followShell();
  }

  @override
  void dispose() {
    _leaveShell();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shell = _shell;
    if (shell == null || !widget.target.canLink) return const SizedBox.shrink();
    final l = context.l10n;
    final t = widget.tokens ?? context.kd;
    final placement = shell.shortcutOf(widget.target);
    final (statusIcon, statusTone, status) = switch (_flash) {
      _Flash.added => (Icons.check_rounded, t.success, l.appShortcutDone),
      _Flash.removed => (Icons.check_rounded, t.textSecondary, l.appShortcutRemoved),
      _Flash.failed => (Icons.error_outline_rounded, t.danger, l.appShortcutFailed),
      _Flash.none => (null, t.textSecondary, null),
    };
    return SubmenuButton(
      key: const ValueKey('app-shortcut-submenu'),
      leadingIcon: Icon(
        placement.exists ? Icons.push_pin_rounded : Icons.push_pin_outlined,
        size: 18,
      ),
      menuStyle: const MenuStyle(
        minimumSize: WidgetStatePropertyAll(Size(240, 0)),
        maximumSize: WidgetStatePropertyAll(Size(280, double.infinity)),
      ),
      menuChildren: [
        ...appShortcutMenuItems(
          context,
          shell: shell,
          placement: placement,
          tokens: t,
          onAdd: _add,
          onRemove: _remove,
          closeOnActivate: false,
          hintWidth: 240,
        ),
        if (statusIcon != null && status != null) ...[
          const Divider(height: 8),
          MenuItemButton(
            key: const ValueKey('app-shortcut-status'),
            leadingIcon: Icon(statusIcon, size: 18, color: statusTone),
            onPressed: null,
            child: Text(status),
          ),
        ],
      ],
      child: Text(l.appShortcutTooltip),
    );
  }
}
