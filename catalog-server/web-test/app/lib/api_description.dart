import 'dart:convert';

const descriptionPath = '/openapi.json';
const _refPrefix = '#/';

class ApiParam {
  const ApiParam(this.name, this.type, this.required, this.text);

  final String name;
  final String type;
  final bool required;
  final String text;
}

class ApiReply {
  const ApiReply(this.status, this.text, this.example);

  final String status;
  final String text;
  final Object? example;
}

class ApiEndpoint {
  const ApiEndpoint({
    required this.method,
    required this.path,
    required this.tab,
    required this.summary,
    required this.text,
    required this.params,
    required this.exampleRequest,
    required this.replies,
  });

  final String method;
  final String path;
  final String tab;
  final String summary;
  final String text;
  final List<ApiParam> params;
  final String exampleRequest;
  final List<ApiReply> replies;
}

String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

/// The parts of the OpenAPI file that the page shows.
class ApiDescription {
  ApiDescription._(this.title, this.text, this.endpoints);

  final String title;
  final String text;
  final List<ApiEndpoint> endpoints;

  static ApiDescription? tryParse(String body) {
    try {
      final doc = jsonDecode(body) as Map<String, dynamic>;
      final info = doc['info'] as Map;
      return ApiDescription._(
        info['title'] as String,
        info['description'] as String,
        [
          for (final path in (doc['paths'] as Map).entries)
            for (final operation in (path.value as Map).entries)
              _endpoint(
                doc,
                path.key as String,
                operation.key as String,
                operation.value as Map,
              ),
        ],
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static Map _resolve(Map doc, Map node) {
    final ref = node[r'$ref'];
    if (ref is! String || !ref.startsWith(_refPrefix)) return node;
    Object? target = doc;
    for (final key in ref.substring(_refPrefix.length).split('/')) {
      target = (target as Map)[key];
    }
    return target as Map;
  }

  static Map? _json(Map node) =>
      ((node['content'] as Map?)?['application/json']) as Map?;

  static ApiEndpoint _endpoint(Map doc, String path, String method, Map op) {
    final body = op['requestBody'] as Map?;
    final json = body == null ? null : _json(body)!;
    final query = op['x-example-query'] as String?;
    final target = '$path${query == null ? '' : '?$query'}';
    return ApiEndpoint(
      method: method.toUpperCase(),
      path: path,
      tab: op['x-tab'] as String,
      summary: op['summary'] as String,
      text: op['description'] as String,
      params: [
        for (final p in (op['parameters'] as List?) ?? const [])
          ApiParam(
            p['name'] as String,
            _type(p['schema'] as Map),
            p['required'] == true,
            _text(p['description'] as String?, p['schema'] as Map),
          ),
        if (json != null) ..._fields(json['schema'] as Map, ''),
      ],
      exampleRequest: json == null
          ? '${method.toUpperCase()} $target'
          : '${method.toUpperCase()} $target\n${prettyJson(json['example'])}',
      replies: [
        for (final reply in (op['responses'] as Map).entries)
          _reply(reply.key as String, _resolve(doc, reply.value as Map)),
      ],
    );
  }

  static ApiReply _reply(String status, Map reply) => ApiReply(
    status,
    reply['description'] as String,
    _json(reply)?['example'],
  );

  static String _type(Map schema) => schema['type'] == 'array'
      ? 'list of ${_type(schema['items'] as Map)}s'
      : '${schema['type']}';

  static String _text(String? text, Map schema) => [
    ?text,
    if (schema['default'] != null) 'default ${schema['default']}',
  ].join('; ');

  static List<ApiParam> _fields(Map schema, String prefix) {
    final required = (schema['required'] as List?) ?? const [];
    final fields = <ApiParam>[];
    for (final MapEntry(:key, :value)
        in (schema['properties'] as Map).entries) {
      final field = value as Map;
      fields.add(
        ApiParam(
          '$prefix$key',
          _type(field),
          required.contains(key),
          _text(field['description'] as String?, field),
        ),
      );
      final items = field['items'];
      if (items is Map && items['type'] == 'object') {
        fields.addAll(_fields(items, '$prefix$key[].'));
      }
    }
    return fields;
  }
}
