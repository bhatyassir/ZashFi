/// Errors from AdGuard Home calls.
sealed class AdGuardError implements Exception {
  const AdGuardError(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() => message;
}

class AdGuardUnauthorized extends AdGuardError {
  const AdGuardUnauthorized([super.message = 'AdGuard username or password incorrect']);
}

class AdGuardRateLimited extends AdGuardError {
  AdGuardRateLimited({this.retryAfterSeconds, String? message}) : super(message ?? waitMessage(retryAfterSeconds));
  final int? retryAfterSeconds;

  static String waitMessage(int? retryAfterSeconds) {
    if (retryAfterSeconds == null) return 'Too many failed login attempts. Please wait a while.';
    final mins = (retryAfterSeconds + 59) ~/ 60;
    return mins > 1
        ? 'Too many failed login attempts. Please wait $mins minutes.'
        : 'Too many failed login attempts. Please wait $retryAfterSeconds seconds.';
  }
}

class AdGuardNotAdGuardHome extends AdGuardError {
  const AdGuardNotAdGuardHome([super.message = 'Target endpoint is not an AdGuard Home instance']);
}

class AdGuardUnreachable extends AdGuardError {
  const AdGuardUnreachable([super.message = 'Could not reach AdGuard Home', super.cause]);
}

class AdGuardHttpError extends AdGuardError {
  AdGuardHttpError(this.statusCode, String message) : super('HTTP $statusCode: $message');
  final int statusCode;
}
