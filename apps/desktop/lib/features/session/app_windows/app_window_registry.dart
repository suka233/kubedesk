import 'package:flutter/widgets.dart';

import '../../../windowing/remote_app_windows.dart';

/// Where the native window layer of the remote apps is, and what each of their
/// views shows.
///
/// The layer is set by whoever starts the application once it is there; without it
/// a remote app is shown in one window, as before. The shell of the views looks up
/// [builderFor] with the ID of each view it is given, and listens for changes: a view
/// can be there a moment before it is known here.
class RemoteAppViewRegistry extends ChangeNotifier {
  /// The one of the process. Tests put their own in its place.
  static RemoteAppViewRegistry instance = RemoteAppViewRegistry();

  RemoteAppWindows? _windows;
  final Map<int, WidgetBuilder> _builders = {};
  final Set<int> _popups = {};

  /// The native window layer; null where there is none.
  RemoteAppWindows? get windows => _windows;
  set windows(RemoteAppWindows? value) {
    if (identical(_windows, value)) return;
    _windows = value;
    notifyListeners();
  }

  /// What the view [viewId] shows, or null where it is not a window of a remote app.
  WidgetBuilder? builderFor(int viewId) => _builders[viewId];

  /// Whether that view is a menu or a tooltip of an app rather than a window.
  bool isPopup(int viewId) => _popups.contains(viewId);

  void register(int viewId, WidgetBuilder builder, {bool popup = false}) {
    _builders[viewId] = builder;
    if (popup) _popups.add(viewId);
    notifyListeners();
  }

  void unregister(int viewId) {
    _popups.remove(viewId);
    if (_builders.remove(viewId) != null) notifyListeners();
  }
}
