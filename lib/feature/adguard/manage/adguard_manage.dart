// AdGuard Home management. Feature list from JGeek00/adguard-home-manager (Apache-2.0;
// reference only, no code copied). Calls, methods and bodies from AdGuard Home
// openapi/openapi.yaml (master, read 2026-11-17). Every change is an [AgAction] that is only
// performed after the owner confirms it.

import 'package:flutter/foundation.dart';

import '../../../core/adguard/adguard_api.dart';
import '../../../core/adguard/adguard_error.dart';
import '../../../core/util/json.dart';
import '../../../ui/theme/tokens.dart';
import '../../router/feature_models.dart';

enum AgPage {
  filters('filters', 'Blocklists', 'Lists of blocked and allowed sites'),
  rules('rules', 'Custom rules', 'Your own block and allow rules; check a site'),
  services('services', 'Blocked services', 'Block apps and sites by name'),
  clients('clients', 'Clients', 'Devices AdGuard knows'),
  access('access', 'Access', 'Devices and names refused by AdGuard'),
  rewrites('rewrites', 'DNS rewrites', 'Your own names for addresses'),
  dns('dns', 'DNS settings', 'Upstream servers, cache, test'),
  logs('logs', 'Log and statistics', 'What is kept and for how long'),
  safesearch('safesearch', 'Safe search', 'Per search engine');

  const AgPage(this.id, this.title, this.subtitle);
  final String id;
  final String title;
  final String subtitle;

  static AgPage? byId(String? id) => values.firstWhereOrNull((p) => p.id == id);
}

/// A change (or a check) that runs only after the owner confirms. Returns a message to show, or null.
class AgAction {
  const AgAction(this.label, this.title, this.message, this.perform, {this.destructive = false, this.needsConfirm = true});
  final String label;
  final String title;
  final String message;
  final bool destructive;

  /// False for checks that change nothing (check a site, test upstreams).
  final bool needsConfirm;
  final Future<String?> Function(AdGuardCaller) perform;
}

class AgRow {
  const AgRow(this.label, {this.value = '', this.sub, this.mono = false, this.pill, this.toggle, this.onToggle, this.extra});
  final String label;
  final String value;
  final String? sub;
  final bool mono;
  final ViewPill? pill;
  final bool? toggle;
  final AgAction? onToggle;
  final AgAction? extra;
}

class AgSection {
  const AgSection(this.heading, this.rows, [this.emptyText]);
  final String heading;
  final List<AgRow> rows;
  final String? emptyText;
}

sealed class AgBuild {
  const AgBuild();
}

class AgReady extends AgBuild {
  const AgReady(this.action);
  final AgAction action;
}

class AgInvalid extends AgBuild {
  const AgInvalid(this.message);
  final String message;
}

class AgForm {
  const AgForm(this.title, this.fields, this.submitLabel, this.build);
  final String title;
  final List<FormField> fields;
  final String submitLabel;
  final AgBuild Function(Map<String, String>) build;
}

class AgView {
  const AgView({required this.summary, this.pill, this.sections = const [], this.forms = const [], this.actions = const [], this.note});
  final String summary;
  final ViewPill? pill;
  final List<AgSection> sections;
  final List<AgForm> forms;
  final List<AgAction> actions;
  final String? note;
}

/// Query log filter, values accepted by AdGuard Home's `response_status` (internal/querylog/deprecated.go).
enum AgQueryFilter {
  all('all', 'All'),
  filtered('filtered', 'Filtered'),
  blocked('blocked', 'Blocked'),
  whitelisted('whitelisted', 'Allowed'),
  rewritten('rewritten', 'Rewritten'),
  processed('processed', 'Not filtered');

  const AgQueryFilter(this.value, this.label);
  final String value;
  final String label;
}

// ------------------------------------------------------------------------------- JSON helpers

JsonMap? _obj(Object? v) => asObj(v);
List<dynamic>? _arr(Object? v) => asArr(v);
String? _str(Object? v) => (v == null || v is Map || v is List) ? null : contentOf(v);
bool? _bool(Object? v) => v is bool ? v : (v == 'true' ? true : (v == 'false' ? false : null));
int? _long(Object? v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.toInt();
  return null;
}

