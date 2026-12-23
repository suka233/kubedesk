import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'desk_stage.dart';
import 'match_split_stage.dart' show StageHeading, StagePalette, stageText;
import 'signature_stage.dart';

// The stage of the system's Remote Desktop: the computer on the left with KubeDesk and the
// client on its desktop, the Windows computer somewhere else on the right, and what is between
// them. The client is drawn in a plain way of its own: it is no real product's window.

const kRdpPc = Rect.fromLTWH(34, 92, 640, 400);
const _farPc = Rect.fromLTWH(862, 160, 228, 128.25);

/// KubeDesk, the sign-in and the client, on the desktop.
const kRdpKube = Rect.fromLTWH(32, 28, 980, 700);
const kRdpLogin = Rect.fromLTWH(420, 190, 440, 356);
const _title = 34.0;
const kRdpClient = Rect.fromLTWH(140, 74, 1000, 562 + _title);

/// The screen of the other computer, as large as the client shows it.
const kFarSize = Size(1000, 562);

/// Something on the screen of the other computer, as it is in the client on the stage.
Rect farRect(Rect at) => deskRect(kRdpPc, at.shift(kRdpClient.topLeft + const Offset(0, _title)));

/// Something in the window of the sign-in, on the stage.
Rect loginRect(Rect at) => deskRect(kRdpPc, at.shift(kRdpLogin.topLeft));

const kLoginPassword = Rect.fromLTWH(32, 206, 376, 44);
const kLoginButton = Rect.fromLTWH(268, 286, 140, 42);
const kFarFile = Rect.fromLTWH(34, 28, 104, 104);
const _farWindow = Rect.fromLTWH(176, 42, 770, 420);
const _farRowTop = 112.0;
const _farRow = 58.0;

/// The mark in the third row of the list, which the person sets.
const kFarMark = Rect.fromLTWH(808, _farRowTop + 42 + _farRow * 2 + 11, 110, 36);

class RdpWords {
  const RdpWords._({
    required this.pc,
    required this.pcRole,
    required this.far,
    required this.farRole,
    required this.noAddress,
    required this.tunnel,
    required this.forwarding,
    required this.enabled,
    required this.start,
    required this.click,
    required this.quick,
    required this.build,
    required this.buildNote,
    required this.signIn,
    required this.work,
    required this.caption,
    required this.client,
    required this.loginTitle,
    required this.loginHint,
    required this.user,
    required this.userName,
    required this.password,
    required this.ok,
    required this.file,
    required this.files,
    required this.columns,
    required this.visitors,
    required this.expected,
    required this.arrived,
    required this.date,
    required this.day,
  });

  static const zh = RdpWords._(
    pc: '你的电脑',
    pcRole: 'Windows',
    far: '前台电脑',
    farRole: '在别处',
    noAddress: '没有公网地址',
    tunnel: 'KubeDesk 加密通道',
    forwarding: '已允许端口转发',
    enabled: '已开启远程桌面',
    start: '前台电脑在别处，没有公网地址',
    click: '在设备菜单里点一下',
    quick: '点一下，连上远处的 Windows',
    build: 'KubeDesk 建好加密通道',
    buildNote: '对方需允许端口转发',
    signIn: '输入那台电脑的 Windows 账户',
    work: '进到它的桌面，照常操作',
    caption: '系统远程桌面，不用开放端口',
    client: '远程桌面',
    loginTitle: '登录到远程电脑',
    loginHint: '连接到',
    user: '用户名',
    userName: 'front-desk',
    password: '密码',
    ok: '登录',
    file: '访客登记',
    files: '值班表',
    columns: ['时间', '访客', '来访事由', '状态'],
    visitors: [
      ['09:20', '陈晨', '面试'],
      ['09:45', '赵宁', '送样品'],
      ['10:10', '许安', '项目会议'],
      ['10:30', '唐一', '设备维护'],
    ],
    expected: '未到',
    arrived: '已到',
    date: '2026/11/24',
    day: '11月24日 星期二',
  );

