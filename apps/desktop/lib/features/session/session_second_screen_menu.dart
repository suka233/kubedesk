import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../nearby/second_screen_texts.dart';

/// Whether the other computer could be a second screen of this one too, while it is controlled:
/// the display menu then has the switch for it. See [PeerSecondScreenMenu].
bool offersPeerSecondScreen(RemoteSession session) => session.peerCanBeSecondScreen;

/// The part of the display menu that also makes the controlled computer a second screen of this
/// one: a switch, and a submenu for the side of the main screen it sits on. The switch follows
/// what the session reports, so it is right when the other computer ends it or the connection
/// drops.
class PeerSecondScreenMenu extends StatefulWidget {
  const PeerSecondScreenMenu({super.key, required this.session, this.onDone});

  final RemoteSession session;

  /// Called after a choice, to close the menu.
  final VoidCallback? onDone;

  @override
  State<PeerSecondScreenMenu> createState() => _PeerSecondScreenMenuState();
}

/// The side chosen in the menu for a session, kept past the menu: it is built only while it is
/// open.
final Expando<SecondScreenSide> _chosenSide = Expando('peerSecondScreenSide');

class _PeerSecondScreenMenuState extends State<PeerSecondScreenMenu> {
  SecondScreenSide? get _side => _chosenSide[widget.session];

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = nameOrId(widget.session.peerName, widget.session.peerId);
    // A press on an entry closes the menu first, so what runs after it must not count on this
    // state being in the tree: it takes what it needs now.
    final session = widget.session;
    final done = widget.onDone;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = l.secondSessionToggleFailed;
    final noDriver = l.secondSessionToggleNoDriver;
    Future<void> apply(bool on, {SecondScreenSide? side}) async {
      if (side != null) _chosenSide[session] = side;
      try {
        await session.setPeerAlsoSecondScreen(on, side: side ?? _chosenSide[session]);
      } on Object catch (error) {
        // Without the virtual display driver this computer cannot host the screen; the way
        // to get it is in Nearby devices, not here.
        final missing = error is KdError && error.code == KdErrorCode.secondScreenNoDriver;
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(missing ? noDriver : failed)));
      } finally {
        done?.call();
      }
    }

    return StreamBuilder<bool>(
      stream: widget.session.peerSecondScreenChanges,
      initialData: false,
      builder: (context, snapshot) {
        final on = snapshot.data ?? false;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              toggled: on,
              child: MenuItemButton(
                key: const ValueKey('peer-second-screen-switch'),
                leadingIcon: const Icon(Icons.add_to_queue_rounded),
                onPressed: () => unawaited(apply(!on)),
                child: SizedBox(
                  width: 264,
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              l.secondSessionToggleTitle(name),
                              style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w500),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l.secondSessionToggleBody(name),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      // The row takes the click; the switch only shows the state.
                      ExcludeSemantics(
                        child: IgnorePointer(
                          child: Switch(value: on, onChanged: (_) {}),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SubmenuButton(
              key: const ValueKey('peer-second-screen-side'),
              leadingIcon: const Icon(Icons.open_with_rounded),
              menuChildren: [
                for (final side in SecondScreenSide.values)
                  MenuItemButton(
                    key: ValueKey('peer-second-screen-side-${side.name}'),
                    leadingIcon: SizedBox(
                      width: 18,
                      child: _side == side ? const Icon(Icons.check_rounded, size: 18) : null,
                    ),
                    // Before it is on the choice is kept for when it is; after, it moves it.
                    onPressed: () {
                      if (on) {
                        unawaited(apply(true, side: side));
                      } else {
                        _chosenSide[session] = side;
                        done?.call();
                      }
                    },
                    child: Text(sideLabel(l, side)),
                  ),
              ],
              child: Text(l.secondSessionSideMenu),
            ),
          ],
        );
      },
    );
  }
}