List<String> _strings(Object? v) => (_arr(v) ?? const []).mapNotNull(_str);

const _on = ViewPill('On', PillTone.ok);
const _off = ViewPill('Off', PillTone.off);

ViewPill? _onOff(bool? b) => b == null ? null : (b ? _on : _off);

final _domain = RegExp(r'^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$');

String _days(int? ms) {
  if (ms == null) return 'Unknown';
  final h = ms ~/ 3600000;
  return h < 24 ? '$h hours' : '${h ~/ 24} days';
}

String _ifBlank(String s, String other) => s.trim().isEmpty ? other : s;

// ------------------------------------------------------------------------------- changes

class AgChanges {
  AgChanges._();

  /// A plain domain like ads.example.com (no spaces, scheme or path). Null when unsafe.
  static String? domainOrNull(String raw) {
    var d = raw.trim().toLowerCase();
    if (d.endsWith('.')) d = d.substring(0, d.length - 1);
    return (d.isNotEmpty && _domain.hasMatch(d) && !d.contains('..')) ? d : null;
  }

  static Future<List<String>> _currentRules(AdGuardCaller c) async =>
      _strings(_obj(await c.get('/filtering/status'))?['user_rules']);

  static Future<void> _setRules(AdGuardCaller c, List<String> rules) async {
    await c.send('POST', '/filtering/set_rules', {'rules': rules});
  }

  static List<String> _replaceDomainRule(List<String> rules, String domain, String newRule) =>
      [...rules.where((r) => r != '||$domain^' && r != '@@||$domain^'), newRule];

  static AgAction blockDomain(String domain) => AgAction(
        'Block', 'Block $domain?', 'Adds the rule ||$domain^ to your custom rules. Every device stops reaching it.',
        (c) async {
          await _setRules(c, _replaceDomainRule(await _currentRules(c), domain, '||$domain^'));
          return 'Blocked $domain.';
        },
      );

  static AgAction allowDomain(String domain) => AgAction(
        'Allow', 'Allow $domain?', 'Adds the rule @@||$domain^ to your custom rules, so no blocklist blocks it.',
        (c) async {
          await _setRules(c, _replaceDomainRule(await _currentRules(c), domain, '@@||$domain^'));
          return 'Allowed $domain.';
        },
      );

  static AgAction addRule(String rule) => AgAction('Add', 'Add this rule?', rule, (c) async {
        final now = await _currentRules(c);
        if (now.contains(rule)) return 'That rule is already there.';
        await _setRules(c, [...now, rule]);
        return 'Rule added.';
      });

  static AgAction removeRule(String rule) => AgAction('Remove', 'Remove this rule?', rule, (c) async {
        await _setRules(c, (await _currentRules(c)).where((r) => r != rule).toList());
        return 'Rule removed.';
      }, destructive: true);
}

// ------------------------------------------------------------------------------- pages

class AgPages {
  AgPages._();

  static Future<AgView> load(AgPage page, AdGuardCaller c) async {
    Future<JsonMap> obj(String p) async => _obj(await c.get(p)) ?? <String, dynamic>{};
    switch (page) {
      case AgPage.filters:
        return filters(await obj('/filtering/status'));
      case AgPage.rules:
        return rules(await obj('/filtering/status'));
      case AgPage.services:
        return services(await obj('/blocked_services/all'), await obj('/blocked_services/get'));
      case AgPage.clients:
        return clients(await obj('/clients'));
      case AgPage.access:
        return access(await obj('/access/list'));
      case AgPage.rewrites:
        final list = _arr(await c.get('/rewrite/list')) ?? const [];
        JsonMap? settings;
        try {
          settings = _obj(await c.get('/rewrite/settings'));
        } catch (_) {}
        return rewrites(list, settings);
      case AgPage.dns:
        return dns(await obj('/dns_info'));
      case AgPage.logs:
        return logsStats(await obj('/querylog/config'), await obj('/stats/config'));
      case AgPage.safesearch:
        return safeSearch(await obj('/safesearch/status'));
    }
  }

  // ---- Blocklists (/filtering/status; set_url, remove_url, add_url, refresh, config)