  static const en = RdpWords._(
    pc: 'Your computer',
    pcRole: 'Windows',
    far: 'Front Desk PC',
    farRole: 'far away',
    noAddress: 'No public address',
    tunnel: 'KubeDesk tunnel',
    forwarding: 'Port forwarding allowed',
    enabled: 'Remote Desktop turned on',
    start: 'A Windows PC far away, with no public address',
    click: 'One click in the device menu',
    quick: 'One click to a Windows PC far away',
    build: 'KubeDesk opens an encrypted tunnel',
    buildNote: 'That PC has to allow port forwarding',
    signIn: 'Sign in with a Windows account of that PC',
    work: 'Work on its desktop as usual',
    caption: 'Remote Desktop, with no open ports',
    client: 'Remote Desktop',
    loginTitle: 'Sign in to the remote PC',
    loginHint: 'Connecting to',
    user: 'User name',
    userName: 'front-desk',
    password: 'Password',
    ok: 'Sign in',
    file: 'Visitors',
    files: 'Shifts',
    columns: ['Time', 'Visitor', 'Reason', 'Status'],
    visitors: [
      ['09:20', 'Ella Ford', 'Interview'],
      ['09:45', 'Noah Reed', 'Samples'],
      ['10:10', 'Ivy Lane', 'Project meeting'],
      ['10:30', 'Owen Hale', 'Maintenance'],
    ],
    expected: 'Expected',
    arrived: 'Arrived',
    date: '11/24/2026',
    day: 'Tuesday, November 24',
  );

  final String pc, pcRole, far, farRole, noAddress, tunnel, forwarding, enabled;
  final String start, click, quick, build, buildNote, signIn, work, caption;
  final String client, loginTitle, loginHint, user, userName, password, ok;
  final String file, files, expected, arrived, date, day;
  final List<String> columns;
  final List<List<String>> visitors;
}

/// What the script sets as it reaches each step.
class RdpStageModel extends ChangeNotifier {
  Duration now = Duration.zero;

  Duration? tunnelAt;
  Duration? loginAt;
  Duration? signedInAt;
  Duration? fileAt;
  Duration? arrivedAt;

  /// Where the client connects to: this computer's end of the tunnel.
  String address = '';
  int typed = 0;
  bool selected = false;

  double get tunnel => progressOf(now, tunnelAt, 0.8, Curves.easeInOutCubic);

  /// The sign-in stays until the window of the client has covered it.
  double get login => client == 1 ? 0 : progressOf(now, loginAt, 0.26, Curves.easeOutCubic);
  double get client => progressOf(now, signedInAt, 0.26, Curves.easeOutCubic);
  double get file => progressOf(now, fileAt, 0.24, Curves.easeOutCubic);
  double get arrived => progressOf(now, arrivedAt, 0.2);

  void tick(Duration time) {
    now = time;
    notifyListeners();
  }
}

class RdpStage extends StatelessWidget {
  const RdpStage({super.key, required this.model, required this.words, required this.shell});

  final RdpStageModel model;
  final RdpWords words;

  /// The navigator of the app, with its real main window in it.
  final Widget shell;

