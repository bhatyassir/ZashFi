import '../router/router_reader.dart';

/*
 * The router's temperature, read from the Linux sensor files every OpenWrt kernel exposes:
 *
 *   /sys/class/thermal/thermal_zone<N>/temp   (millidegrees C) and .../type (what it measures)
 *   /sys/class/hwmon/hwmon<N>/temp1_input     (millidegrees C) and .../name
 *
 * Many routers have none, and Wi-Fi chip sensors go quiet when their radio is off, so every
 * read is optional and "no sensors" is a normal answer.
 */

/// One sensor reading.
class TempSensor {
  const TempSensor(this.label, this.celsius);
  final String label;
  final double celsius;
}

enum TempLevel {
  normal('Normal'),
  warm('Warm'),
  hot('Hot');

  const TempLevel(this.label);
  final String label;
}

class RouterTemperature {
  const RouterTemperature(this.sensors);
  final List<TempSensor> sensors;

  static const none = RouterTemperature([]);

  bool get available => sensors.isNotEmpty;

  /// The hottest sensor: what matters for the router's health.
  TempSensor? get hottest => sensors.isEmpty ? null : sensors.reduce((a, b) => a.celsius >= b.celsius ? a : b);

  /// Routers are built for about 0 to 40 C outside and run their chips well above that.
  /// Most chips throttle near 100 C; 75 C and up is worth a look, 90 C and up needs action.
  static const warmAt = 75.0, hotAt = 90.0;

  TempLevel? get level {
    final t = hottest?.celsius;
    if (t == null) return null;
    if (t >= hotAt) return TempLevel.hot;
    if (t >= warmAt) return TempLevel.warm;
    return TempLevel.normal;
  }

  String get advice => switch (level) {
        TempLevel.hot => 'The router is very hot. Give it space and air: take it out of cupboards, off carpets and '
            'away from other electronics. If it stays this hot it may slow down or restart.',
        TempLevel.warm => 'The router is running warm. That is fine for a while, but make sure air can reach it.',
        TempLevel.normal => 'The router is at a comfortable temperature.',
        null => 'This router has no temperature sensors the app can read.',
      };
}

class Temperatures {
  Temperatures._();

  static const maxZones = 6;

  /// Every sensor file the app may read (and the router permission file allows).
  static final _path = RegExp(
      r'^/sys/class/(thermal/thermal_zone[0-9]/(temp|type)|hwmon/hwmon[0-9]/(temp[1-4]_input|name))$');

  static bool isAllowedPath(String path) => _path.hasMatch(path);

  static List<String> thermalPaths(int zone) =>
      ['/sys/class/thermal/thermal_zone$zone/temp', '/sys/class/thermal/thermal_zone$zone/type'];

  static List<String> hwmonPaths(int n) => ['/sys/class/hwmon/hwmon$n/temp1_input', '/sys/class/hwmon/hwmon$n/name'];

  /// Millidegrees (or, on a few drivers, whole degrees) to Celsius. Nonsense readings are dropped.
  static double? parseCelsius(String? raw) {
    final v = double.tryParse(raw?.trim() ?? '');
    if (v == null) return null;
    final c = v.abs() >= 1000 ? v / 1000 : v;
    if (c <= -40 || c >= 150) return null;
    return c;
  }

  /// A friendly name for a sensor's type or driver name.
  static String label(String? raw, String fallback) {
    final s = raw?.trim().toLowerCase() ?? '';
    if (s.isEmpty) return fallback;
    if (s.contains('cpu') || s.contains('soc') || s.contains('tsens') || s.contains('core')) return 'Processor';
    if (s.contains('ath') || s.contains('mt76') || s.contains('wifi') || s.contains('wlan') || s.contains('phy')) {
      return 'Wi-Fi chip';
    }
    if (s.contains('ddr') || s.contains('mem')) return 'Memory';
    if (s.contains('board') || s.contains('sys')) return 'Board';
    return fallback;
  }

  /// Reads every sensor. Missing files are skipped; the result may be empty.
  static Future<RouterTemperature> read(RouterReader reader) async {
    final sensors = <TempSensor>[];
    for (var z = 0; z < maxZones; z++) {
      final [tempPath, typePath] = thermalPaths(z);
      final t = parseCelsius(await reader.readFile(tempPath));
      if (t == null) {
        if (z > 0) break;
        continue;
      }
      sensors.add(TempSensor(label(await reader.readFile(typePath), 'Sensor ${z + 1}'), t));
    }
    for (var n = 0; n < maxZones; n++) {
      final [tempPath, namePath] = hwmonPaths(n);
      final t = parseCelsius(await reader.readFile(tempPath));
      if (t == null) {
        if (n > 0) break;
        continue;
      }
      sensors.add(TempSensor(label(await reader.readFile(namePath), 'Sensor ${sensors.length + 1}'), t));
    }
    return RouterTemperature(_dedupe(sensors));
  }

  /// The same chip often shows up in both places; keep one reading per label and value.
  static List<TempSensor> _dedupe(List<TempSensor> list) {
    final seen = <String>{};
    return [
      for (final s in list)
        if (seen.add('${s.label}|${s.celsius.round()}')) s,
    ];
  }

  static String text(double c) => '${c.round()} °C';
}
