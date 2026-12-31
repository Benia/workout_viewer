import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/palette.dart';

/// Raised surfaces: light from above, a gradient downwards and a thin light edge on top that
/// dies out below. Plates ([card], [panel]), the top bar ([bar]) and keys ([key], [keyOn]).
@immutable
class VolDeco extends Decoration {
  final List<Color> fill, rim;
  final double radius, rimWidth, alpha, shadow, mid;
  final Color shade;
  final bool hollow; // only the edge: what lies on it covers all the rest
  const VolDeco(this.fill, this.rim,
      {this.radius = 10, this.rimWidth = 1, this.alpha = 1, this.shadow = 0, this.mid = .5, this.shade = const Color(0x73000000), this.hollow = false});

  static Color _up(Color c, double k) => Color.lerp(c, Colors.white, k)!;
  static Color _dn(Color c, double k) => Color.lerp(c, Colors.black, k)!;

  /// The colour of the chosen theme; null: the classic one.
  static Color? _tint(bool dark) {
    final st = Palette.styles[Palette.style.clamp(0, Palette.styles.length - 1)];
    return dark ? st.night : st.day;
  }

  static VolDeco card(bool dark) => dark
      ? const VolDeco([Color(0xFF353535), Color(0xFF272727), Color(0xFF1B1B1B)],
          [Color(0xFF5E5E5E), Color(0xFF3A3A3A), Color(0xFF262626)],
          mid: .4)
      : const VolDeco([Color(0xFFFFFFFF), Color(0xFFF8F9FA), Color(0xFFEBEDF0)],
          [Color(0xFFFFFFFF), Color(0xFFD3D7DC), Color(0xFFB4BAC2)],
          shadow: 1.5, mid: .4, shade: Color(0x38000000));

  static VolDeco panel(bool dark) => dark
      ? const VolDeco([Color(0xFF333333), Color(0xFF1C1C1C)], [Color(0xFF5E5E5E), Color(0xFF2A2A2A)], radius: 6)
      : const VolDeco([Color(0xFFFFFFFF), Color(0xFFE6E8EB)], [Color(0xFFFFFFFF), Color(0xFFADB3BB)], radius: 6);

  static VolDeco bar(bool dark) {
    final c = _tint(dark);
    final l = c != null
        ? [_up(c, .14), _dn(c, .22)]
        : dark
            ? const [Color(0xFF353A42), Color(0xFF1F2226)]
            : const [Color(0xFFE6E9ED), Color(0xFFC3C8CF)];
    return VolDeco(l, l, radius: 0, rimWidth: 0);
  }

  /// Keys are neutral in every theme, so that the icons keep their colours.
  static VolDeco key(bool dark) => dark
      ? const VolDeco([Color(0xFF4C4F54), Color(0xFF33363A), Color(0xFF232527)],
          [Color(0xFF7E8287), Color(0xFF45484D), Color(0xFF17181A)],
          shadow: 1.5)
      : const VolDeco([Color(0xFFFFFFFF), Color(0xFFF1F3F5), Color(0xFFDADEE3)],
          [Color(0xFFFFFFFF), Color(0xFFC9CED5), Color(0xFFA4ABB4)],
          shadow: 1.5, shade: Color(0x4D000000));

  /// The classic theme and the graphite one: their own colours cannot be told from a key that is
  /// off, so what is on is blue there.
  static bool get _blue {
    final st = Palette.styles[Palette.style.clamp(0, Palette.styles.length - 1)];
    return st.day == null || st.id == 'graphite';
  }

  /// A key that is on. At night solid, in the colour of the theme; by day a soft fill and a rim of
  /// that colour. What stands on it takes [onInk].
  static VolDeco keyOn(bool dark) {
    if (dark) {
      if (!_blue) return main(true);
      const c = Color(0xFF2F6DB5);
      return VolDeco([_up(c, .26), c, _dn(c, .22)], [_up(c, .55), _up(c, .16), _dn(c, .32)], shadow: 1.5);
    }
    if (_blue) {
      return const VolDeco([Color(0xFFC4DCF5), Color(0xFFD8E8FA), Color(0xFFE8F2FD)],
          [Color(0xFF3F8AD6), Color(0xFF5B9FE3), Color(0xFF7DB5EC)],
          rimWidth: 1.4);
    }
    final t = _tint(false)!;
    return VolDeco([_up(t, .74), _up(t, .83), _up(t, .9)], [_up(t, .1), _up(t, .28), _up(t, .42)], rimWidth: 1.4);
  }

  /// Words and pictures on [keyOn].
  static Color onInk(bool dark) => dark
      ? Colors.white
      : _blue
          ? const Color(0xFF1565C0)
          : _tint(false)!;