  @override
  Widget build(BuildContext context) {
    final palette = StagePalette(Theme.of(context).brightness == Brightness.dark);
    return Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(child: StageBackdrop()),
        StageHeading(
          origin: Offset(kRdpPc.left, 0),
          top: 45,
          title: words.pc,
          role: words.pcRole,
          palette: palette,
        ),
        StageHeading(
          origin: Offset(_farPc.left, 0),
          top: 111,
          title: words.far,
          role: words.farRole,
          palette: palette,
        ),
        CustomPaint(painter: _MonitorsPainter(palette), size: kStageSize),
        ListenableBuilder(
          listenable: model,
          builder: (context, _) => Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _TunnelPainter(palette, model.tunnel, model.now)),
              Positioned.fromRect(
                rect: _farPc,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: CustomPaint(
                    painter: _FarPainter(words, locked: model.client),
                  ),
                ),
              ),
              _between(context, palette),
              for (final (i, text) in [words.forwarding, words.enabled].indexed)
                Positioned(
                  left: _farPc.left,
                  width: _farPc.width,
                  top: 334 + i * 34,
                  child: Center(
                    child: _Chip(
                      icon: Icons.check_circle_rounded,
                      tint: palette.green,
                      text: text,
                      palette: palette,
                    ),
                  ),
                ),
              DeskScreen(
                area: kRdpPc,
                clock: '10:08',
                date: words.date,
                tasks: [
                  (
                    kind: null,
                    icon: null,
                    tint: null,
                    focused: model.login == 0 && model.client == 0,
                    appear: 1,
                  ),
                  (
                    kind: null,
                    icon: Icons.connected_tv_rounded,
                    tint: const Color(0xFF2B7FD9),
                    focused: true,
                    appear: math.max(model.login, model.client),
                  ),
                ],
                children: [
                  DeskWindow(
                    rect: kRdpKube,
                    child: MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        size: kRdpKube.size,
                        devicePixelRatio: 2,
                      ),
                      child: shell,
                    ),
                  ),
                  if (model.login > 0)
                    DeskWindow(
                      rect: kRdpLogin,
                      appear: model.login,
                      child: _Login(model: model, words: words),
                    ),
                  if (model.client > 0)
                    DeskWindow(
                      rect: kRdpClient,
                      appear: model.client,
                      child: _Client(model: model, words: words),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// What is said of the way between the two computers.
  Widget _between(BuildContext context, StagePalette palette) => Positioned(
    left: 676,
    width: 184,
    top: 170,
    child: Center(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Opacity(
            opacity: (1 - model.tunnel * 2.5).clamp(0.0, 1.0),
            child: _Chip(
              icon: Icons.public_off_rounded,
              tint: palette.inkSoft,
              text: words.noAddress,
              palette: palette,
            ),
          ),
          Opacity(
            opacity: (model.tunnel * 2.5 - 1).clamp(0.0, 1.0),
            child: _Chip(
              icon: Icons.lock_rounded,
              tint: palette.accent,
              text: words.tunnel,
              palette: palette,
              strong: true,
            ),
          ),
        ],
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.icon,
    required this.tint,
    required this.text,
    required this.palette,
    this.strong = false,
  });

  final IconData icon;
  final Color tint;
  final String text;
  final StagePalette palette;
  final bool strong;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: strong ? tint : palette.chip,
      borderRadius: BorderRadius.circular(99),
      border: Border.all(color: strong ? tint : palette.chipEdge),
      boxShadow: const [
        BoxShadow(color: Color(0x26101C3C), blurRadius: 10, offset: Offset(0, 4)),
      ],
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 5, 11, 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: strong ? Colors.white : tint),
          const SizedBox(width: 5),
          Text(
            text,
            style: stageText(
              context,
              13.5,
              strong ? Colors.white : palette.ink,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

class _MonitorsPainter extends CustomPainter {
  const _MonitorsPainter(this.palette);

  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    paintDeskMonitor(canvas, kRdpPc, palette, foot: 40);
    paintDeskMonitor(canvas, _farPc, palette, foot: 18);
  }

  @override
  bool shouldRepaint(_MonitorsPainter old) => false;
}

/// The way between the computers: a thin broken line, and then the tunnel over it, which grows
/// from the left and has what is sent running through it.
class _TunnelPainter extends CustomPainter {
  const _TunnelPainter(this.palette, this.grown, this.now);

  final StagePalette palette;
  final double grown;
  final Duration now;

  @override
  void paint(Canvas canvas, Size size) {
    const y = 226.0;
    const left = 681.0;
    const right = 855.0;
    final thin = Paint()
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..color = palette.inkSoft.withValues(alpha: 0.45);
    for (var x = left + 6; x < right - 6; x += 11) {
      canvas.drawLine(Offset(x, y), Offset(x + 4, y), thin);
    }
    if (grown <= 0) return;
    final end = ui.lerpDouble(left, right, grown)!;
    final tube = Rect.fromLTRB(left - 2, y - 11, end + 2, y + 11);
    canvas
      ..drawRect(
        tube.shift(const Offset(0, 5)),
        Paint()
          ..color = const Color(0x40101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      )
      ..drawRect(
        tube,
        Paint()
          ..shader = ui.Gradient.linear(
            tube.topCenter,
            tube.bottomCenter,
            const [
              Color(0xFF6B7DFF),
              Color(0xFF3B4FE0),
              Color(0xFF2B3BB8),
            ],
            const [0, 0.5, 1],
          ),
      )
      ..save()
      ..clipRect(tube);
    final drift = now.inMicroseconds / Duration.microsecondsPerSecond * 52 % 26;
    for (var x = left - 26 + drift; x < right + 26; x += 26) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, y), width: 11, height: 4.6),
          const Radius.circular(2.3),
        ),
        Paint()..color = const Color(0xCCFFFFFF),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TunnelPainter old) => old.grown != grown || grown > 0;
}

