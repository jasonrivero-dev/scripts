import 'dart:convert';

class EndpointInfo {
  const EndpointInfo({
    required this.name,
    required this.address,
    required this.kind,
    this.version,
    this.built,
    this.installed,
  });

  final String name;
  final String address;
  final String kind;
  final String? version;
  final DateTime? built;
  final DateTime? installed;

  bool get local => kind == 'local';
  bool get remote => kind == 'remote';
  bool get onHost => kind == 'host';

  static EndpointInfo? tryParse(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final name = json['name'];
      final address = json['address'];
      final kind = json['kind'];
      final version = json['version'];
      if (name is! String || address is! String || kind is! String) return null;
      return EndpointInfo(
        name: name,
        address: address,
        kind: kind,
        version: version is String ? version : null,
        built: _time(json['built']),
        installed: _time(json['installed']),
      );
    } on FormatException {
      return null;
    }
  }

  static DateTime? _time(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;
}

class ReplyFacts {
  const ReplyFacts({
    required this.status,
    required this.contentType,
    required this.length,
    this.serverTiming,
    this.upstreamRequest,
  });

  factory ReplyFacts.fromResponse(
    int status,
    Map<String, String> headers,
    int length,
  ) => ReplyFacts(
    status: status,
    contentType: headers['content-type'],
    length: length,
    serverTiming: headers['server-timing'],
    upstreamRequest: headers['x-upstream-request'],
  );

  final int status;
  final String? contentType;
  final int length;
  final String? serverTiming;
  final String? upstreamRequest;
}

sealed class ApiResult {
  const ApiResult({this.facts});

  final ReplyFacts? facts;
}

class ApiOk extends ApiResult {
  const ApiOk(this.status, this.body, this.headers, {super.facts});

  final int status;
  final String body;
  final Map<String, String> headers;
}

enum ApiFailureKind {
  apiError,
  tokenRefused,
  apiUnreachable,
  serverUnreachable,
  unexpectedReply,
}

class ApiFailure extends ApiResult {
  const ApiFailure(
    this.kind, {
    this.status,
    this.code,
    this.message,
    super.facts,
  });

  final ApiFailureKind kind;
  final int? status;
  final String? code;
  final String? message;
}
