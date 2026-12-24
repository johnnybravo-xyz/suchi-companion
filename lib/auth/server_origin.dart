import 'dart:io';

import 'package:flutter/foundation.dart';

enum ServerOriginException implements Exception {
  empty,
  whitespace,
  invalid,
  missingScheme,
  unsupportedScheme,
  credentials,
  queryOrFragment,
  path,
  invalidPort,
  httpsRequired,
  nonLocalHttp,
}

abstract final class ServerOrigin {
  static Uri parse(String input, {bool allowDevelopmentHttp = true}) =>
      _parse(input, allowLocalHttp: kDebugMode && allowDevelopmentHttp);

  // Parses historical stored identities without authorizing a connection.
  // Every network entry point must use parse() before constructing a client.
  static Uri canonicalizeStoredIdentity(String input) =>
      _parse(input, allowLocalHttp: true);

  static Uri _parse(String input, {required bool allowLocalHttp}) {
    final candidate = input.trim();
    if (candidate.isEmpty) {
      throw ServerOriginException.empty;
    }
    if (candidate != input || candidate.contains(RegExp(r'\s'))) {
      throw ServerOriginException.whitespace;
    }

    final Uri uri;
    try {
      uri = Uri.parse(candidate);
    } on FormatException {
      throw ServerOriginException.invalid;
    }
    if (!uri.hasScheme || !uri.hasAuthority || uri.host.isEmpty) {
      throw ServerOriginException.missingScheme;
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw ServerOriginException.unsupportedScheme;
    }
    if (uri.userInfo.isNotEmpty) {
      throw ServerOriginException.credentials;
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw ServerOriginException.queryOrFragment;
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      throw ServerOriginException.path;
    }
    if (uri.port == 0) {
      throw ServerOriginException.invalidPort;
    }

    if (uri.scheme == 'http' && !allowLocalHttp) {
      throw ServerOriginException.httpsRequired;
    }
    if (uri.scheme == 'http' && !_isApprovedLocalHost(uri.host)) {
      throw ServerOriginException.nonLocalHttp;
    }

    return Uri(
      scheme: uri.scheme,
      host: uri.host.toLowerCase(),
      port: uri.hasPort ? uri.port : null,
    );
  }

  static bool _isApprovedLocalHost(String host) {
    if (host.toLowerCase() == 'localhost') return true;
    final address = InternetAddress.tryParse(host);
    if (address == null) return false;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return bytes[0] == 127 ||
          bytes[0] == 10 ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 && bytes[1] == 168);
    }
    if (address.type == InternetAddressType.IPv6) {
      final loopback =
          bytes.take(15).every((byte) => byte == 0) && bytes[15] == 1;
      final uniqueLocal = (bytes[0] & 0xfe) == 0xfc;
      return loopback || uniqueLocal;
    }
    return false;
  }
}
