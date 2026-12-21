import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/util/kv_store.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../shell_nav.dart';

/*
 * Three ways to move between the app's pages, picked from the top bar's menu:
 *
 *  - Tabs: the plain bottom bar.
 *  - Crown: every page sits on a big wheel at the bottom. Drag it sideways (it clicks as each
 *    page passes the pin) or tap an icon.
 *  - Carousel: pages stand on a turntable above the content. Spin it and the front card opens.
 *
 * All three drive the same [ShellNavState], so back, history and deep links behave the same.
 */

enum NavStyle {
  tabs('Tabs', 'The classic bar along the bottom.'),
  crown('Crown', 'A wheel at the bottom. Drag it sideways or tap a page.'),
  carousel('Carousel', 'Pages spin on a turntable at the top. Flick it to change page.');

  const NavStyle(this.label, this.description);
  final String label, description;

  static NavStyle parse(String? v) => NavStyle.values.where((s) => s.name == v).firstOrNull ?? NavStyle.tabs;
}

/// Remembers the chosen [NavStyle] on this phone.
class NavStyleStore {
  NavStyleStore(this.store);
  final KeyValueStore store;
  static const _key = 'nav_style';

  late final ValueNotifier<NavStyle> current = ValueNotifier(NavStyle.parse(store.getString(_key)));

  Future<void> set(NavStyle s) async {
    current.value = s;
    await store.setString(_key, s.name);
  }
}

/// One page on the crown or the carousel.
class ShellDestination {
  const ShellDestination(this.label, this.icon, this.open, this.isOn);
  final String label;
  final SfIconData icon;
  final ShellNavState Function(ShellNavState) open;
  final bool Function(ShellNavState) isOn;
}

bool _morePageIs<T>(ShellNavState n) => n.tab == MainTab.more && n.morePage is T;

/// The pages on the wheel, in order. More is last and catches every other screen.
final List<ShellDestination> shellDestinations = [
  ShellDestination('Home', SfIcons.home, (n) => n.select(MainTab.home), (n) => n.tab == MainTab.home),
  ShellDestination('Devices', SfIcons.devices, (n) => n.select(MainTab.devices), (n) => n.tab == MainTab.devices),
  ShellDestination('Wi-Fi', SfIcons.wifi, (n) => n.select(MainTab.wifi), (n) => n.tab == MainTab.wifi),
  ShellDestination('AdGuard', SfIcons.shield, (n) => n.select(MainTab.adGuard), (n) => n.tab == MainTab.adGuard),
  ShellDestination('Family', SfIcons.users, (n) => n.select(MainTab.parental), (n) => n.tab == MainTab.parental),
  ShellDestination('App Store', SfIcons.bag, (n) => n.openMore(const MoreAppStore()), _morePageIs<MoreAppStore>),
  ShellDestination('Speed test', SfIcons.gauge, (n) => n.openMore(const MoreSpeedTest()), _morePageIs<MoreSpeedTest>),
  ShellDestination('Diagnostics', SfIcons.tools, (n) => n.openMore(const MoreDiagnostics()), _morePageIs<MoreDiagnostics>),
  ShellDestination('Backup', SfIcons.archive, (n) => n.openMore(const MoreBackup()), _morePageIs<MoreBackup>),
  ShellDestination('Activity', SfIcons.chart, (n) => n.openMore(const MoreActivity()), _morePageIs<MoreActivity>),
  ShellDestination('Settings', SfIcons.settings, (n) => n.openMore(const MoreSettings()), _morePageIs<MoreSettings>),
  ShellDestination('More', SfIcons.more, (n) => n.select(MainTab.more), (n) => n.tab == MainTab.more),
];

/// The wheel position for a screen: the first page that claims it.
int destinationIndex(ShellNavState nav) {
  final i = shellDestinations.indexWhere((d) => d.isOn(nav));
  return i < 0 ? 0 : i;
}

/// Wraps [i] into 0..n-1.
int wrapIndex(int i, int n) => ((i % n) + n) % n;

