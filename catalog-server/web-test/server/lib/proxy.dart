import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import 'guards.dart';
import 'token.dart';

const messageTokenMissing = 'The token file is missing or empty.';
const messageMethodNotAllowed = 'Method not allowed.';
const messageTooLarge = 'Request body too large.';
const messageApiUnreachable = 'The API server cannot be reached.';
const messageNotFound = 'No such page.';

const notSent = 'not-sent';
const proxyQueryKeys = ['page', 'per_page', 'bundle', 'released', 'stage'];

// The HTTPS front sends these when the catalog behind it does not answer; the catalog never does.
const frontUnreachableStatuses = {502, 504};

class ProxyRoute {
  const ProxyRoute(this.method, this.apiPath, {this.search = false});
  final String method;
  final String apiPath;
  final bool search;
}

const proxyRoutes = {
  '/proxy/bundle-versions/batch': ProxyRoute('POST', '/bundle-versions/batch'),
  '/proxy/bundle-versions': ProxyRoute('GET', '/bundle-versions'),
  '/proxy/robots/batch': ProxyRoute('POST', '/robots/batch'),
  '/proxy/robots/search': ProxyRoute('POST', '/robots/search', search: true),
};

double _ms(Stopwatch watch) => watch.elapsedMicroseconds / 1000;

class Proxy {
  Proxy({
    required this.apiUrl,
    required this.token,
    required this.client,
    required this.maxBodyBytes,
    required this.maxSearchBodyBytes,
    required this.timeout,
  });

  final Uri apiUrl;
  final TokenSource token;
  final http.Client client;
  final int maxBodyBytes;
  final int maxSearchBodyBytes;
  final Duration timeout;

  Future<Response> handle(Request request, ProxyRoute route) async {
    final total = Stopwatch()..start();
    final durations = <String, double>{};
    var upstream = notSent;

    Response finish(Response response) {
      final parts = [
        for (final e in durations.entries)
          '${e.key};dur=${e.value.toStringAsFixed(1)}',
        'total;dur=${_ms(total).toStringAsFixed(1)}',
      ];
      return response.change(
        headers: {
          'server-timing': parts.join(', '),
          'x-upstream-request': upstream,
        },
      );
    }

    if (request.method != route.method) {
      return finish(
        errorReply(
          405,
          'method_not_allowed',
          messageMethodNotAllowed,
        ).change(headers: {'allow': route.method}),
      );
    }

    final tokenWatch = Stopwatch()..start();
    final bearer = token.read();
    durations['token'] = _ms(tokenWatch);
    if (bearer == null) {
      return finish(errorReply(401, 'token_missing', messageTokenMissing));
    }

    final body = <int>[];
    final limit = route.search ? maxSearchBodyBytes : maxBodyBytes;
    if (route.method == 'POST') {
      final declared = request.contentLength;
      if (declared != null && declared > limit) {
        return finish(errorReply(413, 'too_large', messageTooLarge));
      }
      await for (final chunk in request.read()) {
        body.addAll(chunk);
        if (body.length > limit) {
          return finish(errorReply(413, 'too_large', messageTooLarge));
        }
      }
    }

    final all = request.requestedUri.queryParametersAll;
    final keys =
        route.method == 'GET'
            ? [
              for (final key in all.keys)
                if (proxyQueryKeys.contains(key)) key,
            ]
            : <String>[];
    final query = [
      for (final key in keys)
        for (final value in all[key]!)
          '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(value)}',
    ].join('&');
    final target = apiUrl.replace(
      path: route.apiPath,
      query: query.isEmpty ? null : query,
    );

    upstream =
        '${route.method} ${route.apiPath} query=${keys.join(',')} body=${body.length} auth=present';
    final outbound =
        http.Request(route.method, target)
          ..followRedirects = false
          ..headers['authorization'] = 'Bearer $bearer';
    if (route.method == 'POST') {
      outbound.headers['content-type'] = 'application/json';
      outbound.bodyBytes = body;
    }

    final apiWatch = Stopwatch()..start();
    try {
      final reply = await Future(() async {
        final streamed = await client.send(outbound);
        return http.Response.fromStream(streamed);
      }).timeout(timeout);
      durations['api'] = _ms(apiWatch);
      if (frontUnreachableStatuses.contains(reply.statusCode)) {
        return finish(
          errorReply(502, 'api_unreachable', messageApiUnreachable),
        );
      }
      final type = reply.headers['content-type'];
      return finish(
        Response(
          reply.statusCode,
          body: reply.bodyBytes,
          headers: type == null ? null : {'content-type': type},
        ),
      );
    } on Exception {
      durations['api'] = _ms(apiWatch);
      return finish(errorReply(502, 'api_unreachable', messageApiUnreachable));
    }
  }
}
