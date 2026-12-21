import 'package:flutter/foundation.dart';

import '../../core/adguard/adguard_client.dart';
import '../../core/adguard/adguard_error.dart';
import '../router/feature_models.dart' show CancelToken;
import 'adguard_models.dart';
import 'adguard_repository.dart';

sealed class AdGuardUiState {
  const AdGuardUiState();
}

class AdGuardLoading extends AdGuardUiState {
  const AdGuardLoading();
}

class AdGuardLoaded extends AdGuardUiState {
  const AdGuardLoaded(this.dashboard);
  final AdGuardDashboard dashboard;
}

class AdGuardFeatureNotInstalled extends AdGuardUiState {
  const AdGuardFeatureNotInstalled({
    this.message = 'AdGuard Home is not installed on this router or not running on this port.',
    this.diagnostic,
  });
  final String message;
  final AdGuardProbeDiagnostic? diagnostic;
}

class AdGuardWrongPassword extends AdGuardUiState {
  const AdGuardWrongPassword([this.message = 'AdGuard username or password incorrect.']);
  final String message;
}

class AdGuardRateLimitedState extends AdGuardUiState {
  AdGuardRateLimitedState({this.retryAfterSeconds, String? message})
      : message = message ?? AdGuardRateLimited.waitMessage(retryAfterSeconds);
  final int? retryAfterSeconds;
  final String message;
}

class AdGuardRouterUnreachable extends AdGuardUiState {
  const AdGuardRouterUnreachable([this.message = 'Could not reach AdGuard Home.']);
  final String message;
}

class AdGuardDemoData extends AdGuardUiState {
  const AdGuardDemoData(this.dashboard);
  final AdGuardDashboard dashboard;
}

sealed class PendingConfirmation {
  const PendingConfirmation(this.title, this.message);
  final String title;
  final String message;
}

class ProtectionToggle extends PendingConfirmation {
  const ProtectionToggle(this.enabled, this.durationMs, super.title, super.message);
  final bool enabled;
  final int? durationMs;
}

class SafeBrowsingToggle extends PendingConfirmation {
  const SafeBrowsingToggle(this.enabled, super.title, super.message);
  final bool enabled;
}

class AdGuardStateHolder {
  AdGuardStateHolder(this.repository, {this.isDemo = false});

  static const refreshInterval = Duration(seconds: 5);

  final AdGuardRepository repository;
  final bool isDemo;

  final ValueNotifier<AdGuardUiState> state = ValueNotifier(const AdGuardLoading());
  final ValueNotifier<PendingConfirmation?> pendingConfirmation = ValueNotifier(null);

  String? _inMemoryPassword;

  void setPassword(String password) => _inMemoryPassword = password;
  void clearPassword() => _inMemoryPassword = null;
  bool hasPassword() => _inMemoryPassword != null;
  String? getPassword() => _inMemoryPassword;

  bool _needsUserAction() => switch (state.value) {
        AdGuardWrongPassword() || AdGuardRateLimitedState() || AdGuardFeatureNotInstalled() => true,
        _ => false,
      };

  Future<void> pollWhileActive(CancelToken token) async {
    await refresh();
    if (_needsUserAction()) return;
    while (!token.isCancelled) {
      await Future<void>.delayed(refreshInterval);
      if (token.isCancelled) return;
      await refresh();
      if (_needsUserAction()) return;
    }
  }

  Future<void> refresh() async {
    if (isDemo) {
      state.value = AdGuardDemoData(await repository.loadDashboard());
      return;
    }
    try {
      final probe = await repository.probeDetailed();
      if (!probe.isAdGuard) {
        state.value = AdGuardFeatureNotInstalled(diagnostic: probe.diagnostic);
        return;
      }
      state.value = AdGuardLoaded(await repository.loadDashboard());
    } on AdGuardUnauthorized catch (e) {
      state.value = AdGuardWrongPassword(e.message);
    } on AdGuardRateLimited catch (e) {
      state.value = AdGuardRateLimitedState(retryAfterSeconds: e.retryAfterSeconds, message: e.message);
    } on AdGuardNotAdGuardHome catch (e) {
      state.value = AdGuardFeatureNotInstalled(message: e.message);
    } catch (e) {
      final text = e is AdGuardError ? e.message : e.toString();
      state.value = AdGuardRouterUnreachable(text.isEmpty ? 'Could not reach AdGuard Home.' : text);
    }
  }

  void requestProtectionToggle(bool enabled, [int? durationMs]) {
    final minutes = durationMs == null ? 0 : durationMs ~/ 60000;
    final title = enabled
        ? 'Enable Protection?'
        : (durationMs != null ? 'Pause Protection for $minutes Minutes?' : 'Disable Protection?');
    final message = enabled
        ? 'AdGuard Home will resume blocking ads, trackers, and malicious domains for all devices.'
        : (durationMs != null
            ? 'AdGuard Home will stop blocking for $minutes minutes, then automatically re-enable.'
            : 'Ads and malicious websites will not be blocked until you turn protection back on.');
    pendingConfirmation.value = ProtectionToggle(enabled, durationMs, title, message);
  }

  void requestSafeBrowsingToggle(bool enabled) {
    pendingConfirmation.value = SafeBrowsingToggle(
      enabled,
      enabled ? 'Enable Safe Browsing?' : 'Disable Safe Browsing?',
      enabled
          ? "Checks requested domains against AdGuard's malware and phishing blacklist."
          : 'Turns off malware and phishing site checking.',
    );
  }

  Future<void> confirmPendingAction() async {
    final action = pendingConfirmation.value;
    if (action == null) return;
    pendingConfirmation.value = null;
    switch (action) {
      case ProtectionToggle():
        await repository.setProtection(action.enabled, action.durationMs);
      case SafeBrowsingToggle():
        await repository.setSafeBrowsing(action.enabled);
    }
    // Read back real server state: no optimistic UI.
    await refresh();
  }

  void dismissPendingAction() => pendingConfirmation.value = null;

  void dispose() {
    state.dispose();
    pendingConfirmation.dispose();
  }
}
