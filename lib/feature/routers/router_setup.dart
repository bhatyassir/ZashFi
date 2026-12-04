import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'router_discovery.dart';

/*
 * One-tap router setup: installs ZashFi's permission file (docs/router/shaazifi.json) on the
 * router over SSH, so features that need it (speed limits) work without typing commands.
 *
 * Exactly three fixed commands run, in this order, and nothing else:
 *   1. cat > /usr/share/rpcd/acl.d/shaazifi.json.new     (the file arrives on stdin)
 *   2. jsonfilter ... .new && mv .new shaazifi.json      (only a file that parses is kept)
 *   3. /etc/init.d/rpcd reload                            (the router reads the new list)
 *
 * The password is only used for this one connection and is never stored. Only private
 * addresses are contacted. The router's SSH identity (host key) is remembered the first time;
 * if a different device answers later, setup stops before the password is sent.
 */

/// The SSH side, so tests can stand in for it.
abstract class SetupShell {
  /// Runs [command]; [stdin] is sent and closed first. Returns the exit code and output.
  Future<(int, String)> run(String command, {Uint8List? stdin});
  Future<void> close();
}

sealed class SetupResult {
  const SetupResult();
}

class SetupDone extends SetupResult {
  const SetupDone();
}

class SetupFailed extends SetupResult {
  const SetupFailed(this.message);
  final String message;
}

class RouterSetup {
  RouterSetup._();

  static const aclDir = '/usr/share/rpcd/acl.d';
  static const aclPath = '$aclDir/shaazifi.json';
  static const _tmp = '$aclPath.new';

  static const writeCommand = 'cat > $_tmp';
  static const checkCommand = "jsonfilter -i $_tmp -e '@.shaazifi.description' >/dev/null && mv $_tmp $aclPath";
  static const reloadCommand = '/etc/init.d/rpcd reload';
  static const cleanupCommand = 'rm -f $_tmp';

  /// The permission file must be the app's own: valid JSON with the shaazifi group.
  static bool isValidAcl(String json) {
    try {
      final d = jsonDecode(json);
      return d is Map && d['shaazifi'] is Map && (d['shaazifi'] as Map)['description'] is String;
    } catch (_) {
      return false;
    }
  }

  /// Installs [acl] through [shell].
  static Future<SetupResult> install(SetupShell shell, String acl) async {
    if (!isValidAcl(acl)) return const SetupFailed('The permission file in the app is damaged.');
    try {
      final (w, _) = await shell.run(writeCommand, stdin: Uint8List.fromList(utf8.encode(acl)));
      if (w != 0) return const SetupFailed("The router didn't let the app save its permission file.");
      final (c, _) = await shell.run(checkCommand);
      if (c != 0) {
        await shell.run(cleanupCommand);
        return const SetupFailed("The router couldn't read the permission file, so nothing changed.");
      }
      final (r, out) = await shell.run(reloadCommand);
      if (r != 0) return SetupFailed('The permission file is in place, but the router did not reload it: $out');
      return const SetupDone();
    } on TimeoutException {
      return const SetupFailed('The router stopped answering during setup.');
    } finally {
      await shell.close();
    }
  }
}

class SetupLoginFailed implements Exception {
  const SetupLoginFailed(this.message);
  final String message;
}

/// The real SSH connection (dartssh2), as root with a password.
class SshSetupShell implements SetupShell {
  SshSetupShell._(this._client);
  final SSHClient _client;

  /// The text kept for a host key: its type and fingerprint. dartssh2 hands the fingerprint
  /// over as text ("SHA256:..."); raw bytes are written as hex.
  static String keyId(String type, List<int> fingerprint) => fingerprint.every((b) => b > 0x20 && b < 0x7f)
      ? '$type ${String.fromCharCodes(fingerprint)}'
      : '$type ${fingerprint.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':')}';

  /// Whether to go on with a router that shows [seen]: yes the first time, or when it is the
  /// identity remembered before.
  static bool trust(String? known, String seen) => known == null || known.isEmpty || known == seen;

  static const changedMessage = "This router's identity is not the one the app saw last time, so setup stopped "
      'and your password was not sent. If you replaced or reset the router, tap "Forget old router" and try again.';

  /// Connects to [host]:22. Throws [SetupLoginFailed] with a plain message on failure.
  /// [knownKey] is the identity remembered for this router; [onNewKey] gets it the first time.
  static Future<SshSetupShell> connect(String host, String password,
      {String user = 'root', String? knownKey, void Function(String key)? onNewKey}) async {
    if (!RouterDiscovery.isPrivate(host)) throw const SetupLoginFailed('Setup only works with a router on your home network.');
    final SSHSocket socket;
    try {
      socket = await SSHSocket.connect(host, 22, timeout: const Duration(seconds: 8));
    } catch (_) {
      throw const SetupLoginFailed("Couldn't reach the router's SSH service. Make sure SSH is turned on "
          '(System > Administration in the router pages).');
    }
    var changed = false;
    final client = SSHClient(
      socket,
      username: user,
      onPasswordRequest: () => password,
      // Trust on first use: the key is checked before the password is sent.
      onVerifyHostKey: (type, fingerprint) {
        final seen = keyId(type, fingerprint);
        if (!trust(knownKey, seen)) {
          changed = true;
          return false;
        }
        if (knownKey == null || knownKey.isEmpty) onNewKey?.call(seen);
        return true;
      },
    );
    try {
      await client.authenticated.timeout(const Duration(seconds: 15));
    } catch (_) {
      client.close();
      throw SetupLoginFailed(changed ? changedMessage : 'The router did not accept that password.');
    }
    return SshSetupShell._(client);
  }

  @override
  Future<(int, String)> run(String command, {Uint8List? stdin}) async {
    final session = await _client.execute(command).timeout(const Duration(seconds: 20));
    if (stdin != null) session.stdin.add(stdin);
    await session.stdin.close();
    final out = StringBuffer();
    final reading = Future.wait([
      session.stdout.map(utf8.decode).forEach(out.write),
      session.stderr.map(utf8.decode).forEach(out.write),
    ]);
    await session.done.timeout(const Duration(seconds: 30));
    await reading.timeout(const Duration(seconds: 5), onTimeout: () => const []);
    return (session.exitCode ?? 1, out.toString().trim());
  }

  @override
  Future<void> close() async => _client.close();
}
