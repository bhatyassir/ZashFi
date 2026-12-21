import 'package:timezone/data/latest_all.dart' as data;
import 'package:timezone/timezone.dart' as tz;

import '../router/router_reader.dart';

const _timerFields = {
  'name': 'ZashFi internet timer',
  'src': 'lan',
  'dest': 'wan',
  'proto': 'all',
  'target': 'REJECT',
  'enabled': '1',
};

final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');

Map<String, String> timerValues(String mac, String date) => {..._timerFields, 'src_mac': mac, 'start_date': date};

String _stamp(DateTime time) => time.toIso8601String().substring(0, 19);

DateTime? _parseStamp(Object? value) {
  if (value is! String || value.length != 19) return null;
  // Use UTC as a container for the router's wall-clock fields, independent of the phone.
  final time = DateTime.tryParse('${value}Z');
  if (time == null || time.year < 1970 || time.year >= 2038 || _stamp(time) != value) return null;
  return time;
}

bool isTimerRule(Map<String, dynamic> values) {
  final mac = values['src_mac'];
  return mac is String &&
      _mac.hasMatch(mac) &&
      values.length == _timerFields.length + 2 &&
      _timerFields.entries.every((e) => values[e.key] == e.value) &&
      _parseStamp(values['start_date']) != null;
}

final _locations = () {
  data.initializeTimeZones();
  return tz.timeZoneDatabase.locations;
}();

String? routerZone(UciSection? system) {
  final name = system?.opt('zonename')?.replaceAll(' ', '_');
  if (name != null && name.isNotEmpty) return _locations.containsKey(name) ? name : null;
  return const {'UTC', 'UTC0', 'GMT0'}.contains(system?.opt('timezone')) ? 'UTC' : null;
}

// A repeated or skipped local time cannot identify a single cutoff. nft also
// looks up the offset at the wall-clock fields interpreted as UTC.
DateTime? _cutoff(DateTime wall, tz.Location zone) {
  final offsets = zone.zones.map((z) => z.offset).toSet();
  final valid = offsets.where((offset) => zone.timeZone(wall.subtract(offset).millisecondsSinceEpoch).offset == offset);
  final offset = valid.singleOrNull;
  if (offset == null || offset != zone.timeZone(wall.millisecondsSinceEpoch).offset) return null;
  return wall.subtract(offset);
}

String? timerStamp(DateTime end, String zoneName) {
  final zone = _locations[zoneName];
  if (zone == null) return null;
  final wall = end.toUtc().add(zone.timeZone(end.millisecondsSinceEpoch).offset);
  if (wall.year < 1970 || wall.year >= 2038 || _cutoff(wall, zone) == null) return null;
  return _stamp(wall);
}

String phoneCutoff(DateTime end) => '${_stamp(end.toLocal()).replaceFirst('T', ' ')} (phone time)';

class InternetTimer {
  const InternetTimer(this.id, this.mac, this.end);
  final String id, mac;
  final DateTime end;

  bool get expired => !end.isAfter(DateTime.now());

  static InternetTimer? read(UciSection section, String? zoneName) {
    if (section.type != 'rule' || section.opt('name') != _timerFields['name'] || zoneName == null) return null;
    final zone = _locations[zoneName];
    final options = section.options.map((k, v) => MapEntry(k, v.singleOrNull));
    options.putIfAbsent('enabled', () => '1');
    if (zone == null || !isTimerRule(options)) return null;
    final end = _cutoff(_parseStamp(options['start_date'])!, zone);
    return end == null ? null : InternetTimer(section.id, options['src_mac']!.toUpperCase(), end);
  }
}
