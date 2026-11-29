import 'dart:convert';
import 'dart:math';

import '../../core/util/json.dart';
import '../../core/util/kv_store.dart';
import '../router/feature_changes.dart';
import '../router/router_changes.dart';
import 'devices.dart';

class FamilyDraft {
  const FamilyDraft(this.id, this.label);
  final String id, label;
  Map<String, dynamic> toJson() => {'id': id, 'label': label};
}

FamilyDraft? newFamilyDraft(String raw) {
  final label = raw.trim();
  if (label.isEmpty || label.length > 40 || label.codeUnits.any((c) => c < 32 || (c >= 127 && c < 160))) return null;
  return FamilyDraft(newFamilyId(), label);
}

final _random = Random.secure();
String newFamilyId() => List.generate(16, (_) => _random.nextInt(16).toRadixString(16)).join();

/// Family profiles that have no rules yet, kept on this phone per router.
class FamilyDraftStore {
  FamilyDraftStore(this._store);
  final KeyValueStore _store;
  String _key(String router) => 'family_drafts_$router';

  List<FamilyDraft> profiles(String router) => _unpack(_store.getString(_key(router)));

  Future<void> add(String router, FamilyDraft draft) =>
      _store.setString(_key(router), jsonEncode([...profiles(router), draft].map((d) => d.toJson()).toList()));

  Future<void> remove(String router, Set<String> ids) async {
    final remaining = profiles(router).where((d) => !ids.contains(d.id)).toList();
    if (remaining.isEmpty) {
      await _store.remove(_key(router));
    } else {
      await _store.setString(_key(router), jsonEncode(remaining.map((d) => d.toJson()).toList()));
    }
  }

  static List<FamilyDraft> _unpack(String? raw) {
    if (raw == null) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return list.mapNotNull((e) {
        final o = asObj(e);
        final id = asStr(o?['id']), label = asStr(o?['label']);
        return (id == null || label == null) ? null : FamilyDraft(id, label);
      });
    } catch (_) {
      return const [];
    }
  }
}

class FamilyProfile {
  const FamilyProfile(this.id, this.label, this.rules);
  final String id, label;
  final List<AccessRule> rules;

  List<AccessRule> get members => rules.where((r) => r.family?.kind == 'member').distinctBy((r) => r.mac);
  Set<String> get macs => members.map((r) => r.mac).toSet();
  bool get paused => members.isNotEmpty && members.every((r) => r.enabled);
  Map<String, List<AccessRule>> get schedules =>
      rules.where((r) => macs.contains(r.mac) && r.family?.isSchedule == true).groupBy((r) => r.family!.kind);
}

