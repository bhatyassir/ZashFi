import 'package:flutter/foundation.dart';

import '../../core/session/session_manager.dart';

class AddRouterUiState {
  const AddRouterUiState({
    this.name = '',
    this.address = '',
    this.isProbing = false,
    this.errorMessage,
    this.diagnostic,
    this.discoveredFingerprint,
    this.isHttp = false,
    this.showApprovalDialog = false,
  });
  final String name;
  final String address;
  final bool isProbing;
  final String? errorMessage;
  final ProbeDiagnostic? diagnostic;
  final String? discoveredFingerprint;
  final bool isHttp;
  final bool showApprovalDialog;

  AddRouterUiState copyWith({
    String? name,
    String? address,
    bool? isProbing,
    Object? errorMessage = _keep,
    Object? diagnostic = _keep,
    String? discoveredFingerprint,
    bool? isHttp,
    bool? showApprovalDialog,
  }) =>
      AddRouterUiState(
        name: name ?? this.name,
        address: address ?? this.address,
        isProbing: isProbing ?? this.isProbing,
        errorMessage: identical(errorMessage, _keep) ? this.errorMessage : errorMessage as String?,
        diagnostic: identical(diagnostic, _keep) ? this.diagnostic : diagnostic as ProbeDiagnostic?,
        discoveredFingerprint: discoveredFingerprint ?? this.discoveredFingerprint,
        isHttp: isHttp ?? this.isHttp,
        showApprovalDialog: showApprovalDialog ?? this.showApprovalDialog,
      );
}

const _keep = Object();

/// Input text, probe, error state and certificate approval for the Add Router flow.
class AddRouterStateHolder {
  AddRouterStateHolder(this.sessionManager);
  final SessionManager sessionManager;

  final ValueNotifier<AddRouterUiState> state = ValueNotifier(const AddRouterUiState());

  void onNameChanged(String v) => state.value = state.value.copyWith(name: v, errorMessage: null, diagnostic: null);

  void onAddressChanged(String v) => state.value = state.value.copyWith(address: v, errorMessage: null, diagnostic: null);

  void openDialog({String initialAddress = '', String initialName = 'My Router'}) =>
      state.value = AddRouterUiState(name: initialName, address: initialAddress);

  void dismissDialog() {
    if (!state.value.isProbing) state.value = const AddRouterUiState();
  }

  void dismissApproval() => state.value = state.value.copyWith(showApprovalDialog: false);

  Future<void> probe() async {
    final address = state.value.address.trim();
    if (address.isEmpty) return;
    state.value = state.value.copyWith(isProbing: true, errorMessage: null, diagnostic: null);
    try {
      final fp = await sessionManager.probeCertificate(address);
      state.value = state.value.copyWith(
        isProbing: false,
        discoveredFingerprint: fp,
        isHttp: fp == 'HTTP_NO_PIN' || address.startsWith('http://'),
        showApprovalDialog: true,
        errorMessage: null,
        diagnostic: null,
      );
    } catch (e) {
      final diag = e is ProbeException
          ? e.diagnostic
          : ProbeDiagnostic(exceptionClass: e.runtimeType.toString(), socketConnected: false, detail: e.toString());
      final msg = e.toString();
      state.value = state.value.copyWith(
        isProbing: false,
        errorMessage: msg.isEmpty ? 'Failed to reach router' : msg,
        diagnostic: diag,
      );
    }
  }

  void dispose() => state.dispose();
}
