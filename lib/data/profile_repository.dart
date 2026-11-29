import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../core/util/json.dart';
import '../core/util/kv_store.dart';

/// A saved router. Every profile is bound to its address AND its SHA-256 certificate fingerprint.
@immutable
class RouterProfile {
  RouterProfile({
    String? id,
    required this.name,
    required this.address,
    required this.certificateFingerprint,
    int? createdAt,
    this.adguardEnabled = true,
    this.adguardHost,
    this.adguardPort,
    this.adguardProtocol,
    this.adguardUsername = 'admin',
    this.vpnAddress,
    this.vpnCertificateFingerprint,
  })  : id = id ?? const Uuid().v4(),
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  final String name;
  final String address;
  final String certificateFingerprint;
  final int createdAt;
  final bool adguardEnabled;
  final String? adguardHost;
  final int? adguardPort;
  final String? adguardProtocol;
  final String adguardUsername;

  /// A second address for the same router over a VPN (for example Tailscale). Used only
  /// when the home address cannot be reached.
  final String? vpnAddress;

  /// Certificate approved for [vpnAddress]. Without it the VPN address is never used.
  final String? vpnCertificateFingerprint;

  static const _unset = Object();

  RouterProfile copyWith({
    String? name,
    String? address,
    String? certificateFingerprint,
    bool? adguardEnabled,
    Object? adguardHost = _unset,
    Object? adguardPort = _unset,
    Object? adguardProtocol = _unset,
    String? adguardUsername,
    Object? vpnAddress = _unset,
    Object? vpnCertificateFingerprint = _unset,
  }) =>
      RouterProfile(
        id: id,
        name: name ?? this.name,
        address: address ?? this.address,
        certificateFingerprint: certificateFingerprint ?? this.certificateFingerprint,
        createdAt: createdAt,
        adguardEnabled: adguardEnabled ?? this.adguardEnabled,
        adguardHost: identical(adguardHost, _unset) ? this.adguardHost : adguardHost as String?,
        adguardPort: identical(adguardPort, _unset) ? this.adguardPort : adguardPort as int?,
        adguardProtocol: identical(adguardProtocol, _unset) ? this.adguardProtocol : adguardProtocol as String?,
        adguardUsername: adguardUsername ?? this.adguardUsername,
        vpnAddress: identical(vpnAddress, _unset) ? this.vpnAddress : vpnAddress as String?,
        vpnCertificateFingerprint: identical(vpnCertificateFingerprint, _unset)
            ? this.vpnCertificateFingerprint
            : vpnCertificateFingerprint as String?,
      );

  JsonMap toJson() => {
        'id': id,
        'name': name,
        'address': address,
        'certificateFingerprint': certificateFingerprint,
        'createdAt': createdAt,
        'adguardEnabled': adguardEnabled,
        'adguardHost': adguardHost,
        'adguardPort': adguardPort,
        'adguardProtocol': adguardProtocol,
        'adguardUsername': adguardUsername,
        'vpnAddress': vpnAddress,
        'vpnCertificateFingerprint': vpnCertificateFingerprint,
      };

  static RouterProfile? fromJson(Object? json) {
    final o = asObj(json);
    if (o == null) return null;
    final id = asStr(o['id']);
    final name = asStr(o['name']);
    final address = asStr(o['address']);
    final fp = asStr(o['certificateFingerprint']);
    if (id == null || name == null || address == null || fp == null) return null;
    return RouterProfile(
      id: id,
      name: name,
      address: address,
      certificateFingerprint: fp,
      createdAt: asIntOrNull(o['createdAt']),
      adguardEnabled: asBoolOrNull(o['adguardEnabled']) ?? true,
      adguardHost: asStr(o['adguardHost']),
      adguardPort: asIntOrNull(o['adguardPort']),
      adguardProtocol: asStr(o['adguardProtocol']),
      adguardUsername: asStr(o['adguardUsername']) ?? 'admin',
      vpnAddress: asStr(o['vpnAddress']),
      vpnCertificateFingerprint: asStr(o['vpnCertificateFingerprint']),
    );
  }

  @override
  bool operator ==(Object other) => other is RouterProfile && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;

  /// Addresses to try, home first. The VPN address is used only once its certificate is approved.
  List<RouterEndpoint> endpoints() {
    final out = [RouterEndpoint(address, certificateFingerprint, viaVpn: false)];
    final vpn = vpnAddress?.trim().nullIfBlank;
    final fp = vpnCertificateFingerprint?.trim().nullIfBlank;
    if (vpn != null && fp != null && vpn != address) out.add(RouterEndpoint(vpn, fp, viaVpn: true));
    return out;
  }

