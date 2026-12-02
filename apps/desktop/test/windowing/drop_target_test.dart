import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/drop_target.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

ScreenWindow win(
  int id,
  Rect r, {
  WindowKind kind = WindowKind.session,
  double scale = 1,
}) => ScreenWindow(viewId: id, kind: kind, frame: r, content: r, scale: scale);

void main() {
  final a = win(1, const Rect.fromLTWH(0, 0, 800, 600));
  final b = win(2, const Rect.fromLTWH(500, 100, 800, 600));
  final foreign = win(
    -1,
    const Rect.fromLTWH(600, 200, 300, 300),
    kind: WindowKind.foreign,
  );
  final aux = win(
    9,
    const Rect.fromLTWH(100, 100, 200, 200),
    kind: WindowKind.aux,
  );

  DropResolution resolve(Offset p, List<ScreenWindow> z, {int source = 1}) =>
      resolveDrop(pointer: p, frontToBack: z, sourceViewId: source);

  test('over the source window means reorder', () {
    final r = resolve(const Offset(50, 50), [a, b]);
    expect(r.kind, DropKind.reorder);
    expect(r.window!.viewId, 1);
  });

  test('anywhere inside another window merges, not only its strip', () {
    final r = resolve(const Offset(1000, 600), [a, b]);
    expect(r.kind, DropKind.merge);
    expect(r.window!.viewId, 2);
    // Centre of the content area.
    expect(resolve(const Offset(900, 400), [a, b]).kind, DropKind.merge);
  });

  test('where windows overlap the topmost one wins', () {
    const p = Offset(600, 300); // inside both
    expect(resolve(p, [a, b]).window!.viewId, 1);
    expect(resolve(p, [a, b]).kind, DropKind.reorder);
    expect(resolve(p, [b, a]).window!.viewId, 2);
    expect(resolve(p, [b, a]).kind, DropKind.merge);
    // From the other window's point of view it flips.
    expect(resolve(p, [a, b], source: 2).kind, DropKind.merge);
    expect(resolve(p, [b, a], source: 2).kind, DropKind.reorder);
  });

  test('outside every window opens a new window', () {
    expect(resolve(const Offset(2000, 2000), [a, b]).kind, DropKind.newWindow);
    expect(resolve(const Offset(-5, 10), [a, b]).kind, DropKind.newWindow);
    expect(resolve(const Offset(10, 10), []).kind, DropKind.newWindow);
  });

  test('another application covering our window counts as outside', () {
    const p = Offset(700, 300);
    expect(resolve(p, [foreign, a, b]).kind, DropKind.newWindow);
    expect(resolve(p, [a, foreign, b]).kind, DropKind.reorder);
  });

  test('aux windows take no tabs and block what is below them', () {
    const p = Offset(150, 150);
    expect(resolve(p, [aux, a, b]).kind, DropKind.none);
    expect(resolve(p, [a, aux, b]).kind, DropKind.reorder);
  });

  test('frame edge handling: right and bottom edges are outside', () {
    expect(resolve(const Offset(800, 300), [a]).kind, DropKind.newWindow);
    expect(resolve(const Offset(799.9, 599.9), [a]).kind, DropKind.reorder);
  });

  test(
    'coordinates convert between screen units and window logical pixels',
    () {
      final w = win(3, const Rect.fromLTWH(100, 50, 2000, 1000), scale: 2);
      expect(w.toLocal(const Offset(300, 250)), const Offset(100, 100));
      expect(w.toScreen(const Offset(100, 100)), const Offset(300, 250));
    },
  );

  test('snapshot windows parse from the platform map', () {
    final w = ScreenWindow.fromMap({
      'viewId': 4,
      'kind': 'aux',
      'x': 10.0,
      'y': 20.0,
      'width': 300,
      'height': 200,
      'frameX': 10.0,
      'frameY': -8.0,
      'frameWidth': 300,
      'frameHeight': 228,
      'scale': 1.0,
      'focused': true,
    });
    expect(w.kind, WindowKind.aux);
    expect(w.content, const Rect.fromLTWH(10, 20, 300, 200));
    expect(w.frame, const Rect.fromLTWH(10, -8, 300, 228));
    expect(w.focused, isTrue);
  });
}
