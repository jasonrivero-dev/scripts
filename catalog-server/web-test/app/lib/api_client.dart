import 'dart:convert';

import 'package:http/http.dart' as http;

import 'diagnostics/recorder.dart';
import 'models.dart';

const batchPath = '/proxy/bundle-versions/batch';
const tokenRefusedStatus = 401;
const apiUnreachableStatus = 502;
const apiUnreachableCode = 'api_unreachable';

class ApiClient {
  ApiClient(this._client, this._origin);

  final http.Client _client;
  final Recorder recorder = Recorder();
  final Uri _origin;

  Uri _uri(String path, Map<String, String>? query) => Uri(
    scheme: _origin.scheme,
    host: _origin.host,
    port: _origin.port,
    path: path,
    queryParameters: query == null || query.isEmpty ? null : query,
  );

  Future<ApiResult> getEndpoint() =>
      _send(() => _client.get(_uri('/endpoint', null)));

  Future<ApiResult> get(String path, {Map<String, String>? query}) =>
      _send(() => _client.get(_uri(path, query)));

  Future<ApiResult> post(String path, String body) => _send(
    () => _client.post(
      _uri(path, null),
      headers: {'content-type': 'application/json'},
      body: body,
    ),
  );

  Future<ApiResult> postNote(String screen, String text) =>
      post('/notes', jsonEncode({'screen': screen, 'text': text}));

  Future<ApiResult> _send(Future<http.Response> Function() request) async {
    final http.Response response;
    try {
      response = await request();
    } on Exception {
      return const ApiFailure(ApiFailureKind.serverUnreachable);
    }
    return classify(response);
  }

  static ApiResult classify(http.Response response) {
    final status = response.statusCode;
    final facts = ReplyFacts.fromResponse(
      status,
      response.headers,
      response.bodyBytes.length,
    );
    if (status >= 200 && status < 300) {
      return ApiOk(status, response.body, response.headers, facts: facts);
    }
    String? code;
    String? message;
    try {
      final json = jsonDecode(response.body);
      if (json is Map && json['error'] is String && json['message'] is String) {
        code = json['error'] as String;
        message = json['message'] as String;
      }
    } on FormatException {
      // not JSON: handled below
    }
    if (code == null || message == null) {
      return ApiFailure(
        ApiFailureKind.unexpectedReply,
        status: status,
        facts: facts,
      );
    }
    if (status == tokenRefusedStatus) {
      return ApiFailure(
        ApiFailureKind.tokenRefused,
        status: status,
        code: code,
        message: message,
        facts: facts,
      );
    }
    if (status == apiUnreachableStatus && code == apiUnreachableCode) {
      return ApiFailure(
        ApiFailureKind.apiUnreachable,
        status: status,
        code: code,
        message: message,
        facts: facts,
      );
    }
    return ApiFailure(
      ApiFailureKind.apiError,
      status: status,
      code: code,
      message: message,
      facts: facts,
    );
  }
}
