import 'server_origin.dart';

final class PairingLinkException extends FormatException {
  const PairingLinkException([this.originError])
    : super('Invalid pairing link');

  final ServerOriginException? originError;
}

final class PairingLink {
  const PairingLink._({
    required this.origin,
    required this.code,
    this.certificateSha256,
  });

  factory PairingLink.parse(String input) {
    const invalid = PairingLinkException();
    final candidate = input.trim();
    // Uri normalizes away empty userinfo, so check the raw authority too.
    if (!candidate.startsWith('suchi://pair?')) throw invalid;
    final Uri uri;
    try {
      uri = Uri.parse(candidate);
    } on FormatException {
      throw invalid;
    }
    if (uri.scheme != 'suchi' ||
        uri.authority != 'pair' ||
        uri.path.isNotEmpty ||
        uri.hasFragment) {
      throw invalid;
    }
    final Map<String, List<String>> parameters;
    try {
      parameters = uri.queryParametersAll;
    } on FormatException {
      throw invalid;
    }
    final version = parameters['v']?.singleOrNull;
    final code = parameters['code']?.singleOrNull;
    final pin = parameters['cert_sha256']?.singleOrNull;
    final hex = RegExp(r'^[0-9a-f]{64}$');
    if (code == null ||
        !hex.hasMatch(code) ||
        parameters['server']?.length != 1) {
      throw invalid;
    }
    if (version == '2') {
      if (parameters.length != 4 || pin == null || !hex.hasMatch(pin)) {
        throw invalid;
      }
    } else if (version != '1' || parameters.length != 3) {
      throw invalid;
    }
    final Uri origin;
    try {
      origin = ServerOrigin.parse(parameters['server']!.single);
    } on ServerOriginException catch (error) {
      throw PairingLinkException(error);
    }
    if (pin != null && origin.scheme != 'https') throw invalid;
    return PairingLink._(origin: origin, code: code, certificateSha256: pin);
  }

  final Uri origin;
  final String code;
  final String? certificateSha256;
}