List<FamilyProfile> familyProfiles(List<AccessRule> rules, List<FamilyDraft> drafts) {
  final owned = <String, List<AccessRule>>{};
  for (final rule in rules) {
    final f = rule.family;
    if (f != null) owned.putIfAbsent(f.profileId, () => []).add(rule);
  }
  final configured = [
    for (final MapEntry(key: id, value: scoped) in owned.entries)
      FamilyProfile(id, (scoped.firstWhereOrNull((r) => r.family?.kind == 'member') ?? scoped.first).family!.label, scoped)
  ];
  final all = [
    ...configured,
    for (final d in drafts.where((d) => !owned.containsKey(d.id))) FamilyProfile(d.id, d.label, const []),
  ];
  final indexed = [for (var i = 0; i < all.length; i++) (i, all[i])]
    ..sort((a, b) {
      final c = a.$2.label.toLowerCase().compareTo(b.$2.label.toLowerCase());
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}

class FamilyChanges {
  FamilyChanges._();

  static final _macPattern = RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$');
  static final _zone = RegExp(r'^[A-Za-z0-9_]{1,32}$');

  static bool overrideActive(List<AccessRule> rules) => rules.any((r) => r.family?.kind == 'override' && r.enabled);

  static PlanResult assign(FamilyProfile profile, List<Device> chosen, List<AccessRule> rules) {
    if (chosen.isEmpty) return const PlanInvalid('Choose at least one device.');
    final assigned = rules.where((r) => r.family?.kind == 'member').map((r) => r.mac).toSet();
    if (chosen.any((d) => assigned.contains(d.mac) || !_macPattern.hasMatch(d.mac) || d.network?.sourceZone == null)) {
      return const PlanInvalid('Each device needs a known firewall zone and can belong to one profile.');
    }
    final override = overrideActive(rules);
    final ops = <UciOp>[];
    for (final device in chosen.distinctBy((d) => d.mac)) {
      final zone = device.network!.sourceZone!;
      ops.add(_addRule(profile, 'member', device.mac, zone, profile.paused));
      if (override) ops.add(_addRule(profile, 'override', device.mac, zone, true));
      for (final MapEntry(key: id, value: group) in profile.schedules.entries) {
        final rule = group.first;
        ops.add(_addRule(profile, id, device.mac, zone, rule.enabled, rule));
      }
    }
    return _plan('Assign devices to ${profile.label}?', [for (final d in chosen) ChangeLine(d.name, 'Unassigned', profile.label)],
        ops, 'This profile’s restrictions apply to the selected devices.');
  }

  static PlanResult profilePause(FamilyProfile profile) {
    final pause = !profile.paused;
    return _plan('${pause ? 'Pause' : 'Resume'} ${profile.label}?',
        [ChangeLine(profile.label, '', pause ? 'Paused' : 'Profile pause lifted')],
        [for (final r in profile.rules.where((r) => r.family?.kind == 'member')) _enabled(r, pause)],
        'Family-wide pause, device pauses and schedules are independent.');
  }

  static PlanResult familyPause(List<FamilyProfile> profiles, List<AccessRule> rules) {
    final overrides = rules.where((r) => r.family?.kind == 'override').toList();
    if (overrideActive(rules)) {
      return _plan(
          'Resume family internet?',
          [
            for (final p in profiles.where((p) => overrides.any((o) => o.family?.profileId == p.id && o.enabled)))
              ChangeLine(p.label, 'Family pause', 'Family pause lifted')
          ],
          [for (final o in overrides) UciDelete('firewall', o.id)],
          'Individual pauses and schedules still apply.');
    }
    final included = profiles.where((p) => p.members.isNotEmpty).toList();
    final ops = <UciOp>[
      for (final o in overrides) UciDelete('firewall', o.id),
      for (final profile in included)
        for (final m in profile.members) _addRule(profile, 'override', m.mac, m.sourceZone, true),
    ];
    if (included.isEmpty) return const PlanInvalid('Assign devices to a family profile first.');
    return _plan('Pause family internet?', [for (final p in included) ChangeLine(p.label, '', '${p.macs.length} devices paused')],
        ops, 'Only devices assigned to these profiles are affected. Resume family internet to lift this pause.');
  }

  static PlanResult addSchedule(FamilyProfile profile, String days, String from, String until) {
    final first = profile.members.firstOrNull;
    if (first == null) return const PlanInvalid('Assign a device before adding a schedule.');
    final validated = FeatureChanges.parentalSchedule(first.mac, days, from, until, {first.mac: profile.label});
    if (validated is! PlanReady) return validated;
    final values = (validated.plan.ops.single as UciAdd).values;
    if (values['start_time'] == values['stop_time']) return const PlanInvalid('Choose different start and end times.');
    final template = first.copyWith(
        days: values['weekdays'] as String? ?? '', from: values['start_time'].toString(), until: values['stop_time'].toString());
    final id = 'schedule-${newFamilyId()}';
    return _plan(
        'Schedule ${profile.label}?',
        [ChangeLine(profile.label, '', '${template.days.nullIfBlank ?? 'Every day'} · ${template.from}–${template.until}')],
        [for (final m in profile.members) _addRule(profile, id, m.mac, m.sourceZone, true, template)],
        'The schedule follows the router’s clock.');
  }

  static PlanResult schedule(FamilyProfile profile, String key, bool? enable) {
    final action = switch (enable) { null => 'Remove', true => 'Enable', false => 'Disable' };
    final ops = [
      for (final rule in profile.schedules[key] ?? const <AccessRule>[])
        enable == null ? UciDelete('firewall', rule.id) as UciOp : _enabled(rule, enable)
    ];
    return _plan('$action schedule for ${profile.label}?', [ChangeLine('Schedule', '', action)], ops);
  }

  static PlanResult removeMember(FamilyProfile profile, String mac, String label) => _plan(
      'Remove $label from ${profile.label}?',
      [ChangeLine(label, profile.label, 'Unassigned')],
      [for (final r in profile.rules.where((r) => r.mac == mac)) UciDelete('firewall', r.id)],
      profile.macs.length == 1
          ? 'Removing the last device also removes this profile. Individual device rules still apply.'
          : 'Individual device rules still apply.');

  static PlanResult deleteProfile(FamilyProfile profile) => _plan('Remove ${profile.label}?',
      [ChangeLine(profile.label, 'Family profile', 'Removed')], [for (final r in profile.rules) UciDelete('firewall', r.id)],
      'Individual device rules still apply.');

  static UciOp _enabled(AccessRule rule, bool enable) => UciSet('firewall', rule.id, {'enabled': enable ? '1' : '0'});

  static UciAdd _addRule(FamilyProfile profile, String kind, String mac, String zone, bool enabled, [AccessRule? schedule]) {
    if (!(_macPattern.hasMatch(mac) && _zone.hasMatch(zone) && zone != 'wan')) {
      throw ArgumentError('Bad family rule target');
    }
    final values = <String, Object>{
      'name': FamilyTag(profile.id, kind, profile.label).ruleName(),
      'src': zone,
      'dest': 'wan',
      'src_mac': mac,
      'proto': 'all',
      'target': 'REJECT',
      'enabled': enabled ? '1' : '0',
      if (schedule != null && schedule.days.isNotBlank) 'weekdays': schedule.days,
      if (schedule != null) 'start_time': schedule.from,
      if (schedule != null) 'stop_time': schedule.until,
    };
    return UciAdd('firewall', 'rule', values);
  }

  static String _opKey(UciOp op) => switch (op) {
        UciSet() => 'set|${op.config}|${op.section}|${jsonEncode(op.values)}',
        UciAdd() => 'add|${op.config}|${op.type}|${op.name}|${jsonEncode(op.values)}',
        UciDelete() => 'del|${op.config}|${op.section}',
        UciDeleteOption() => 'delopt|${op.config}|${op.section}|${op.option}',
        UciDeleteWhere() => 'delwhere|${op.config}|${op.type}|${jsonEncode(op.match)}',
      };

  static PlanResult _plan(String title, List<ChangeLine> lines, List<UciOp> ops, [String? note]) {
    if (ops.isEmpty) return const PlanInvalid('There are no profile rules to change.');
    return PlanReady(ChangePlan(title: title, lines: lines, ops: ops.distinctBy(_opKey), reloadFirewall: true, note: note));
  }
}