  /// AdGuard Home's base URL from the profile (host, port, protocol normalised).
  String adGuardBaseUrl() {
    final proto = adguardProtocol?.trim().toLowerCase().removeSuffix(':').nullIfBlank ?? 'http';
    final host = (adguardHost != null ? normalizeAdGuardHost(adguardHost!) : null) ??
        Uri.tryParse(address)?.host.nullIfBlank ??
        '192.168.1.1';
    final port = adguardPort ?? 3000;
    final urlHost = host.contains(':') ? '[$host]' : host;
    return '$proto://$urlHost:$port';
  }
}

/// One way to reach a router: an address and the certificate approved for it.
@immutable
class RouterEndpoint {
  const RouterEndpoint(this.address, this.fingerprint, {required this.viaVpn});
  final String address;
  final String fingerprint;
  final bool viaVpn;
  @override
  bool operator ==(Object other) =>
      other is RouterEndpoint && other.address == address && other.fingerprint == fingerprint && other.viaVpn == viaVpn;
  @override
  int get hashCode => Object.hash(address, fingerprint, viaVpn);
}

/// Adds https:// when no scheme is given and drops a trailing slash. Null when empty.
String? normalizeRouterAddress(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  final lower = t.toLowerCase();
  final withScheme = (lower.startsWith('http://') || lower.startsWith('https://')) ? t : 'https://$t';
  var out = withScheme;
  while (out.endsWith('/')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

/// Reduces a typed host to a bare host: no scheme, path, port or IPv6 brackets.
String? normalizeAdGuardHost(String raw) {
  final noScheme = raw.trim().removePrefix('https://').removePrefix('http://').substringBefore('/').trim();
  String host;
  if (noScheme.startsWith('[')) {
    host = noScheme.substringAfter('[').substringBefore(']');
  } else if (noScheme.count(':') > 1) {
    host = noScheme;
  } else {
    host = noScheme.substringBefore(':');
  }
  host = host.trim();
  return host.isEmpty ? null : host;
}

class ProfileJson {
  static String listToJson(List<RouterProfile> profiles) => jsonEncode(profiles.map((p) => p.toJson()).toList());

  static List<RouterProfile> listFromJson(String? s) {
    if (s == null) return [];
    try {
      return (asArr(jsonDecode(s)) ?? const []).mapNotNull(RouterProfile.fromJson);
    } catch (_) {
      return [];
    }
  }
}

/// Saved router profiles.
abstract class ProfileRepository {
  ValueListenable<List<RouterProfile>> get profiles;
  Future<void> saveProfile(RouterProfile profile);
  Future<void> deleteProfile(String id);
  Future<RouterProfile?> getProfileById(String id) async =>
      profiles.value.firstWhereOrNull((p) => p.id == id);
}

class StoredProfileRepository extends ProfileRepository {
  StoredProfileRepository(this._store) : _profiles = ValueNotifier(ProfileJson.listFromJson(_store.getString(_key)));
  static const _key = 'saved_router_profiles';
  final KeyValueStore _store;
  final ValueNotifier<List<RouterProfile>> _profiles;

  @override
  ValueListenable<List<RouterProfile>> get profiles => _profiles;

  @override
  Future<void> saveProfile(RouterProfile profile) async {
    final current = List.of(ProfileJson.listFromJson(_store.getString(_key)));
    final i = current.indexWhere((p) => p.id == profile.id);
    if (i >= 0) {
      current[i] = profile;
    } else {
      current.add(profile);
    }
    await _store.setString(_key, ProfileJson.listToJson(current));
    _profiles.value = current;
  }

  @override
  Future<void> deleteProfile(String id) async {
    final current = ProfileJson.listFromJson(_store.getString(_key)).where((p) => p.id != id).toList();
    await _store.setString(_key, ProfileJson.listToJson(current));
    _profiles.value = current;
  }
}

class InMemoryProfileRepository extends ProfileRepository {
  InMemoryProfileRepository([List<RouterProfile> initial = const []]) : _profiles = ValueNotifier(List.of(initial));
  final ValueNotifier<List<RouterProfile>> _profiles;
  @override
  ValueListenable<List<RouterProfile>> get profiles => _profiles;
  @override
  Future<void> saveProfile(RouterProfile profile) async {
    final current = List.of(_profiles.value);
    final i = current.indexWhere((p) => p.id == profile.id);
    if (i >= 0) {
      current[i] = profile;
    } else {
      current.add(profile);
    }
    _profiles.value = current;
  }

  @override
  Future<void> deleteProfile(String id) async {
    _profiles.value = _profiles.value.where((p) => p.id != id).toList();
  }
}
