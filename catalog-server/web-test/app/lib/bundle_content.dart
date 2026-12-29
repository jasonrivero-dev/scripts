const releaseNotesField = 'release_notes';
const sbomField = 'sbom';

class SbomPart {
  const SbomPart(this.depth, this.name, this.version, this.licenses);

  final int depth;
  final String name;
  final String version;
  final List<String> licenses;

  String get line =>
      '$name $version${licenses.isEmpty ? '' : ' (${licenses.join(', ')})'}'
          .trim();
}

/// The parts of a CycloneDX document, a part inside another one follows it with a higher depth; null for another format.
List<SbomPart>? sbomParts(Object? sbom) {
  if (sbom is! Map || sbom['bomFormat'] != 'CycloneDX') return null;
  final parts = <SbomPart>[];
  void add(Object? components, int depth) {
    if (components is! List) return;
    for (final c in components) {
      if (c is! Map) continue;
      parts.add(
        SbomPart(
          depth,
          '${c['name'] ?? ''}',
          '${c['version'] ?? ''}',
          _licenses(c['licenses']),
        ),
      );
      add(c['components'], depth + 1);
    }
  }

  add(sbom['components'], 0);
  return parts;
}

List<String> _licenses(Object? licenses) {
  if (licenses is! List) return const [];
  return [
    for (final l in licenses)
      if (l is Map)
        if (l['expression'] is String)
          l['expression'] as String
        else if (l['license'] case final Map<dynamic, dynamic> license)
          '${license['id'] ?? license['name'] ?? ''}',
  ].where((name) => name.isNotEmpty).toList();
}
