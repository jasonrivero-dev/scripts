import 'dart:convert';

import 'package:shelf/shelf.dart';

const messageHostRefused = 'Host not allowed.';
const messageInternal = 'Internal error.';

Response errorReply(int status, String code, String message) => Response(
  status,
  body: jsonEncode({'error': code, 'message': message}),
  headers: {'content-type': 'application/json'},
);

Middleware hostGuard(int port) {
  final allowed = {'127.0.0.1:$port', 'localhost:$port'};
  return (inner) => (request) {
    final host = request.headers['host']?.toLowerCase();
    if (host == null || !allowed.contains(host)) {
      return errorReply(403, 'host_refused', messageHostRefused);
    }
    return inner(request);
  };
}
