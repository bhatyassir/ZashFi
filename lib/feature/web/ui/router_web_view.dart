import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/net/address_guard.dart';
import '../../../core/net/trust_store.dart';
import '../../../core/platform/native_bridge.dart';
import '../../../ui/components/sf_components.dart';
import '../router_web_pages.dart';

/// Where the router's own web pages may go, and the session hand-over script.
class SecureWebNavigation {
  SecureWebNavigation._();

  static Uri? _parse(String url) {
    final u = Uri.tryParse(url);
    return (u == null || !(u.scheme == 'http' || u.scheme == 'https') || u.host.isEmpty || u.userInfo.isNotEmpty) ? null : u;
  }

  static bool isInternalNavigation(String url, String routerOrigin) {
    final target = _parse(url), origin = _parse(routerOrigin);
    if (target == null || origin == null) return false;
    return target.scheme == origin.scheme && target.host.toLowerCase() == origin.host.toLowerCase() && target.port == origin.port;
  }

  static Future<bool> isNavigationAllowed(String url) async {
    final target = _parse(url);
    if (target == null) return false;
    return AddressGuard.isAllowed(target.host);
  }

  static final _token = RegExp(r'^[0-9a-f]{32}$');
  static bool isValidToken(String token) => _token.hasMatch(token);

  static bool verifyFingerprint(List<int>? der, String? pinned) {
    if (der == null || der.isEmpty || pinned == null || pinned.trim().isEmpty) return false;
    return TrustStore.fingerprintOf(der).toUpperCase() == pinned.trim().toUpperCase();
  }

  static String buildSessionInjectionScript(String token, String routerOrigin) {
    if (!isValidToken(token)) throw ArgumentError('Malformed or unsafe ubus session token');
    final origin = _parse(routerOrigin);
    if (origin == null) throw ArgumentError('Invalid router origin');
    // Check the executing document as well, since navigation can start before the script runs.
    return "(function() { if (location.origin !== ${jsonEncode(origin.origin)}) return; "
        "try { sessionStorage.setItem('untangled-session', ${jsonEncode(token)}); } catch(e) {} })();";
  }
}

/// Clears cookies and web storage of the router pages (sign-out, forget router).
class WebStorageManager {
  WebStorageManager._();
  static Future<void> clearAll() async {
    try {
      await WebViewCookieManager().clearCookies();
      final c = WebViewController();
      await c.clearLocalStorage();
      await c.clearCache();
    } catch (_) {}
  }
}

/// The router's LuCI or UnTangled pages, pinned to the approved certificate and to the router.
class RouterWebView extends StatefulWidget {
  const RouterWebView({
    super.key,
    required this.routerOrigin,
    required this.pinnedFingerprint,
    required this.targetUrl,
    required this.sessionToken,
    this.onCertMismatch,
    this.onConnectionError,
  });
  final String routerOrigin, pinnedFingerprint, targetUrl, sessionToken;
  final ValueChanged<String>? onCertMismatch;
  final VoidCallback? onConnectionError;
  @override
  State<RouterWebView> createState() => _RouterWebViewState();
}

class _RouterWebViewState extends State<RouterWebView> {
  late final WebViewController _controller;
  String? _stopped;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) async {
          if (!await SecureWebNavigation.isNavigationAllowed(request.url)) return NavigationDecision.prevent;
          if (SecureWebNavigation.isInternalNavigation(request.url, widget.routerOrigin)) return NavigationDecision.navigate;
          // External links open in the phone's browser.
          unawaited(NativeBridge.openUrl(request.url));
          return NavigationDecision.prevent;
        },
        onPageStarted: (url) {
          if (SecureWebNavigation.isInternalNavigation(url, widget.routerOrigin) &&
              SecureWebNavigation.isValidToken(widget.sessionToken)) {
            unawaited(_controller
                .runJavaScript(SecureWebNavigation.buildSessionInjectionScript(widget.sessionToken, widget.routerOrigin))
                .catchError((_) {}));
          }
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame ?? false) widget.onConnectionError?.call();
        },
        onSslAuthError: (error) async {
          final der = error.certificate?.data;
          if (SecureWebNavigation.verifyFingerprint(der, widget.pinnedFingerprint)) {
            // The certificate is exactly the one approved for this router.
            await error.proceed();
          } else {
            await error.cancel();
            final presented = der == null ? 'UNKNOWN' : TrustStore.fingerprintOf(der);
            if (mounted) setState(() => _stopped = presented);
            widget.onCertMismatch?.call(presented);
          }
        },
      ));
    unawaited(_loadRouterPage());
  }

  Future<void> _loadRouterPage() async {
    final url = widget.targetUrl;
    final origin = widget.routerOrigin;
    if (!SecureWebNavigation.isInternalNavigation(url, origin) ||
        !await SecureWebNavigation.isNavigationAllowed(url)) {
      if (mounted) setState(() => _stopped = 'address');
      return;
    }
    if (!mounted || widget.targetUrl != url || widget.routerOrigin != origin) return;
    await _controller.loadRequest(Uri.parse(url));
  }

  @override
  void didUpdateWidget(RouterWebView old) {
    super.didUpdateWidget(old);
    if (old.targetUrl != widget.targetUrl || old.routerOrigin != widget.routerOrigin) unawaited(_loadRouterPage());
  }

  @override
  Widget build(BuildContext context) {
    if (_stopped != null) {
      return MessageView(
        title: _stopped == 'address' ? 'Router address refused' : 'Stopped: certificate changed',
        body: _stopped == 'address'
            ? 'This page must use the configured router address.'
            : 'The router pages showed a different security certificate from the one you approved, so they were not opened.',
        action: 'Try again',
        onAction: () {
          setState(() => _stopped = null);
          unawaited(_loadRouterPage());
        },
      );
    }
    return WebViewWidget(controller: _controller);
  }
}

/// "Open in the router pages": LuCI, or a choice with UnTangled when the router serves it.
class RouterPageButton extends StatelessWidget {
  const RouterPageButton({super.key, required this.label, required this.hasUntangled, required this.onOpen});
  final String label;
  final bool hasUntangled;
  final ValueChanged<RouterWebUi> onOpen;
  @override
  Widget build(BuildContext context) {
    if (!hasUntangled) return GhostButton(label, onPressed: () => onOpen(RouterWebUi.luci));
    return PopupMenuButton<RouterWebUi>(
      onSelected: onOpen,
      itemBuilder: (_) => [
        for (final ui in RouterWebUi.values) PopupMenuItem(value: ui, child: Text('Open in ${ui.label}')),
      ],
      child: IgnorePointer(child: GhostButton(label, onPressed: () {})),
    );
  }
}