  /// The main button of a window: solid, in the colour of the theme, white words.
  static VolDeco main(bool dark) {
    final t = _tint(dark);
    if (dark && t == null) {
      return const VolDeco([Color(0xFF56647E), Color(0xFF3F4A5F), Color(0xFF2B3341)],
          [Color(0xFF96A5C0), Color(0xFF5B6A85), Color(0xFF39445A)],
          shadow: 1.5);
    }
    final c = t == null ? const Color(0xFF3F78BE) : (dark ? _up(t, .10) : t);
    return VolDeco([_up(c, .26), c, _dn(c, .22)], [_up(c, .55), _up(c, .16), _dn(c, .32)],
        shadow: 1.5, shade: dark ? const Color(0x73000000) : const Color(0x4D000000));
  }

  VolDeco r(double radius) =>
      VolDeco(fill, rim, radius: radius, rimWidth: rimWidth, alpha: alpha, shadow: shadow, mid: mid, shade: shade);

  /// See-through, for what lies on the map.
  VolDeco a(double alpha) =>
      VolDeco(fill, rim, radius: radius, rimWidth: rimWidth, alpha: alpha, shadow: shadow, mid: mid, shade: shade);

  VolDeco get rimOnly => VolDeco(fill, rim,
      radius: radius, rimWidth: rimWidth, alpha: alpha, shadow: shadow, mid: mid, shade: shade, hollow: true);

  @override
  EdgeInsetsGeometry get padding => EdgeInsets.all(rimWidth);

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _VolPainter(this);

  // equal looks do not repaint
  @override
  bool operator ==(Object other) =>
      other is VolDeco &&
      other.radius == radius &&
      other.rimWidth == rimWidth &&
      other.alpha == alpha &&
      other.shadow == shadow &&
      other.mid == mid &&
      other.shade == shade &&
      other.hollow == hollow &&
      _same(other.fill, fill) &&
      _same(other.rim, rim);

  static bool _same(List<Color> a, List<Color> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(radius, rimWidth, alpha, shadow, mid, shade, hollow, Object.hashAll(fill), Object.hashAll(rim));
}

/// What [draw] paints round [r] (its corner at zero), painted once and kept as a picture under
/// [key]; [pad]: room for what sticks out. The picture is made for its very place between the
/// pixels, so that it is as sharp as the drawing itself; [glide]: it is on the way sideways, one
/// picture is laid between the pixels.
void ready(Canvas canvas, Rect r, Object key, void Function(Canvas) draw, {double pad = 6, bool glide = false}) {
  final dpr = WidgetsBinding.instance.platformDispatcher.implicitView?.devicePixelRatio ?? 1.0;
  final edge = (pad * dpr).ceilToDouble(); // whole pixels: figures are cut when they fall in between
  final x = r.left * dpr - edge, y = r.top * dpr - edge;
  final px = x.floorToDouble(), py = y.floorToDouble();
  final fx = glide ? 0.0 : ((x - px) * 16).round() / 16, fy = ((y - py) * 16).round() / 16;
  final w = (r.width * dpr + 2 * edge + 1).ceil(), h = (r.height * dpr + 2 * edge + 1).ceil();
  if (w * h > 2400 * 2400) {
    canvas.save();
    canvas.translate(r.left, r.top);
    draw(canvas);
    canvas.restore();
    return;
  }
  final img = _Plates.of((key, r.size, dpr, fx, fy), w, h, (c) {
    c.translate(fx + edge, fy + edge);
    c.scale(dpr);
    draw(c);
  });
  // on the screen the place may still fall right between two pixels (what is around starts at half
  // a pixel): a hair to one side, or some rows go up and some down and one of them is lost
  const hair = 1 / 32;
  if (glide) {
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Rect.fromLTWH(x / dpr, py / dpr, w / dpr, h / dpr), _slidePaint);
    return;
  }
  canvas.drawImageRect(img, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Rect.fromLTWH((px + hair) / dpr, (py + hair) / dpr, w / dpr, h / dpr), _plainPaint);
}

final _plainPaint = Paint()..filterQuality = FilterQuality.none;
final _slidePaint = Paint()..filterQuality = FilterQuality.low;

/// An icon with a soft shadow. The blur is worked out once: a text with a blurred shadow takes
/// passes of its own on the video chip in every frame.
class ShadeIcon extends StatelessWidget {
  final IconData icon;
  final double size, blur;
  final Color color, shade;
  const ShadeIcon(this.icon,
      {super.key, required this.size, required this.color, required this.shade, required this.blur});

  @override
  Widget build(BuildContext context) => CustomPaint(
      painter: _IconShade(icon, size, blur, shade), child: Icon(icon, size: size, color: color));
}

class _IconShade extends CustomPainter {
  final IconData icon;
  final double size, blur;
  final Color shade;
  const _IconShade(this.icon, this.size, this.blur, this.shade);

  static final _made = <(IconData, double, double, Color), ui.Image>{};
  static const _k = 3.0; // px in the picture for one of the screen's

