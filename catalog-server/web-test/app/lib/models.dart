import 'dart:convert';

class EndpointInfo {
  const EndpointInfo({
    required this.name,
    required this.address,
    required this.kind,
  });

  final String name;
  final String address;
  final String kind;

  bool get remote => kind == 'remote';

  static EndpointInfo? tryParse(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final name = json['name'];
      final address = json['address'];
      final kind = json['kind'];
      if (name is! String || address is! String || kind is! String) return null;
      return EndpointInfo(name: name, address: address, kind: kind);
    } on FormatException {
      return null;
    }
  }
}

sealed class ApiResult {
  const ApiResult();
}

class ApiOk extends ApiResult {
  const ApiOk(this.status, this.body, this.headers);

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
  const ApiFailure(this.kind, {this.status, this.code, this.message});

  final ApiFailureKind kind;
  final int? status;
  final String? code;
  final String? message;
}
