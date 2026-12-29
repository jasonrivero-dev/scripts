import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

import 'config.dart';
import 'guards.dart';
import 'log.dart';
import 'notes.dart';
import 'proxy.dart';
import 'token.dart';

String endpointKind(Config config) {
  if (config.pageHosts.isNotEmpty) return 'host';
  return loopbackHosts.contains(config.apiUrl.host) ? 'local' : 'remote';
}

const staticMethods = 'GET, HEAD';

void checkWebRoot(String path) {
  if (!Directory(path).existsSync()) {
    throw ConfigError('web root is missing: $path');
  }
}

Handler staticHandler(String webRoot) {
  Response notFound() => errorReply(404, 'not_found', messageNotFound);
  if (!Directory(webRoot).existsSync()) return (request) => notFound();
  final files = createStaticHandler(webRoot, defaultDocument: 'index.html');
  return (request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return errorReply(
        405,
        'method_not_allowed',
        messageMethodNotAllowed,
      ).change(headers: {'allow': staticMethods});
    }
    final response = await files(request);
    if (response.statusCode == 404) return notFound();
    return response.change(headers: {'cache-control': 'no-store'});
  };
}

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
    maxSearchBodyBytes: config.proxySearchBodyMaxBytes,
    timeout: Duration(seconds: config.apiTimeoutSeconds),
  );
  final files = staticHandler(config.webRoot);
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
          'kind': endpointKind(config),
        }),
        headers: {'content-type': 'application/json'},
      );
    }
    if (path == '/notes') return notes.handle(request);
    final target = proxyRoutes[path];
    if (target != null) return proxy.handle(request, target);
    if (path == '/proxy' || path.startsWith('/proxy/')) {
      return errorReply(404, 'not_found', messageNotFound);
    }
    return files(request);
  }

  return const Pipeline()
      .addMiddleware(requestLog(log, clock: clock))
      .addMiddleware(hostGuard(config.bind.port, pageHosts: config.pageHosts))
      .addHandler(route);
}
