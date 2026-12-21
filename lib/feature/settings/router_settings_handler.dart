import '../../core/net/address_guard.dart';
import '../../core/net/trust_store.dart';
import '../../data/profile_repository.dart';

sealed class VpnAddressResult {
  const VpnAddressResult();
}

class VpnAddressChecked extends VpnAddressResult {
  const VpnAddressChecked(this.address);
  final String address;
}

class VpnAddressError extends VpnAddressResult {
  const VpnAddressError(this.message);
  final String message;
}

sealed class AdGuardAddressSaveResult {
  const AdGuardAddressSaveResult();
}

class AdGuardAddressSaved extends AdGuardAddressSaveResult {
  const AdGuardAddressSaved(this.profile);
  final RouterProfile profile;
}

class AdGuardAddressError extends AdGuardAddressSaveResult {
  const AdGuardAddressError(this.message);
  final String message;
}

String _trimSlash(String s) => s.replaceFirst(RegExp(r'/+$'), '');

class RouterSettingsHandler {
  RouterSettingsHandler({
    required this.profileRepository,
    required this.trustStore,
    required this.clearWebStorage,
    Future<void> Function(String profileId)? forgetSecrets,
  }) : _forgetSecrets = forgetSecrets ?? ((_) async {});

  final ProfileRepository profileRepository;
  final TrustStore trustStore;
  final Future<void> Function() clearWebStorage;

  /// Deletes this router's saved passwords.
  final Future<void> Function(String profileId) _forgetSecrets;

  Future<bool> forgetRouter(String profileId, String routerAddress) async {
    String? vpnAddress;
    try {
      vpnAddress = (await profileRepository.getProfileById(profileId))?.vpnAddress;
    } catch (_) {}
    // 1. Delete the profile. 2. Remove certificate pins (home and VPN address).
    await profileRepository.deleteProfile(profileId);
    trustStore.clearPin(routerAddress);
    if (vpnAddress != null) trustStore.clearPin(vpnAddress);
    // 3. Clear all WebView data (cookies, cache, storage). 4. Delete saved passwords.
    await clearWebStorage();
    await _forgetSecrets(profileId);
    return true;
  }

  /// Checks a typed VPN address before its certificate is shown to the owner. Only private or
  /// Tailscale addresses are accepted.
  Future<VpnAddressResult> checkVpnAddress(RouterProfile profile, String raw, {AddressGuardDns dns = systemAddressGuardDns}) async {
    final address = normalizeRouterAddress(raw);
    if (address == null) return const VpnAddressError("Enter the router's VPN address, for example 100.64.0.7.");
    final host = Uri.tryParse(address)?.host;
    if (host == null || host.isEmpty) return const VpnAddressError('That address is not valid.');
    if (_trimSlash(address) == _trimSlash(profile.address)) return const VpnAddressError('That is already the home address.');
    if (!await AddressGuard.isAllowed(host, dns: dns)) {
      return VpnAddressError('$host is not a private or Tailscale address. The app only talks to your own network.');
    }
    return VpnAddressChecked(address);
  }

  /// Saves the VPN address with the certificate the owner approved, and pins it.
  Future<RouterProfile?> saveVpnAddress(String profileId, String address, String fingerprint) async {
    final existing = await profileRepository.getProfileById(profileId);
    if (existing == null) return null;
    if (existing.vpnAddress != null) trustStore.clearPin(existing.vpnAddress!);
    final updated = existing.copyWith(vpnAddress: address, vpnCertificateFingerprint: fingerprint);
    await profileRepository.saveProfile(updated);
    trustStore.pin(address, fingerprint);
    return updated;
  }

  /// Removes the VPN address and its approved certificate.
  Future<RouterProfile?> removeVpnAddress(String profileId) async {
    final existing = await profileRepository.getProfileById(profileId);
    if (existing == null) return null;
    if (existing.vpnAddress != null) trustStore.clearPin(existing.vpnAddress!);
    final updated = existing.copyWith(vpnAddress: null, vpnCertificateFingerprint: null);
    await profileRepository.saveProfile(updated);
    return updated;
  }

  Future<RouterProfile?> updateAdGuardConfig(
      String profileId, bool enabled, String? host, int? port, String? protocol, String username) async {
    final existing = await profileRepository.getProfileById(profileId);
    if (existing == null) return null;
    final cleanHost = host?.trim();
    final cleanProto = protocol?.trim().toLowerCase();
    final cleanUser = username.trim();
    final updated = existing.copyWith(
      adguardEnabled: enabled,
      adguardHost: (cleanHost == null || cleanHost.isEmpty) ? null : cleanHost,
      adguardPort: port,
      adguardProtocol: (cleanProto == null || cleanProto.isEmpty) ? null : cleanProto,
      adguardUsername: cleanUser.isEmpty ? 'admin' : cleanUser,
    );
    await profileRepository.saveProfile(updated);
    return updated;
  }

  /// Saves an AdGuard Home address typed by the user (host, port, protocol), after checking it.
  /// Keeps the profile's other AdGuard fields. Every failure comes back as [AdGuardAddressError].
  Future<AdGuardAddressSaveResult> saveAdGuardAddress(String profileId, String host, String portText, String protocol,
      {AddressGuardDns dns = systemAddressGuardDns}) async {
    final cleanHost = normalizeAdGuardHost(host);
    if (cleanHost == null) return const AdGuardAddressError('Enter the AdGuard Home address, for example 192.168.1.1.');
    final port = int.tryParse(portText.trim());
    if (port == null || port < 1 || port > 65535) return const AdGuardAddressError('Port must be a number from 1 to 65535.');
    final proto = protocol.trim().toLowerCase();
    if (proto != 'http' && proto != 'https') return const AdGuardAddressError('Protocol must be http or https.');
    if (!await AddressGuard.isAllowed(cleanHost, dns: dns)) {
      return AdGuardAddressError('$cleanHost is not a private or Tailscale address. The app only talks to your own network.');
    }
    RouterProfile? existing;
    try {
      existing = await profileRepository.getProfileById(profileId);
    } catch (e) {
      return AdGuardAddressError('Could not read saved routers: ${e.runtimeType}.');
    }
    if (existing == null) return const AdGuardAddressError('Could not save: this router is not in the saved list.');
    final updated = existing.copyWith(adguardHost: cleanHost, adguardPort: port, adguardProtocol: proto);
    try {
      await profileRepository.saveProfile(updated);
    } catch (e) {
      return AdGuardAddressError('Could not save: ${e.runtimeType}.');
    }
    return AdGuardAddressSaved(updated);
  }
}