  @override
  void paint(Canvas canvas, Size s) {
    final edge = blur * 3, side = size + 2 * edge;
    final img = _made[(icon, size, blur, shade)] ??= () {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec)..scale(_k);
      final tp = TextPainter(
          text: TextSpan(
              text: String.fromCharCode(icon.codePoint),
              style: TextStyle(
                  inherit: false,
                  fontSize: size,
                  height: 1,
                  leadingDistribution: TextLeadingDistribution.even,
                  color: const Color(0x00000000),
                  shadows: [Shadow(color: shade, blurRadius: blur)])
                  .copyWith(fontFamily: icon.fontFamily, package: icon.fontPackage)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, Offset(edge, edge));
      tp.dispose();
      final pic = rec.endRecording();
      final out = pic.toImageSync((side * _k).ceil(), (side * _k).ceil());
      pic.dispose();
      return out;
    }();
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, side * _k, side * _k),
        Rect.fromLTWH(-edge, -edge, side, side), Paint()..filterQuality = FilterQuality.low);
  }

  @override
  bool shouldRepaint(_IconShade old) =>
      old.icon != icon || old.size != size || old.blur != blur || old.shade != shade;
}

/// The edge of what fills a panel to the brim (the map): its corners rounded by covering them
/// with [ground], and the rim of the panel. Cheaper than cutting all that lies inside.
class PanelEdge extends CustomPainter {
  final VolDeco deco;
  final Color ground;
  const PanelEdge(this.deco, this.ground);

  @override
  void paint(Canvas canvas, Size s) {
    final all = Offset.zero & s, k = deco.radius + 1;
    final corners = Path();
    for (final o in [Offset.zero, Offset(s.width - k, 0), Offset(0, s.height - k), Offset(s.width - k, s.height - k)]) {
      corners.addRect(o & Size(k, k));
    }
    final inside = Path()
      ..addRRect(RRect.fromRectAndRadius(all.deflate(deco.rimWidth), Radius.circular(deco.radius - deco.rimWidth)));
    canvas.drawPath(Path.combine(PathOperation.difference, corners, inside), Paint()..color = ground);
    paintVol(canvas, all, deco.rimOnly);
  }

  @override
  bool shouldRepaint(PanelEdge old) => old.deco != deco || old.ground != ground;
}

/// Plates that are ready: a gradient costs the phone more than anything else on the screen when it
/// is worked out anew in every frame, a ready picture next to nothing.
class _Plates {
  static const _room = 40 << 20; // bytes
  static final _ready = <Object, ui.Image>{};
  static int _bytes = 0;

  static ui.Image of(Object key, int w, int h, void Function(Canvas) draw) {
    final old = _ready.remove(key);
    if (old != null) return _ready[key] = old; // the latest used one goes last
    final rec = ui.PictureRecorder();
    draw(Canvas(rec));
    final pic = rec.endRecording();
    final img = pic.toImageSync(w, h);
    pic.dispose();
    _ready[key] = img;
    _bytes += w * h * 4;
    while (_bytes > _room && _ready.length > 1) {
      final first = _ready.remove(_ready.keys.first)!;
      _bytes -= first.width * first.height * 4;
      first.dispose();
    }
    return img;
  }
}

class _VolPainter extends BoxPainter {
  final VolDeco d;
  _VolPainter(this.d);

  late final Paint _shadow = Paint()
    ..color = d.shade
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6);

  Shader _down(List<Color> l, double alpha, Size s) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: alpha == 1 ? l : [for (final c in l) c.withOpacity(alpha)],
        stops: l.length == 3 ? [0, d.mid, 1] : null,
      ).createShader(Offset.zero & s);

  /// The plate itself, its corner at zero.
  void _draw(Canvas canvas, Size s) {
    final shape = RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(d.radius));
    if (d.shadow > 0) canvas.drawRRect(shape.shift(Offset(0, d.shadow)), _shadow);
    if (!d.hollow) canvas.drawRRect(shape, Paint()..shader = _down(d.fill, d.alpha, s));
    if (d.rimWidth > 0) {
      canvas.drawRRect(
          shape.deflate(d.rimWidth / 2),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = d.rimWidth
            ..shader = _down(d.rim, 1, s));
    }
  }

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final s = configuration.size!;
    if (s.isEmpty) return;
    // a rim alone: a picture of it would be a large empty one to lay over
    if (d.hollow || s.width * s.height < 400) {
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      _draw(canvas, s);
      canvas.restore();
      return;
    }
    ready(canvas, offset & s, d, (c) => _draw(c, s));
  }
}

final _painters = <VolDeco, BoxPainter>{};

/// A raised plate inside the drawing of a CustomPainter.
void paintVol(Canvas canvas, Rect r, VolDeco d) =>
    (_painters[d] ??= d.createBoxPainter()).paint(canvas, r.topLeft, ImageConfiguration(size: r.size));

