import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Line icons in the style of the approved mock: 24x24 grid, 1.7 stroke, round caps and
/// joins, no fill. Paths marked "mock" are copied from docs/design/router-app-mock.html;
/// the others are drawn in the same style.
@immutable
class SfIconData {
  const SfIconData(this.name, this.paths);
  final String name;
  final List<String> paths;

  String svg() =>
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#000" stroke-width="1.7" '
      'stroke-linecap="round" stroke-linejoin="round">${paths.map((d) => '<path d="$d"/>').join()}</svg>';
}

String _n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

String _rect(double x, double y, double w, double h, double r) =>
    'M${_n(x + r)} ${_n(y)}H${_n(x + w - r)}A${_n(r)} ${_n(r)} 0 0 1 ${_n(x + w)} ${_n(y + r)}V${_n(y + h - r)}'
    'A${_n(r)} ${_n(r)} 0 0 1 ${_n(x + w - r)} ${_n(y + h)}H${_n(x + r)}A${_n(r)} ${_n(r)} 0 0 1 ${_n(x)} ${_n(y + h - r)}'
    'V${_n(y + r)}A${_n(r)} ${_n(r)} 0 0 1 ${_n(x + r)} ${_n(y)}Z';

String _circle(double cx, double cy, double r) =>
    'M${_n(cx - r)} ${_n(cy)}a${_n(r)} ${_n(r)} 0 1 0 ${_n(2 * r)} 0a${_n(r)} ${_n(r)} 0 1 0 ${_n(-2 * r)} 0Z';

