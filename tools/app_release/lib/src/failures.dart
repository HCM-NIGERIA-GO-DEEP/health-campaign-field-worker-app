/// Why something with the server did not work.
///
/// [text] is written in this file, never taken from an exception or from an answer. So it holds no address, no signed
/// link, no login and no password, and it is always safe to print.
sealed class ServerFailure implements Exception {
  const ServerFailure(this.what);

  /// Completes the sentence "Could not ...".
  final String what;
  String get text;

  @override
  String toString() => text;
}

/// The two requests for which a status means something else than for all others.
const logIn = 'log in', uploadApk = 'upload the APK';

/// No connection, a broken connection, or the time [limit].
class NoAnswer extends ServerFailure {
  const NoAnswer(super.what, {this.limit, this.detail = ''});
  final Duration? limit;

  /// One more sentence of this tool, with a space in front.
  final String detail;

  @override
  String get text => limit == null
      ? 'Could not $what: no connection, or it ended early.$detail'
      : 'Could not $what: no answer within ${limit!.inSeconds} seconds.$detail';
}

/// A status that is not 200 to 299; for a request as a phone: not 200.
class Refused extends ServerFailure {
  const Refused(super.what, this.status, {this.code, this.withLogin = false});
  final int status;

  /// The short code of the server for the reason, for example `INVALID_REQUEST`. Never its words.
  final String? code;

  /// The request carried a login.
  final bool withLogin;

  @override
  String get text => 'Could not $what: the server answered $status${code == null ? '' : ' ($code)'}$_reason.';

  String get _reason => switch (status) {
        400 || 401 when what == logIn => ': wrong user or password, or the account is locked. '
            'After too many wrong passwords, wait one hour',
        // A server can answer 401 for both reasons, or 403 for the second.
        401 when withLogin => ': the login has ended, or this account has no right to do this',
        403 when withLogin => ': this account has no right to do this',
        413 when what == uploadApk => ': the APK is larger than the server allows',
        429 => ': too many requests. Try again in a few minutes',
        _ => '',
      };
}

/// The server answered, but not in the expected shape.
class Unreadable extends ServerFailure {
  const Unreadable(super.what);

  @override
  String get text => 'Could not $what: the answer of the server is not readable.';
}

enum FileFault { address, unknown, noParts, size, checksum, webPage, packed }

/// The server works, the file does not.
class FileProblem extends ServerFailure {
  const FileProblem(this.fault, {required this.fileId}) : super('use the APK on the server');
  final FileFault fault;

  /// Letters, digits, `_` and `-`. Empty when the address of the APK has no such id.
  final String fileId;

  @override
  String get text => switch (fault) {
        FileFault.address => 'Phones do not accept the address of the APK: it is not https, and no file id.',
        FileFault.unknown => 'The file service does not know this file ($fileId).',
        FileFault.noParts => 'The storage does not send parts of a file, so phones cannot continue a download.',
        FileFault.size => 'The APK on the server has another size.',
        FileFault.checksum => 'The APK on the server has another checksum.',
        FileFault.webPage => 'The storage sends the APK as a web page (text/html), and phones refuse that.',
        FileFault.packed => 'The storage sends the APK packed (gzip), and phones refuse that.',
      };
}