/// The title bar both windows of the client have.
class _Bar extends StatelessWidget {
  const _Bar({required this.text, required this.buttons});

  final String text;
  final bool buttons;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _title,
    child: ColoredBox(
      color: const Color(0xFFF1F3F8),
      child: Row(
        children: [
          const SizedBox(width: 12),
          const Icon(Icons.connected_tv_rounded, size: 17, color: Color(0xFF2B7FD9)),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: stageText(context, 14, const Color(0xFF2A3247)))),
          for (final icon in [
            if (buttons) ...[Icons.remove_rounded, Icons.crop_square_rounded],
            Icons.close_rounded,
          ])
            SizedBox(width: 42, child: Icon(icon, size: 17, color: const Color(0xFF4A5268))),
        ],
      ),
    ),
  );
}

/// Where the account of the other computer is asked for.
class _Login extends StatelessWidget {
  const _Login({required this.model, required this.words});

  final RdpStageModel model;
  final RdpWords words;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF1B2338);
    const soft = Color(0xFF6A7389);
    Text line(String text, double size, Color color, [FontWeight weight = FontWeight.w500]) =>
        Text(text, style: stageText(context, size, color, weight: weight));
    Widget field(Rect at, Widget child, {bool focused = false}) => Positioned.fromRect(
      rect: at,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: focused ? const Color(0xFF2B7FD9) : const Color(0xFFC6CCDA),
            width: focused ? 2 : 1.2,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Align(alignment: Alignment.centerLeft, child: child),
        ),
      ),
    );
    final full = model.typed >= 8;
    return ColoredBox(
      color: Colors.white,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: _Bar(text: words.client, buttons: false),
          ),
          Positioned(
            left: 32,
            top: 52,
            child: line(words.loginTitle, 21, ink, FontWeight.w700),
          ),
          Positioned(
            left: 32,
            top: 82,
            child: line('${words.loginHint} ${model.address}', 14, soft),
          ),
          Positioned(left: 32, top: 111, child: line(words.user, 13, soft)),
          field(
            const Rect.fromLTWH(32, 131, 376, 44),
            line(words.userName, 16.5, ink),
          ),
          Positioned(left: 32, top: 186, child: line(words.password, 13, soft)),
          field(
            kLoginPassword,
            Row(
              children: [
                for (var i = 0; i < model.typed; i++)
                  Container(
                    width: 9,
                    height: 9,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: const BoxDecoration(color: ink, shape: BoxShape.circle),
                  ),
                if ((model.now.inMilliseconds ~/ 450).isEven)
                  Container(width: 1.8, height: 21, color: const Color(0xFF2B7FD9)),
              ],
            ),
            focused: true,
          ),
          Positioned.fromRect(
            rect: kLoginButton,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: full ? const Color(0xFF2B7FD9) : const Color(0xFFAFC9E8),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Center(child: line(words.ok, 16, Colors.white, FontWeight.w600)),
            ),
          ),
        ],
      ),
    );
  }
}

/// The client with the desktop of the other computer in it.
class _Client extends StatelessWidget {
  const _Client({required this.model, required this.words});