  static AgView filters(JsonMap status) {
    List<AgRow> listRows(String key, bool whitelist) =>
        (_arr(status[key]) ?? const []).mapNotNull(_obj).map((f) {
          final url = _str(f['url']) ?? '';
          final name = _ifBlank(_str(f['name']) ?? '', url);
          final enabled = _bool(f['enabled']) == true;
          final updated = _str(f['last_updated']);
          final turn = enabled ? 'Turn off' : 'Turn on';
          return AgRow(
            name,
            sub: '${_long(f['rules_count']) ?? 0} rules${updated != null ? ' · updated ${updated.take(10)}' : ''}',
            toggle: enabled,
            onToggle: AgAction(turn, '$turn "$name"?',
                whitelist ? 'An allowlist: sites on it are never blocked.' : 'A blocklist: sites on it are blocked.', (c) async {
              await c.send('POST', '/filtering/set_url', {
                'url': url,
                'whitelist': whitelist,
                'data': {'name': name, 'url': url, 'enabled': !enabled},
              });
              return null;
            }),
            extra: AgAction('Remove', 'Remove "$name"?', 'The list is removed from AdGuard Home. You can add it again later.',
                (c) async {
              await c.send('POST', '/filtering/remove_url', {'url': url, 'whitelist': whitelist});
              return null;
            }, destructive: true),
          );
        }).toList();
    final on = _bool(status['enabled']) != false;
    AgForm addForm(bool whitelist) => AgForm(
          whitelist ? 'Add an allowlist' : 'Add a blocklist',
          const [FormField('name', 'Name'), FormField('url', 'Address (https://...)', hint: 'https://example.org/list.txt')],
          'Add list',
          (v) {
            final name = (v['name'] ?? '').trim();
            final url = (v['url'] ?? '').trim();
            if (name.isEmpty) return const AgInvalid('Give the list a name.');
            if (!(url.startsWith('https://') || url.startsWith('http://')) || url.contains(RegExp(r'\s'))) {
              return const AgInvalid('The address must start with https:// (or http://).');
            }
            return AgReady(AgAction('Add', 'Add "$name"?', url, (c) async {
              await c.send('POST', '/filtering/add_url', {'name': name, 'url': url, 'whitelist': whitelist});
              return 'List added.';
            }));
          },
        );
    final blocklists = listRows('filters', false);
    final interval = _long(status['interval']) ?? 24;
    return AgView(
      summary: '${blocklists.where((r) => r.toggle == true).length} of ${blocklists.length} blocklists on. '
          'Lists update every $interval hours.',
      pill: on ? _on : const ViewPill('Filtering off', PillTone.warn),
      sections: [
        AgSection('Blocklists', blocklists, 'No blocklists.'),
        AgSection('Allowlists', listRows('whitelist_filters', true), 'No allowlists.'),
      ],
      forms: [addForm(false), addForm(true)],
      actions: [
        AgAction('Update blocklists now', 'Update all blocklists now?',
            'AdGuard Home downloads the newest version of every blocklist.', (c) async {
          final r = await c.send('POST', '/filtering/refresh', {'whitelist': false});
          return 'Updated ${_long(_obj(r)?['updated']) ?? 0} lists.';
        }),
        AgAction(
          on ? 'Turn filtering off' : 'Turn filtering on',
          on ? 'Turn all filtering off?' : 'Turn filtering on?',
          on ? 'No blocklist or custom rule is applied until you turn it on again.' : 'Blocklists and custom rules apply again.',
          (c) async {
            await c.send('POST', '/filtering/config', {'enabled': !on, 'interval': interval});
            return null;
          },
          destructive: on,
        ),
      ],
    );
  }

  // ---- Custom rules (/filtering/status user_rules; set_rules; check_host)