bool _dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

/// What the top bar lies on: `flexibleSpace` of an AppBar.
class VolBar extends StatelessWidget {
  const VolBar({super.key});
  @override
  Widget build(BuildContext context) =>
      DecoratedBox(decoration: VolDeco.bar(_dark(context)), child: const SizedBox.expand());
}

/// The raised look of an icon button; the button itself (tooltip, tap) stays round it.
class VolKey extends StatelessWidget {
  final Widget child;
  final bool on;
  final double w;
  const VolKey({super.key, required this.child, this.on = false, this.w = 34});
  @override
  Widget build(BuildContext context) {
    final d = _dark(context);
    return Container(
        width: w,
        height: 34,
        alignment: Alignment.center,
        decoration: (on ? VolDeco.keyOn(d) : VolDeco.key(d)).r(9),
        child: child);
  }
}

/// A raised button with words. [onTap] null: not available now.
class VolButton extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final bool on;
  final double height, fontSize;
  final EdgeInsets padding;
  const VolButton(this.text, this.onTap,
      {super.key,
      this.on = false,
      this.height = 44,
      this.fontSize = 15,
      this.padding = const EdgeInsets.symmetric(horizontal: 8)});

  /// One of several to choose from.
  const VolButton.chip(this.text, this.onTap, {super.key, this.on = false})
      : height = 34,
        fontSize = 13.5,
        padding = const EdgeInsets.symmetric(horizontal: 14);

  @override
  Widget build(BuildContext context) {
    final d = _dark(context), chip = height < 40;
    final button = DecoratedBox(
      decoration: on ? VolDeco.keyOn(d) : VolDeco.key(d),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            constraints: BoxConstraints(minHeight: height),
            padding: padding,
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: on || !chip ? FontWeight.w700 : FontWeight.w500,
                      color: on ? VolDeco.onInk(d) : Palette.of(d).text)),
            ),
          ),
        ),
      ),
    );
    return Semantics(
        button: true, selected: on, enabled: onTap != null, child: onTap == null ? Opacity(opacity: .5, child: button) : button);
  }
}

class VolSwitch extends StatelessWidget {
  final bool value;
  const VolSwitch(this.value, {super.key});

  static const _on = VolDeco([Color(0xFF3E78AB), Color(0xFF64B5F6)], [Color(0xFF2F5F8A), Color(0xFF8CCBFA)], radius: 13);
  static const _offNight =
      VolDeco([Color(0xFF0F0F0F), Color(0xFF1C1C1C)], [Color(0xFF3C3C3C), Color(0xFF424242)], radius: 13);
  static const _offDay =
      VolDeco([Color(0xFFB4B9C0), Color(0xFFD3D7DC)], [Color(0xFF9AA0A8), Color(0xFFE4E7EA)], radius: 13);
  static const _light =
      VolDeco([Color(0xFFFFFFFF), Color(0xFFB9C4D8)], [Color(0xFFFFFFFF), Color(0xFF8795B0)], shadow: 1);
  static const _grey =
      VolDeco([Color(0xFF919699), Color(0xFF4C4F54)], [Color(0xFFA5A9AC), Color(0xFF34373C)], shadow: 1);

  @override
  Widget build(BuildContext context) {
    final d = _dark(context);
    return Container(
      width: 44,
      height: 25,
      decoration: value ? _on : (d ? _offNight : _offDay),
      alignment: value ? Alignment.centerRight : Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox.square(dimension: 19, child: DecoratedBox(decoration: value || !d ? _light : _grey)),
    );
  }
}

/// A line with a switch at its end; the whole line is the button.
class VolSwitchTile extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget title;
  final Widget? subtitle;
  const VolSwitchTile({super.key, required this.value, required this.onChanged, required this.title, this.subtitle});
  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          toggled: value,
          child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: title,
              subtitle: subtitle,
              trailing: VolSwitch(value),
              onTap: () => onChanged(!value)),
        ),
      );
}

/// [t] with raised FilledButton (the colour of the theme) and OutlinedButton (neutral).
ThemeData withVolButtons(ThemeData t) {
  final d = t.brightness == Brightness.dark;
  ButtonStyle style(VolDeco Function(bool) look, Color ink) => ButtonStyle(
        backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(0),
        side: const WidgetStatePropertyAll(BorderSide.none),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled) ? ink.withOpacity(.45) : ink),
        backgroundBuilder: (_, s, child) {
          final deco = DecoratedBox(decoration: look(d), child: child);
          return s.contains(WidgetState.disabled) ? Opacity(opacity: .5, child: deco) : deco;
        },
      );
  return t.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: style(VolDeco.main, Colors.white)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: style(VolDeco.key, Palette.of(d).text)),
  );
}
