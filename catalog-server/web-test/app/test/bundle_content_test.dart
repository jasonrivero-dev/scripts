import 'package:flutter_test/flutter_test.dart';
import 'package:web_test_app/bundle_content.dart';

void main() {
  test('parts inside parts follow their parent with a higher depth', () {
    final parts = sbomParts({
      'bomFormat': 'CycloneDX',
      'components': [
        {
          'name': 'outer',
          'version': '1.0',
          'components': [
            {'name': 'inner', 'version': '2.0'},
          ],
        },
        {'name': 'last'},
      ],
    })!;
    expect(
      [for (final p in parts) '${p.depth} ${p.line}'],
      ['0 outer 1.0', '1 inner 2.0', '0 last'],
    );
  });

  test('a licence is an expression, an id or a name', () {
    final parts = sbomParts({
      'bomFormat': 'CycloneDX',
      'components': [
        {
          'name': 'a',
          'version': '1',
          'licenses': [
            {'expression': 'MIT OR Apache-2.0'},
            {
              'license': {'id': 'Zlib'},
            },
            {
              'license': {'name': 'Own'},
            },
            {'license': 5},
          ],
        },
      ],
    })!;
    expect(parts.single.line, 'a 1 (MIT OR Apache-2.0, Zlib, Own)');
  });

  test('another format gives null, no parts give an empty list', () {
    expect(sbomParts({'spdxVersion': 'SPDX-2.3'}), isNull);
    expect(sbomParts('text'), isNull);
    expect(sbomParts({'bomFormat': 'CycloneDX'}), isEmpty);
  });
}
