import 'dart:convert';

import 'errors.dart';
import 'models.dart';

/// Validates settings and encodes the endpoint with escaped proxy credentials.
String? proxyUrl(ProxySettings settings) {
  if (settings.kind == ProxyKind.none) return null;
  final host = settings.host.trim();
  if (host.isEmpty || RegExp(r'[\s\x00-\x1f\x7f/\\@?#%<>^|]').hasMatch(host)) {
    throw const KdError(KdErrorCode.invalidArgument, 'Invalid proxy host');
  }
  if (settings.port < 1 || settings.port > 65535) {
    throw const KdError(
      KdErrorCode.invalidArgument,
      'Proxy port must be 1 through 65535',
    );
  }
  String authority;
  try {
    final address = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    if (address.contains(':')) {
      Uri.parseIPv6Address(address);
      authority = '[$address]';
    } else {
      if (host.contains('[') || host.contains(']')) {
        throw const FormatException();
      }
      authority = Uri(scheme: 'http', host: host).authority;
    }
  } on FormatException {
    throw const KdError(KdErrorCode.invalidArgument, 'Invalid proxy host');
  }

  final user = settings.username;
  final password = settings.password;
  if ((user.isEmpty && password.isNotEmpty) ||
      RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch('$user$password')) {
    throw const KdError(
      KdErrorCode.invalidArgument,
      'Invalid proxy credentials',
    );
  }
  if (settings.kind == ProxyKind.http && user.contains(':')) {
    throw const KdError(
      KdErrorCode.invalidArgument,
      'HTTP proxy username cannot contain a colon',
    );
  }
  if (settings.kind == ProxyKind.socks5 &&
      user.isNotEmpty &&
      (password.isEmpty || utf8.encode(user).length > 255 || utf8.encode(password).length > 255)) {
    throw const KdError(
      KdErrorCode.invalidArgument,
      'SOCKS5 credentials must each contain 1 to 255 UTF-8 bytes',
    );
  }
  final credentials = user.isEmpty
      ? ''
      : '${Uri.encodeComponent(user)}:${Uri.encodeComponent(password)}@';
  return '${settings.kind.name}://$credentials$authority:${settings.port}';
}