  static AgView rules(JsonMap status) {
    final rules = _strings(status['user_rules']).where((r) => r.isNotBlank).toList();
    return AgView(
      summary: '${rules.length} custom rules. ||site^ blocks a site; @@||site^ always allows it.',
      sections: [
        AgSection(
            'Rules',
            rules
                .map((r) => AgRow(r,
                    mono: true,
                    pill: r.startsWith('@@')
                        ? const ViewPill('Allow', PillTone.ok)
                        : (r.startsWith('!') || r.startsWith('#'))
                            ? const ViewPill('Note', PillTone.off)
                            : const ViewPill('Block', PillTone.bad),
                    extra: AgChanges.removeRule(r)))
                .toList(),
            'No custom rules.'),
      ],
      forms: [
        AgForm('Block or allow a site',
            const [FormField('domain', 'Site', hint: 'ads.example.com'), FormField('mode', 'block or allow', initial: 'block')],
            'Save', (v) {
          final d = AgChanges.domainOrNull(v['domain'] ?? '');
          if (d == null) return const AgInvalid('Type a site name like ads.example.com.');
          switch ((v['mode'] ?? '').trim().toLowerCase()) {
            case 'block':
              return AgReady(AgChanges.blockDomain(d));
            case 'allow':
              return AgReady(AgChanges.allowDomain(d));
            default:
              return const AgInvalid('Type block or allow.');
          }
        }),
        AgForm('Add a rule (advanced)', const [FormField('rule', 'Rule', hint: r'||example.com^$important')], 'Add rule', (v) {
          final r = (v['rule'] ?? '').trim();
          if (r.isEmpty || r.length > 1024 || r.contains('\n')) return const AgInvalid('Type one rule on one line.');
          return AgReady(AgChanges.addRule(r));
        }),
        AgForm('Check a site', const [FormField('name', 'Site', hint: 'example.com')], 'Check', (v) {
          final d = AgChanges.domainOrNull(v['name'] ?? '');
          if (d == null) return const AgInvalid('Type a site name like example.com.');
          return AgReady(AgAction('Check', 'Check $d', '', (c) async {
            final r = _obj(await c.get('/filtering/check_host', {'name': d}));
            final reason = _str(r?['reason']) ?? '';
            final rule = (_arr(r?['rules']) ?? const []).mapNotNull((x) => _str(_obj(x)?['text'])).firstOrNull;
            return '$d: ${checkReason(reason)}${rule != null ? '\nRule: $rule' : ''}';
          }, needsConfirm: false));
        }),
      ],
    );
  }

  static String checkReason(String reason) {
    if (reason.startsWith('NotFiltered')) return 'not blocked';
    if (reason == 'FilteredBlackList' || reason == 'FilteredBlockedService') return 'blocked';
    if (reason.startsWith('FilteredSafeBrowsing')) return 'blocked as unsafe';
    if (reason.startsWith('FilteredParental')) return 'blocked by parental control';
    if (reason.startsWith('Rewrite')) return 'rewritten';
    if (reason.startsWith('FilteredSafeSearch')) return 'safe search applied';
    if (reason.isBlank) return 'no answer';
    return reason;
  }

  // ---- Blocked services (/blocked_services/all, /get; PUT /update)

