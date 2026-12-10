import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import 'config.dart';
import 'guards.dart';
import 'log.dart';
import 'notes.dart';
import 'proxy.dart';
import 'token.dart';

String endpointKind(Uri address) =>
    loopbackHosts.contains(address.host) ? 'local' : 'remote';

Handler buildHandler(
  Config config, {
  required TokenSource token,
  required http.Client client,
  required void Function(String line) log,
  DateTime Function()? clock,
}) {
  final proxy = Proxy(
    apiUrl: config.apiUrl,
    token: token,
    client: client,
    maxBodyBytes: config.proxyBodyMaxBytes,
    timeout: Duration(seconds: config.apiTimeoutSeconds),
  );
  final notes = Notes(
    file: config.notesFile,
    maxChars: config.noteMaxChars,
    maxBodyBytes: config.noteBodyMaxBytes,
    token: token,
    clock: clock,
  );

  Future<Response> route(Request request) async {
    final path = request.requestedUri.path;
    if (path == '/endpoint') {
      if (request.method != 'GET') {
        return errorReply(
          405,
          'method_not_allowed',
          messageMethodNotAllowed,
        ).change(headers: {'allow': 'GET'});
      }
      return Response.ok(
        jsonEncode({
          'name': config.endpointName,
          'address': config.apiUrl.toString(),
          'kind': endpointKind(config.apiUrl),
        }),
        headers: {'content-type': 'application/json'},
      );
    }
    if (path == '/notes') return notes.handle(request);
    final target = proxyRoutes[path];
    if (target != null) return proxy.handle(request, target);
    return errorReply(404, 'not_found', messageNotFound);
  }

  return const Pipeline()
      .addMiddleware(requestLog(log, clock: clock))
      .addMiddleware(hostGuard(config.bind.port))
      .addHandler(route);
}