  final RdpStageModel model;
  final RdpWords words;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      _Bar(text: '${model.address} - ${words.client}', buttons: true),
      Expanded(
        child: CustomPaint(
          size: Size.infinite,
          painter: _FarPainter(
            words,
            file: model.file,
            arrived: model.arrived,
            selected: model.selected,
          ),
        ),
      ),
    ],
  );
}

/// The screen of the computer at the front desk: its desktop, or with [locked] at 1 the locked
/// screen it shows while somebody is signed in to it from elsewhere.
class _FarPainter extends CustomPainter {
  const _FarPainter(
    this.words, {
    this.locked = 0,
    this.file = 0,
    this.arrived = 0,
    this.selected = false,
  });

  final RdpWords words;
  final double locked;
  final double file;
  final double arrived;
  final bool selected;

  @override
  void paint(Canvas canvas, Size size) {
    const full = kFarSize;
    canvas
      ..save()
      ..scale(size.width / full.width, size.height / full.height)
      ..clipRect(Offset.zero & full)
      ..drawRect(
        Offset.zero & full,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            full.bottomRight(Offset.zero),
            const [Color(0xFF3E2B63), Color(0xFF8A4C8C), Color(0xFFE58B6B)],
            const [0, 0.55, 1],
          ),
      );
    void light(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(full.width * x, full.height * y),
      r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.5),
    );
    light(0.8, 0.1, 210, const Color(0x55FFC98A));
    light(0.15, 0.95, 240, const Color(0x558E7BFF));
    if (locked < 1) _desktop(canvas);
    if (locked > 0) {
      canvas.saveLayer(
        Offset.zero & full,
        Paint()..color = Color.fromRGBO(0, 0, 0, locked),
      );
      canvas.drawRect(Offset.zero & full, Paint()..color = const Color(0xFF241B3D));
      light(0.8, 0.1, 260, const Color(0x66FFC98A));
      light(0.15, 0.95, 280, const Color(0x668E7BFF));
      const white = Colors.white;
      deskText(
        canvas,
        '10:08',
        const Offset(500, 190),
        size: 150,
        color: white,
        weight: FontWeight.w700,
        center: true,
      );
      deskText(canvas, words.day, const Offset(500, 305), size: 44, color: white, center: true);
      const lock = Rect.fromLTWH(464, 412, 72, 56);
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(lock, const Radius.circular(12)),
          Paint()..color = white,
        )
        ..drawArc(
          Rect.fromCenter(center: lock.topCenter, width: 42, height: 56),
          math.pi,
          math.pi,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..color = white,
        )
        ..restore();
    }
    canvas.restore();
  }

  void _desktop(Canvas canvas) {
    const full = kFarSize;
    final fill = Paint();
    if (selected) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(kFarFile, const Radius.circular(8)),
        fill..color = const Color(0x40FFFFFF),
      );
    }
    for (final (i, name) in [words.file, words.files].indexed) {
      final cell = kFarFile.shift(Offset(0, i * 118));
      final sheet = Rect.fromCenter(
        center: cell.center.translate(0, -14),
        width: 46,
        height: 56,
      );
      final tint = i == 0 ? const Color(0xFF1E9E72) : const Color(0xFF3F6FE0);
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(sheet, const Radius.circular(6)),
          fill..color = Colors.white,
        )
        ..drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTWH(sheet.left, sheet.top, sheet.width, 14),
            topLeft: const Radius.circular(6),
            topRight: const Radius.circular(6),
          ),
          fill..color = tint,
        );
      for (var row = 0; row < 3; row++) {
        canvas.drawRect(
          Rect.fromLTWH(sheet.left + 8, sheet.top + 22 + row * 10, 30, 3.4),
          fill..color = const Color(0xFFC2C9D8),
        );
      }
      deskText(
        canvas,
        name,
        Offset(cell.center.dx, cell.bottom - 14),
        size: 16,
        color: Colors.white,
        weight: FontWeight.w600,
        center: true,
      );
    }
    // The task bar.
    final bar = Rect.fromLTWH(0, full.height - 40, full.width, 40);
    canvas.drawRect(bar, fill..color = const Color(0xE61B1430));
    canvas
      ..drawCircle(Offset(full.width / 2 - 24, bar.center.dy), 11, fill..color = Colors.white70)
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(full.width / 2 + 16, bar.center.dy),
            width: 24,
            height: 24,
          ),
          const Radius.circular(6),
        ),
        fill..color = const Color(0xFF1E9E72),
      );
    deskText(
      canvas,
      '10:08',
      Offset(full.width - 18, bar.center.dy),
      size: 16,
      color: Colors.white,
      right: true,
    );
    if (file > 0) _list(canvas);
  }

  /// The list of visitors.
  void _list(Canvas canvas) {
    const window = _farWindow;
    canvas
      ..saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, file))
      ..translate(window.center.dx, window.center.dy)
      ..scale(0.92 + 0.08 * file)
      ..translate(-window.center.dx, -window.center.dy);
    final shape = RRect.fromRectAndRadius(window, const Radius.circular(9));
    final fill = Paint();
    canvas
      ..drawRRect(
        shape.shift(const Offset(0, 14)),
        Paint()
          ..color = const Color(0x66100A20)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      )
      ..drawRRect(shape, fill..color = Colors.white)
      ..save()
      ..clipRRect(shape)
      ..drawRect(
        Rect.fromLTWH(window.left, window.top, window.width, 46),
        fill..color = const Color(0xFF1E9E72),
      );
    deskText(
      canvas,
      words.file,
      Offset(window.left + 20, window.top + 23),
      size: 20,
      color: Colors.white,
      weight: FontWeight.w700,
    );
    final cross = Paint()
      ..color = Colors.white
      ..strokeWidth = 2;
    final close = Offset(window.right - 26, window.top + 23);
    canvas
      ..drawLine(close.translate(-6, -6), close.translate(6, 6), cross)
      ..drawLine(close.translate(6, -6), close.translate(-6, 6), cross);
    final columns = [window.left + 24, window.left + 140, window.left + 320, kFarMark.left + 8];
    const ink = Color(0xFF1B2338);
    for (final (i, name) in words.columns.indexed) {
      deskText(
        canvas,
        name,
        Offset(columns[i], _farRowTop),
        size: 16,
        color: const Color(0xFF6A7389),
        weight: FontWeight.w600,
      );
    }
    for (final (i, row) in words.visitors.indexed) {
      final top = _farRowTop + 42 + i * _farRow;
      final y = top + _farRow / 2;
      canvas.drawRect(
        Rect.fromLTWH(window.left, top, window.width, 1),
        fill..color = const Color(0xFFE4E8F0),
      );
      if (i == 2 && arrived > 0) {
        canvas.drawRect(
          Rect.fromLTWH(window.left, top + 1, window.width, _farRow - 1),
          fill..color = const Color(0xFFE6F6EF).withValues(alpha: arrived),
        );
      }
      for (final (c, text) in row.indexed) {
        deskText(canvas, text, Offset(columns[c], y), size: 20, color: ink);
      }
      final done = i < 2
          ? 1.0
          : i == 2
          ? arrived
          : 0.0;
      final mark = Rect.fromLTWH(kFarMark.left, y - 18, kFarMark.width, 36);
      canvas.drawRRect(
        RRect.fromRectAndRadius(mark, const Radius.circular(18)),
        fill..color = Color.lerp(const Color(0xFFE9ECF3), const Color(0xFF1E9E72), done)!,
      );
      deskText(
        canvas,
        done > 0.5 ? words.arrived : words.expected,
        mark.center,
        size: 17,
        color: Color.lerp(const Color(0xFF6A7389), Colors.white, done)!,
        weight: FontWeight.w600,
        center: true,
      );
    }
    canvas
      ..restore()
      ..restore();
  }

  @override
  bool shouldRepaint(_FarPainter old) =>
      old.locked != locked ||
      old.file != file ||
      old.arrived != arrived ||
      old.selected != selected;
}
