import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/proxy.dart';
import 'package:web_test_server/server.dart';

const webSources = '../app/web';

void main() {
  final doc = jsonDecode(File('$webSources/$apiFile').readAsStringSync()) as Map;

  Object? resolve(String ref) => ref
      .substring(2)
      .split('/')
      .fold<Object?>(doc, (node, key) => (node as Map?)?[key]);

  test('describes exactly the routes the page can call', () {
    final described = {
      for (final path in (doc['paths'] as Map).entries)
        for (final method in (path.value as Map).keys)
          '${'$method'.toUpperCase()} ${path.key}',
    };
    expect(described, {
      for (final route in proxyRoutes.values) '${route.method} ${route.apiPath}',
    });
  });

  test('names every query key the page forwards, and no other', () {
    final list = (doc['paths'] as Map)['/bundle-versions'] as Map;
    final names = [
      for (final p in (list['get'] as Map)['parameters'] as List) p['name'],
    ];
    expect(names, unorderedEquals(proxyQueryKeys));
  });

  test('every reference points at something, every definition is used', () {
    final refs = <String>{};
    void walk(Object? node) {
      if (node is List) node.forEach(walk);
      if (node is! Map) return;
      final ref = node[r'$ref'];
      if (ref is String) refs.add(ref);
      node.values.forEach(walk);
    }

    walk(doc);
    for (final ref in refs) {
      expect(resolve(ref), isA<Map>(), reason: ref);
    }
    final components = doc['components'] as Map;
    for (final kind in ['schemas', 'responses']) {
      for (final name in (components[kind] as Map).keys) {
        expect(refs, contains('#/components/$kind/$name'));
      }
    }
  });

  test('is served as a download, other files are not', () async {
    final handler = staticHandler(webSources);
    Future<Response> get(String path) async =>
        handler(Request('GET', Uri.parse('http://127.0.0.1:8490$path')));
    final file = await get('/$apiFile');
    expect(file.statusCode, 200);
    expect(file.headers['content-type'], contains('application/json'));
    expect(
      file.headers['content-disposition'],
      'attachment; filename="catalog-openapi.json"',
    );
    expect((await get('/')).headers['content-disposition'], isNull);
  });
}