/// The rotation (in steps) closest to [from] that puts page [k] at the front of an n-page ring.
double nearestTurn(double from, int k, int n) {
  final base = -k.toDouble();
  final turns = ((from - base) / n).round();
  return base + turns * n;
}

// ---------------------------------------------------------------------------------------------
// Crown
// ---------------------------------------------------------------------------------------------

/// A big wheel along the bottom with every page on its rim.
class CrownBar extends StatefulWidget {
  const CrownBar({super.key, required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;

  static const height = 126.0;

  @override
  State<CrownBar> createState() => _CrownBarState();
}

class _CrownBarState extends State<CrownBar> {
  static const _radius = 300.0;
  static const _stepDeg = 13.0;
  static const _pxPerStep = 45.0;

  double? _drag;
  double _base = 0;
  int _lastTick = 0;

  int get _n => shellDestinations.length;

  void _start(DragStartDetails d) {
    _base = widget.selected.toDouble();
    _lastTick = widget.selected;
    setState(() => _drag = _base);
  }

  void _update(DragUpdateDetails d) {
    final next = ((_drag ?? _base) - d.delta.dx / _pxPerStep).clamp(-0.4, _n - 0.6);
    final tick = next.round();
    if (tick != _lastTick) {
      _lastTick = tick;
      HapticFeedback.selectionClick();
    }
    setState(() => _drag = next);
  }

  void _end(DragEndDetails d) {
    // A flick carries on a little, like a real dial.
    final fling = -(d.primaryVelocity ?? 0) / 1600;
    final k = ((_drag ?? _base) + fling).round().clamp(0, _n - 1);
    setState(() => _drag = null);
    if (k != widget.selected) widget.onSelect(k);
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final target = _drag ?? widget.selected.toDouble();
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Semantics(
      container: true,
      label: 'Pages',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: _start,
        onHorizontalDragUpdate: _update,
        onHorizontalDragEnd: _end,
        onHorizontalDragCancel: () => setState(() => _drag = null),
        child: Container(
          height: CrownBar.height + bottomInset,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [c.surface, c.surface, c.surface.withValues(alpha: 0)],
              stops: const [0, 0.6, 1],
            ),
          ),
          child: ClipRect(
            child: LayoutBuilder(
              builder: (context, box) {
                final cx = box.maxWidth / 2;
                const rimTop = 36.0;
                final centre = Offset(cx, rimTop + _radius);
                return TweenAnimationBuilder<double>(
                  tween: Tween(end: target),
                  duration: _drag != null ? Duration.zero : const Duration(milliseconds: 450),
                  curve: const Cubic(0.2, 0.8, 0.2, 1),
                  builder: (context, pos, _) {
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // The wheel's rim.
                        Positioned(
                          left: centre.dx - _radius,
                          top: rimTop,
                          width: _radius * 2,
                          height: _radius * 2,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: c.line),
                              gradient: RadialGradient(
                                center: Alignment.topCenter,
                                radius: 0.6,
                                colors: [c.accentSoft.withValues(alpha: 0.9), c.surface.withValues(alpha: 0)],
                              ),
                            ),
                          ),
                        ),
                        // The pin that marks the chosen page.
                        Positioned(
                          left: cx - 3,
                          top: rimTop - 7,
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: c.accent,
                              shape: BoxShape.circle,
                              boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.6), blurRadius: 8)],
                            ),
                          ),
                        ),
                        for (var i = 0; i < _n; i++) _item(context, c, i, pos, centre),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, SfColors c, int i, double pos, Offset centre) {
    final off = i - pos;
    if (off.abs() > 3.4) return const SizedBox.shrink();
    final a = off * _stepDeg * math.pi / 180;
    // Sit on the rim, a little inside it.
    const r = _radius - 6;
    final p = centre + Offset(math.sin(a) * r, -math.cos(a) * r);
    final on = i == widget.selected && _drag == null;
    final near = (off.abs() < 0.5);
    final color = on || (near && _drag != null) ? c.accent : c.muted;
    final d = shellDestinations[i];
    const w = 72.0, h = 52.0;
    return Positioned(
      left: p.dx - w / 2,
      top: p.dy - 4,
      width: w,
      height: h,
      child: Opacity(
        opacity: (1 - off.abs() * 0.2).clamp(0.0, 1.0),
        child: Semantics(
          button: true,
          selected: on,
          label: d.label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onSelect(i);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: on ? [BoxShadow(color: c.accent.withValues(alpha: 0.35), blurRadius: 12)] : const [],
                  ),
                  child: SfIcon(d.icon, size: 22, color: color),
                ),
                const SizedBox(height: 3),
                Text(
                  d.label,
                  maxLines: 1,
                  overflow: TextOverflow.visible,
                  softWrap: false,
                  style: TextStyle(
                    color: color,
                    fontFamily: sfBodyFont,
                    fontSize: 10.5,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Carousel
// ---------------------------------------------------------------------------------------------

/// Pages standing on a turntable. Spin it sideways; the card that stops at the front opens.
class CarouselStage extends StatefulWidget {
  const CarouselStage({super.key, required this.selected, required this.onSelect, required this.summaries});
  final int selected;
  final ValueChanged<int> onSelect;

  /// A short live line per page (index to text), shown at the bottom of each card.
  final String? Function(int) summaries;

  static const height = 196.0;

  @override
  State<CarouselStage> createState() => _CarouselStageState();
}

class _CarouselStageState extends State<CarouselStage> {
  static const _cardW = 112.0, _cardH = 156.0, _radius = 215.0;
  static const _degPerPx = 0.35;

  int get _n => shellDestinations.length;
  double get _stepDeg => 360 / _n;

  /// The ring's turn, in pages (negative k puts page k at the front).
  late double _turn = -widget.selected.toDouble();
  double? _dragStart;
  double _dragDx = 0;
  int _lastTick = 0;

  @override
  void didUpdateWidget(CarouselStage old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected && _dragStart == null) {
      _turn = nearestTurn(_turn, widget.selected, _n);
    }
  }

  double get _shown => _dragStart == null ? _turn : _dragStart! + _dragDx * _degPerPx / _stepDeg;

  void _start(DragStartDetails d) {
    setState(() {
      _dragStart = _turn;
      _dragDx = 0;
      _lastTick = (-_turn).round();
    });
  }

  void _update(DragUpdateDetails d) {
    setState(() => _dragDx += d.delta.dx);
    final tick = (-_shown).round();
    if (tick != _lastTick) {
      _lastTick = tick;
      HapticFeedback.selectionClick();
    }
  }

  void _end(DragEndDetails d) {
    final fling = (d.primaryVelocity ?? 0) * _degPerPx / _stepDeg / 6;
    final landed = (_shown + fling).roundToDouble();
    final k = wrapIndex((-landed).round(), _n);
    setState(() {
      _dragStart = null;
      _turn = landed;
    });
    if (k != widget.selected) widget.onSelect(k);
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _start,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: () => setState(() => _dragStart = null),
      child: SizedBox(
        width: double.infinity,
        height: CarouselStage.height,
        child: ClipRect(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _shown),
            duration: _dragStart != null ? Duration.zero : const Duration(milliseconds: 650),
            curve: const Cubic(0.2, 0.8, 0.2, 1),
            builder: (context, turn, _) {
              // Paint the far cards first so the front one sits on top.
              final order = [for (var i = 0; i < _n; i++) i]
                ..sort((a, b) => math.cos(_angle(a, turn)).compareTo(math.cos(_angle(b, turn))));
              return Stack(
                alignment: Alignment.topCenter,
                clipBehavior: Clip.none,
                children: [
                  // A soft glow under the front card.
                  Positioned(
                    left: 40,
                    right: 40,
                    bottom: 4,
                    height: 22,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(40),
                        gradient: RadialGradient(colors: [c.accent.withValues(alpha: 0.22), c.accent.withValues(alpha: 0)]),
                      ),
                    ),
                  ),
                  for (final i in order) _card(context, c, i, turn),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  double _angle(int i, double turn) => (i + turn) * _stepDeg * math.pi / 180;

  Widget _card(BuildContext context, SfColors c, int i, double turn) {
    final a = _angle(i, turn);
    if (math.cos(a) < 0.15) return const SizedBox.shrink();
    final front = wrapIndex((-turn).round(), _n) == i;
    final d = shellDestinations[i];
    final m = Matrix4.identity()
      ..setEntry(3, 2, 1 / 900)
      ..translateByDouble(0, 0, _radius, 1)
      ..rotateY(-a)
      ..translateByDouble(0, 0, -_radius, 1);
    final ink = front ? c.accentInk : c.ink;
    final summary = widget.summaries(i);
    return Positioned(
      top: 14,
      width: _cardW,
      height: _cardH,
      child: Transform(
        transform: m,
        alignment: Alignment.center,
        child: Semantics(
          button: true,
          selected: front,
          label: d.label,
          child: GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _turn = nearestTurn(_turn, i, _n));
              widget.onSelect(i);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              padding: const EdgeInsets.fromLTRB(11, 12, 10, 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: front ? [Color.lerp(c.accent, Colors.white, c.isDark ? 0.15 : 0.12)!, c.accent] : [c.surface, c.sunk],
                ),
                border: Border.all(color: front ? c.accent : c.line),
                boxShadow: front
                    ? [BoxShadow(color: c.accent.withValues(alpha: 0.22), blurRadius: 22, offset: const Offset(0, 6))]
                    : const [],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: front ? Colors.black.withValues(alpha: 0.10) : c.accentSoft,
                    ),
                    child: SfIcon(d.icon, size: 22, color: front ? c.accentInk : c.accent),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    d.label,
                    maxLines: 2,
                    style: TextStyle(fontFamily: sfDisplayFont, fontWeight: FontWeight.w600, fontSize: 15, height: 1.1, color: ink),
                  ),
                  const Spacer(),
                  if (summary != null)
                    Text(
                      summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: sfMonoFont,
                        fontSize: 10.5,
                        height: 1.25,
                        color: front ? c.accentInk.withValues(alpha: 0.75) : c.muted,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Picker
// ---------------------------------------------------------------------------------------------

/// Bottom sheet to choose how pages are shown.
Future<void> showNavStylePicker(BuildContext context, NavStyleStore store) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: SfTheme.of(context).surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (context) {
      final c = SfTheme.of(context);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: ValueListenableBuilder<NavStyle>(
            valueListenable: store.current,
            builder: (context, current, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'How to move between pages',
                  style: TextStyle(fontFamily: sfDisplayFont, fontWeight: FontWeight.w700, fontSize: 20, color: c.ink),
                ),
                const SizedBox(height: 4),
                Text('Try each one. You can switch back any time from this menu.', style: SfText.sub.copyWith(color: c.muted)),
                const SizedBox(height: 14),
                for (final s in NavStyle.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Material(
                      color: s == current ? c.accentSoft : c.sunk,
                      borderRadius: BorderRadius.circular(18),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () {
                          store.set(s);
                          Navigator.of(context).pop();
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
                                child: SfIcon(
                                  switch (s) {
                                    NavStyle.tabs => SfIcons.more,
                                    NavStyle.crown => SfIcons.gauge,
                                    NavStyle.carousel => SfIcons.arrows,
                                  },
                                  size: 22,
                                  color: c.accent,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      s.label,
                                      style: TextStyle(fontFamily: sfBodyFont, fontWeight: FontWeight.w600, fontSize: 16, color: c.ink),
                                    ),
                                    Text(s.description, style: SfText.sub.copyWith(color: c.muted)),
                                  ],
                                ),
                              ),
                              if (s == current) SfIcon(SfIcons.check, size: 22, color: c.accent),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
