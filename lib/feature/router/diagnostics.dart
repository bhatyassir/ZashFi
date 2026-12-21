import 'router_reader.dart';

/// Network diagnostics run on the router: ping, traceroute and DNS lookup of one typed host.
/// Commands and arguments copy LuCI's diagnostics page. Only the host varies, and only a plain
/// host name or IPv4 address is accepted, so nothing else can reach the router's shell.
enum DiagnosticsTool {
  ping('Ping'),
  traceroute('Trace route'),
  lookup('DNS lookup');

  const DiagnosticsTool(this.label);
  final String label;
}

class Diagnostics {
  Diagnostics._();

  static final _hostname = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$');

  /// A host name (letters, digits, dots, hyphens; not starting or ending with - or .) or an IPv4 address.
  static bool isSafeHost(String host) => host.isNotEmpty && host.length <= 253 && _hostname.hasMatch(host);

  static const _pingArgs = ['-4', '-c', '5', '-W', '1'];
  static const _traceArgs = ['-4', '-q', '1', '-w', '1', '-n', '-m', '20'];

  /// The command lines to try, in order. Null for an unsafe host.
  static List<(String, List<String>)>? commandsFor(DiagnosticsTool tool, String host) {
    if (!isSafeHost(host)) return null;
    return switch (tool) {
      DiagnosticsTool.ping => [for (final c in ['/bin/ping', '/usr/bin/ping']) (c, [..._pingArgs, host])],
      DiagnosticsTool.traceroute => [
          for (final c in ['/bin/traceroute', '/usr/bin/traceroute']) (c, [..._traceArgs, host])
        ],
      DiagnosticsTool.lookup => [
          ('/usr/bin/nslookup', [host])
        ],
    };
  }

  /// True when [command] with [params] is exactly one of the lines [commandsFor] can produce.
  static bool isAllowed(String command, List<String> params) {
    if (params.isEmpty) return false;
    final host = params.last;
    return DiagnosticsTool.values.any(
        (t) => commandsFor(t, host)?.any((c) => c.$1 == command && sameList(c.$2, params)) ?? false);
  }

  /// Sample output for demo mode (no router contacted).
  static String demoOutput(DiagnosticsTool tool, String host) => switch (tool) {
        DiagnosticsTool.ping => 'PING $host (203.0.113.10): 56 data bytes\n64 bytes from 203.0.113.10: seq=0 ttl=57 time=12.4 ms\n'
            '64 bytes from 203.0.113.10: seq=1 ttl=57 time=11.9 ms\n\n--- $host ping statistics ---\n5 packets transmitted, 5 packets received, 0% packet loss',
        DiagnosticsTool.traceroute =>
          'traceroute to $host (203.0.113.10), 20 hops max\n 1  192.168.1.1  0.6 ms\n 2  10.0.0.1  4.1 ms\n 3  203.0.113.10  12.0 ms',
        DiagnosticsTool.lookup => 'Server:\t\t127.0.0.1\nAddress:\t127.0.0.1:53\n\nName:\t$host\nAddress: 203.0.113.10',
      };
}
