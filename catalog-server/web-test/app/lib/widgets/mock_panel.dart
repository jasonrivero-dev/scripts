import 'package:material_ui/material_ui.dart';

import '../mock_content.dart';

class MockPanel extends StatelessWidget {
  const MockPanel({
    super.key,
    required this.bundle,
    required this.version,
    required this.components,
  });

  final String bundle;
  final String version;
  final List<dynamic> components;

  @override
  Widget build(BuildContext context) {
    final content = mockContent(bundle, version, components);
    return ExpansionTile(
      dense: true,
      title: const Text('$mockLabel SBOM and release notes'),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final e in content.sbom)
          Text('${e.name} ${e.version} (${e.license})'),
        const SizedBox(height: 8),
        Text(content.releaseNotes),
      ],
    );
  }
}