  static AgView services(JsonMap all, JsonMap current) {
    final blocked = _strings(current['ids']);
    final schedule = current['schedule'] ?? <String, dynamic>{};
    final list = (_arr(all['blocked_services']) ?? const []).mapNotNull(_obj);
    Map<String, Object?> update(List<String> ids) => {'ids': ids, 'schedule': schedule};
    final rows = list.map((s) {
      final id = _str(s['id']) ?? '';
      final name = _ifBlank(_str(s['name']) ?? '', id);
      final on = blocked.contains(id);
      return AgRow(name,
          toggle: on,
          sub: _str(s['group_id']),
          onToggle: AgAction(on ? 'Unblock' : 'Block', '${on ? 'Unblock' : 'Block'} $name?',
              on ? '$name works again on every device.' : 'Every device stops reaching $name.', (c) async {
            await c.send('PUT', '/blocked_services/update',
                update(on ? blocked.where((b) => b != id).toList() : [...blocked, id]));
            return null;
          }));
    }).toList();
    final indexed = [for (var i = 0; i < rows.length; i++) (i, rows[i])];
    indexed.sort((a, b) {
      final ta = a.$2.toggle == true ? 0 : 1, tb = b.$2.toggle == true ? 0 : 1;
      if (ta != tb) return ta.compareTo(tb);
      final c = a.$2.label.toLowerCase().compareTo(b.$2.label.toLowerCase());
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return AgView(
      summary: '${blocked.length} services blocked.',
      pill: blocked.isEmpty ? _off : ViewPill('${blocked.length} blocked', PillTone.warn),
      sections: [AgSection('Services', indexed.map((e) => e.$2).toList(), 'AdGuard Home did not list any services.')],
      note: "A schedule set in AdGuard Home's own page is kept unchanged.",
    );
  }

  // ---- Clients (/clients; add, delete)

  static AgView clients(JsonMap reply) {
    final saved = (_arr(reply['clients']) ?? const []).mapNotNull(_obj).map((cl) {
      final name = _str(cl['name']) ?? '';
      return AgRow(name,
          sub: _strings(cl['ids']).join(', '),
          pill: _bool(cl['use_global_settings']) == false ? const ViewPill('Own settings', PillTone.off) : null,
          extra: AgAction('Remove', 'Remove client "$name"?',
              "AdGuard Home forgets this client's name and settings. The device itself is not blocked.", (c) async {
            await c.send('POST', '/clients/delete', {'name': name});
            return null;
          }, destructive: true));
    }).toList();
    final seen = (_arr(reply['auto_clients']) ?? const []).mapNotNull(_obj).map((a) {
      return AgRow(_ifBlank(_str(a['name']) ?? '', _str(a['ip']) ?? ''),
          sub: [_str(a['ip']), _str(a['source'])].whereType<String>().join(' · '));
    }).toList();
    return AgView(
      summary: '${saved.length} saved clients, ${seen.length} seen automatically.',
      sections: [AgSection('Saved clients', saved, 'No saved clients.'), AgSection('Seen automatically', seen, 'None seen yet.')],
      forms: [
        AgForm('Save a client', const [
          FormField('name', 'Name'),
          FormField('ids', 'Addresses (IP, MAC, CIDR; separate with commas)', pick: PickKind.deviceIp),
        ], 'Save client', (v) {
          final name = (v['name'] ?? '').trim();
          final ids = (v['ids'] ?? '').split(RegExp('[, ]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
          if (name.isEmpty) return const AgInvalid('Give the client a name.');
          if (ids.isEmpty || ids.any((id) => id.contains(RegExp('[\\s;"\']')))) {
            return const AgInvalid('Type at least one address.');
          }
          return AgReady(AgAction('Save', 'Save client "$name"?', ids.join(', '), (c) async {
            await c.send('POST', '/clients/add', {
              'name': name,
              'ids': ids,
              'use_global_settings': true,
              'use_global_blocked_services': true,
              'filtering_enabled': true,
              'parental_enabled': false,
              'safebrowsing_enabled': false,
              'tags': <String>[],
              'upstreams': <String>[],
            });
            return 'Client saved.';
          }));
        }),
      ],
    );
  }

  // ---- Access (/access/list; /access/set with the whole object)

  static AgView access(JsonMap list) {
    final allowed = _strings(list['allowed_clients']);
    final disallowed = _strings(list['disallowed_clients']);
    final hosts = _strings(list['blocked_hosts']);
    Map<String, Object?> set(List<String> a, List<String> d, List<String> h) =>
        {'allowed_clients': a, 'disallowed_clients': d, 'blocked_hosts': h};
    List<String> minus(List<String> l, String x) => l.where((e) => e != x).toList();
    List<AgRow> rows(List<String> items, String kind, Map<String, Object?> Function(String) remove) => items
        .map((x) => AgRow(x, mono: true, extra: AgAction('Remove', 'Remove $x from $kind?', '', (c) async {
              await c.send('POST', '/access/set', remove(x));
              return null;
            }, destructive: true)))
        .toList();
    return AgView(
      summary: allowed.isNotEmpty
          ? 'Only the allowed clients may use AdGuard Home.'
          : '${disallowed.length} clients refused, ${hosts.length} names refused.',
      sections: [
        AgSection('Allowed clients (only these may ask)', rows(allowed, 'allowed clients', (x) => set(minus(allowed, x), disallowed, hosts)),
            'Not used: every client may ask.'),
        AgSection('Refused clients', rows(disallowed, 'refused clients', (x) => set(allowed, minus(disallowed, x), hosts)), 'None.'),
        AgSection('Refused names', rows(hosts, 'refused names', (x) => set(allowed, disallowed, minus(hosts, x))), 'None.'),
      ],
      forms: [
        AgForm('Refuse a client', const [FormField('id', 'IP, CIDR or ClientID')], 'Refuse', (v) {
          final id = (v['id'] ?? '').trim();
          if (id.isEmpty || id.contains(RegExp(r'\s'))) return const AgInvalid('Type one address.');
          return AgReady(AgAction('Refuse', 'Refuse $id?',
              'AdGuard Home stops answering this client. If it is this phone or the router, DNS stops working for it.', (c) async {
            await c.send('POST', '/access/set', set(allowed, [...disallowed, id], hosts));
            return null;
          }, destructive: true));
        }),
        AgForm('Refuse a name', const [FormField('host', 'Name', hint: 'example.org')], 'Refuse', (v) {
          final h = (v['host'] ?? '').trim();
          if (h.isEmpty || h.contains(RegExp(r'\s'))) return const AgInvalid('Type one name.');
          return AgReady(AgAction('Refuse', 'Refuse questions for $h?', '', (c) async {
            await c.send('POST', '/access/set', set(allowed, disallowed, [...hosts, h]));
            return null;
          }));
        }),
      ],
      note: "Allowed clients are shown but not added here: one wrong entry stops DNS for every other device. Use AdGuard Home's own page for that.",
    );
  }

  // ---- DNS rewrites (/rewrite/list, /rewrite/settings; add, delete, settings/update)

  static AgView rewrites(List<dynamic> list, JsonMap? settings) {
    final enabled = _bool(settings?['enabled']);
    final rows = list.mapNotNull(_obj).map((e) {
      final domain = _str(e['domain']) ?? '';
      final answer = _str(e['answer']) ?? '';
      return AgRow(domain,
          value: answer,
          mono: true,
          pill: _bool(e['enabled']) == false ? _off : null,
          extra: AgAction('Remove', 'Remove $domain?', '$domain will no longer answer $answer.', (c) async {
            await c.send('POST', '/rewrite/delete', e);
            return null;
          }, destructive: true));
    }).toList();
    return AgView(
      summary: '${rows.length} rewrites.',
      pill: _onOff(enabled),
      sections: [AgSection('Rewrites', rows, 'No rewrites.')],
      forms: [
        AgForm('Add a rewrite', const [
          FormField('domain', 'Name', hint: 'nas.lan'),
          FormField('answer', 'Answer (address or name)', hint: '192.168.1.20'),
        ], 'Add', (v) {
          final d = (v['domain'] ?? '').trim();
          final a = (v['answer'] ?? '').trim();
          if (d.isEmpty || a.isEmpty || '$d$a'.contains(RegExp(r'\s'))) return const AgInvalid('Type a name and an answer.');
          return AgReady(AgAction('Add', 'Add $d → $a?', 'Devices asking for $d get $a.', (c) async {
            await c.send('POST', '/rewrite/add', {'domain': d, 'answer': a});
            return null;
          }));
        }),
      ],
      actions: [
        if (enabled != null)
          AgAction(enabled ? 'Turn rewrites off' : 'Turn rewrites on', enabled ? 'Turn all rewrites off?' : 'Turn rewrites on?', '',
              (c) async {
            await c.send('PUT', '/rewrite/settings/update', {'enabled': !enabled});
            return null;
          }),
      ],
    );
  }

  // ---- DNS settings (/dns_info read only; cache_clear; test_upstream_dns)

  static AgView dns(JsonMap info) {
    String list(String k) => _ifBlank(_strings(info[k]).join('\n'), 'None');
    final rows = [
      AgRow('Upstream servers', value: list('upstream_dns'), mono: true),
      AgRow('Bootstrap servers', value: list('bootstrap_dns'), mono: true),
      AgRow('Fallback servers', value: list('fallback_dns'), mono: true),
      AgRow('Upstream mode', value: _ifBlank(_str(info['upstream_mode']) ?? '', 'load_balance')),
      AgRow('Blocking mode', value: _str(info['blocking_mode']) ?? ''),
      AgRow('Rate limit', value: '${_long(info['ratelimit']) ?? 0} per second'),
      AgRow('Cache', value: _bool(info['cache_enabled']) == false ? 'Off' : '${(_long(info['cache_size']) ?? 0) ~/ 1024} KB'),
      AgRow('DNSSEC', pill: _onOff(_bool(info['dnssec_enabled']))),
      AgRow('Client subnet (EDNS)', pill: _onOff(_bool(info['edns_cs_enabled']))),
      AgRow('IPv6 answers', pill: _onOff(_bool(info['disable_ipv6']) == null ? null : !_bool(info['disable_ipv6'])!)),
    ];
    return AgView(
      summary: "How AdGuard Home looks up names. Changing servers is done in AdGuard Home's own page.",
      sections: [AgSection('Settings', rows)],
      actions: [
        AgAction('Test upstream servers', 'Test upstream servers', '', (c) async {
          final r = _obj(await c.send('POST', '/test_upstream_dns', {
            'upstream_dns': info['upstream_dns'] ?? <String>[],
            'bootstrap_dns': info['bootstrap_dns'] ?? <String>[],
            'fallback_dns': info['fallback_dns'] ?? <String>[],
            'private_upstream': info['local_ptr_upstreams'] ?? <String>[],
          }));
          if (r == null) return 'No answer from the test.';
          return r.entries.map((e) => '${e.key}: ${_str(e.value)}').join('\n');
        }, needsConfirm: false),
        AgAction('Clear DNS cache', 'Clear the DNS cache?', 'AdGuard Home forgets saved answers; the next look-ups are slightly slower.',
            (c) async {
          await c.send('POST', '/cache_clear');
          return 'Cache cleared.';
        }),
      ],
    );
  }

  // ---- Log and statistics (/querylog/config, /stats/config; PUT updates; clear and reset)

  static AgView logsStats(JsonMap q, JsonMap s) {
    AgAction? toggle(JsonMap base, String path, String key, String label) {
      final on = _bool(base[key]);
      if (on == null) return null;
      final turn = on ? 'Turn off' : 'Turn on';
      return AgAction(turn, '$turn: $label?', '', (c) async {
        await c.send('PUT', path, {...base, key: !on});
        return null;
      });
    }

    const qPath = '/querylog/config/update', sPath = '/stats/config/update';
    final rows = [
      AgRow('Query log', toggle: _bool(q['enabled']), onToggle: toggle(q, qPath, 'enabled', 'query log')),
      AgRow('Keep query log', value: _days(_long(q['interval']))),
      AgRow('Hide client addresses',
          sub: 'Anonymise client IP addresses in the log',
          toggle: _bool(q['anonymize_client_ip']),
          onToggle: toggle(q, qPath, 'anonymize_client_ip', 'hide client addresses')),
      AgRow('Statistics', toggle: _bool(s['enabled']), onToggle: toggle(s, sPath, 'enabled', 'statistics')),
      AgRow('Keep statistics', value: _days(_long(s['interval']))),
    ];
    AgForm retention(String title, String path, JsonMap base, List<int> allowedDays) => AgForm(
          title,
          [FormField('days', 'Days (${allowedDays.join(', ')})', numeric: true)],
          'Save',
          (v) {
            final d = int.tryParse((v['days'] ?? '').trim());
            if (d == null || !allowedDays.contains(d)) return AgInvalid('Choose one of ${allowedDays.join(', ')} days.');
            return AgReady(AgAction('Save', '$title: $d days?', 'Older entries are removed.', (c) async {
              await c.send('PUT', path, {...base, 'interval': d * 86400000});
              return null;
            }));
          },
        );
    return AgView(
      summary: 'What AdGuard Home keeps about DNS questions.',
      sections: [AgSection('Settings', rows)],
      forms: [
        retention('Keep query log', qPath, q, const [1, 7, 30, 90]),
        retention('Keep statistics', sPath, s, const [1, 7, 30, 90]),
      ],
      actions: [
        AgAction('Clear query log', 'Clear the whole query log?', 'Every logged question is deleted. This cannot be undone.', (c) async {
          await c.send('POST', '/querylog_clear');
          return 'Query log cleared.';
        }, destructive: true),
        AgAction('Reset statistics', 'Reset all statistics?', 'All counts start from zero. This cannot be undone.', (c) async {
          await c.send('POST', '/stats_reset');
          return 'Statistics reset.';
        }, destructive: true),
      ],
    );
  }

  // ---- Safe search (/safesearch/status; PUT /safesearch/settings with the whole object)

  static AgView safeSearch(JsonMap status) {
    const names = {
      'enabled': 'Safe search', 'google': 'Google', 'bing': 'Bing', 'duckduckgo': 'DuckDuckGo',
      'ecosia': 'Ecosia', 'yandex': 'Yandex', 'youtube': 'YouTube', 'pixabay': 'Pixabay',
    };
    final rows = <AgRow>[];
    names.forEach((k, label) {
      final on = _bool(status[k]);
      if (on == null) return;
      final turn = on ? 'Turn off' : 'Turn on';
      rows.add(AgRow(label, toggle: on, onToggle: AgAction(turn, '$turn $label safe search?', '', (c) async {
        await c.send('PUT', '/safesearch/settings', {...status, k: !on});
        return null;
      })));
    });
    return AgView(
      summary: 'Forces safe results on search engines for every device.',
      pill: _onOff(_bool(status['enabled'])),
      sections: [AgSection('Search engines', rows)],
    );
  }
}

// ------------------------------------------------------------------------------- state

sealed class AgState {
  const AgState();
}

class AgLoading extends AgState {
  const AgLoading();
}

class AgLoaded extends AgState {
  const AgLoaded(this.view);
  final AgView view;
}

class AgFailed extends AgState {
  const AgFailed(this.message, {this.needsPassword = false});
  final String message;
  final bool needsPassword;
}

/// One management page. Nothing is sent before [confirm] (or for checks, which change nothing).
class AgPageHolder {
  AgPageHolder(this.page, this.caller, {this.demo = false, Future<void> Function(AgAction, String)? onDone})
      : _onDone = onDone ?? ((_, _) async {});

  final AgPage page;
  final AdGuardCaller caller;
  final bool demo;

  /// Every confirmed AdGuard change and its result (for the activity log).
  final Future<void> Function(AgAction, String) _onDone;

  final ValueNotifier<AgState> state = ValueNotifier(const AgLoading());
  final ValueNotifier<AgAction?> pending = ValueNotifier(null);
  final ValueNotifier<String?> message = ValueNotifier(null);
  final ValueNotifier<bool> busy = ValueNotifier(false);

  Future<void> refresh() async {
    try {
      state.value = AgLoaded(await AgPages.load(page, caller));
    } on AdGuardUnauthorized {
      state.value = const AgFailed('Sign in to AdGuard Home first (on the AdGuard screen).', needsPassword: true);
    } on AdGuardError catch (e) {
      state.value = AgFailed(e.message.isEmpty ? 'AdGuard Home did not answer.' : e.message);
    } catch (e) {
      state.value = AgFailed('Could not read this page (${e.runtimeType}).');
    }
  }

  Future<void> request(AgAction action) async {
    message.value = null;
    if (action.needsConfirm) {
      pending.value = action;
    } else {
      await _run(action);
    }
  }

  void dismiss() => pending.value = null;

  void clearMessage() => message.value = null;

  Future<void> confirm() async {
    final a = pending.value;
    if (a == null) return;
    pending.value = null;
    await _run(a);
  }

  Future<void> _run(AgAction a) async {
    busy.value = true;
    try {
      final msg = await a.perform(caller);
      message.value = demo ? 'Demo: nothing was sent.' : (msg ?? 'Done.');
      if (a.needsConfirm && !demo) {
        try {
          await _onDone(a, 'Saved');
        } catch (_) {}
      }
      if (a.needsConfirm) await refresh();
    } on AdGuardError catch (e) {
      message.value = 'AdGuard Home refused: ${e.message}';
      if (a.needsConfirm && !demo) {
        try {
          await _onDone(a, 'Failed: ${e.message}');
        } catch (_) {}
      }
    } catch (e) {
      message.value = 'Could not do it (${e.runtimeType}).';
    } finally {
      busy.value = false;
    }
  }

  void dispose() {
    state.dispose();
    pending.dispose();
    message.dispose();
    busy.dispose();
  }
}