class SfIcons {
  static final home = SfIconData('Home', ['M4 11 12 4l8 7v8a1 1 0 0 1-1 1h-4v-6h-6v6H5a1 1 0 0 1-1-1z']);
  static final globe =
      SfIconData('Globe', [_circle(12, 12, 9), 'M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18']);
  static final shield = SfIconData('Shield', ['M12 3 5 6v5.5c0 4.3 2.9 7.9 7 9.5 4.1-1.6 7-5.2 7-9.5V6z', 'M9 12l2 2 4-4']);
  static final more = SfIconData('More', ['M5 12h.01M12 12h.01M19 12h.01']);
  static final moreVertical = SfIconData('MoreVertical', ['M12 5h.01M12 12h.01M12 19h.01']);
  static final routerLive = SfIconData(
      'RouterLive', [_rect(3, 13, 18, 7, 2), 'M7 16.5h.01M11 16.5h.01M8 9a6 6 0 0 1 8 0M5.5 6.5a10 10 0 0 1 13 0']);
  static final router = SfIconData('Router', [_rect(3, 13, 18, 7, 2), 'M7 16.5h.01M11 16.5h.01M8 9a6 6 0 0 1 8 0']);
  static final routerSaved = SfIconData('RouterSaved', [_rect(3, 13, 18, 7, 2), 'M7 16.5h.01M11 16.5h.01']);
  static final phone = SfIconData('Phone', [_rect(7, 3, 10, 18, 2), 'M11 18h2']);
  static final devices = SfIconData('Devices', [_rect(3, 5, 12, 9, 1.5), 'M2 17h14', _rect(17, 9, 5, 10, 1.2)]);
  static final wifi = SfIconData('Wifi', ['M5 12a10 10 0 0 1 14 0M8 15a6 6 0 0 1 8 0M2 9a14 14 0 0 1 20 0M12 19h.01']);
  static final chevronRight = SfIconData('ChevronRight', ['M9 6l6 6-6 6']);
  static final chevronLeft = SfIconData('ChevronLeft', ['M15 6l-6 6 6 6']);
  static final close = SfIconData('Close', ['M6 6l12 12M18 6 6 18']);
  static final sun = SfIconData('Sun', [
    _circle(12, 12, 4),
    'M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M19 5l-1.5 1.5m-11 11L5 19'
  ]);
  static final moon = SfIconData('Moon', ['M20 15.5A8.4 8.4 0 0 1 8.5 4 8.5 8.5 0 1 0 20 15.5z']);
  static final users =
      SfIconData('Users', [_circle(9, 7, 3), 'M3 20v-2a6 6 0 0 1 12 0v2M16 5a3 3 0 0 1 0 6M17 13a5 5 0 0 1 4 5v2']);
  static final laptop = SfIconData('Laptop', [_rect(4, 5, 16, 11, 1.5), 'M2 19h20']);
  static final tv = SfIconData('Tv', [_rect(3, 5, 18, 12, 2), 'M8 21h8M12 17v4']);
  static final gamepad = SfIconData('Gamepad', [
    'M7 8h10a4 4 0 0 1 4 4v2a3 3 0 0 1-5.4 1.8L14.5 14h-5l-1.1 1.8A3 3 0 0 1 3 14v-2a4 4 0 0 1 4-4z',
    'M7 11v3M5.5 12.5h3M16 11.5h.01M18 13h.01'
  ]);
  static final printer = SfIconData('Printer', ['M7 9V3h10v6', _rect(3, 9, 18, 8, 2), _rect(7, 14, 10, 7, 1)]);
  static final speaker = SfIconData('Speaker', [_rect(6, 3, 12, 18, 2), _circle(12, 14, 3), 'M12 7h.01']);
  static final camera = SfIconData('Camera', [_rect(3, 7, 18, 13, 2), _circle(12, 13.5, 3.5), 'M8 7l1.5-3h5L16 7']);
  static final bulb = SfIconData(
      'Bulb', ['M9 18h6M10 21h4M12 3a6 6 0 0 0-3.5 10.9c.6.5 1 1.2 1 2V16h5v-.1c0-.8.4-1.5 1-2A6 6 0 0 0 12 3z']);
  static final lock = SfIconData('Lock', [_rect(5, 11, 14, 10, 2), 'M8 11V7a4 4 0 0 1 8 0v4']);
  static final chart = SfIconData('Chart', ['M3 20h18', 'M6 16v-4M10 16V8M14 16v-6M18 16V5']);
  static final bolt = SfIconData('Bolt', ['M13 2 4 14h7l-1 8 9-12h-7z']);
  static final ban = SfIconData('Ban', [_circle(12, 12, 9), 'M5.6 5.6l12.8 12.8']);
  static final check = SfIconData('Check', [_circle(12, 12, 9), 'M8 12l3 3 5-6']);
  static final pencil = SfIconData('Pencil', ['M4 20h4L19 9l-4-4L4 16z', 'M13.5 6.5l4 4']);
  static final pin = SfIconData('Pin', ['M12 21s-7-6.2-7-12a7 7 0 0 1 14 0c0 5.8-7 12-7 12z', _circle(12, 9, 2.5)]);
  static final port = SfIconData('Port', [_rect(4, 6, 16, 13, 2), 'M8 19v-4h8v4M9 10h.01M12 10h.01M15 10h.01']);
  static final link = SfIconData(
      'Link', ['M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1', 'M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1']);
  static final tools =
      SfIconData('Tools', ['M14.7 6.3a4 4 0 0 0-5.4 5.4L3 18l3 3 6.3-6.3a4 4 0 0 0 5.4-5.4l-2.6 2.6-2.4-.6-.6-2.4z']);
  static final chip = SfIconData(
      'Chip', [_rect(6, 6, 12, 12, 2), 'M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4']);
  static final search = SfIconData('Search', [_circle(11, 11, 6.5), 'M16 16l4.5 4.5']);
  static final gauge = SfIconData('Gauge', ['M4 17a8 8 0 1 1 16 0', 'M12 17l4-6', 'M12 17h.01']);
  static final bag = SfIconData('Bag', ['M5 8h14l-1 12H6z', 'M9 8V6a3 3 0 0 1 6 0v2']);
  static final archive =
      SfIconData('Archive', [_rect(3, 4, 18, 5, 1.5), 'M5 9v10a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V9', 'M10 13h4']);
  static final arrows = SfIconData('Arrows', ['M7 4v16M7 20l-3-3M7 20l3-3', 'M17 20V4M17 4l-3 3M17 4l3 3']);
  static final settings = SfIconData('Settings', [
    _circle(12, 12, 3),
    'M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6l1.4 1.4M17 17l1.4 1.4M5.6 18.4 7 17M17 7l1.4-1.4'
  ]);
}

/// Draws an [SfIconData] tinted with [color].
class SfIcon extends StatelessWidget {
  const SfIcon(this.icon, {super.key, this.size = 24, this.color, this.semanticLabel});
  final SfIconData icon;
  final double size;
  final Color? color;
  final String? semanticLabel;

  static final Map<String, String> _cache = {};

  @override
  Widget build(BuildContext context) {
    final svg = _cache.putIfAbsent(icon.name, icon.svg);
    return SvgPicture.string(
      svg,
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color ?? IconTheme.of(context).color ?? const Color(0xFF888888), BlendMode.srcIn),
      semanticsLabel: semanticLabel,
      excludeFromSemantics: semanticLabel == null,
    );
  }
}
