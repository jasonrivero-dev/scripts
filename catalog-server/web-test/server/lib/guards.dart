import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

const messageHostRefused = 'Host not allowed.';
const messageInternal = 'Internal error.';

Response errorReply(int status, String code, String message) => Response(
  status,
  body: jsonEncode({'error': code, 'message': message}),
  headers: {'content-type': 'application/json'},
);

const _httpPort = 80;

// Browsers leave port 80 out of the Host header. A plain IP address cannot come from a foreign page's name, so it is accepted.
bool _isPageHost(String host, int port, Set<String> names) {
  final suffix = ':$port';
  if (!host.endsWith(suffix) && port != _httpPort) return false;
  final name =
      host.endsWith(suffix)
          ? host.substring(0, host.length - suffix.length)
          : host;
  return names.contains(name) ||
      InternetAddress.tryParse(name)?.type == InternetAddressType.IPv4;
}

Middleware hostGuard(int port, {Set<String> pageHosts = const {}}) {
  final allowed = {'127.0.0.1:$port', 'localhost:$port'};
  return (inner) => (request) {
    final host = request.headers['host']?.toLowerCase();
    final accepted =
        host != null &&
        (allowed.contains(host) ||
            (pageHosts.isNotEmpty && _isPageHost(host, port, pageHosts)));
    if (!accepted) {
      return errorReply(403, 'host_refused', messageHostRefused);
    }
    return inner(request);
  };
}
