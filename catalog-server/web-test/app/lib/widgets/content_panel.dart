import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api_client.dart';
import '../bundle_content.dart';
import '../diagnostics/recorder.dart';
import '../error_display.dart';
import '../models.dart';

const contentTitle = 'SBOM and release notes';
const noNoteText = 'No release notes.';
const noSbomText = 'No SBOM.';
const notInCatalogText = 'This version is not in the catalog.';
const unknownSbomText = 'The SBOM is not a CycloneDX document.';
const sbomRowHeight = 20.0;
const sbomListHeight = 300.0;
const sbomIndent = 16.0;

/// Asks the API for the content of one bundle version when it is opened. A new [reply] starts it again.
class ContentPanel extends StatefulWidget {
  ContentPanel({
    required this.client,
    required this.endpoint,
    required Object? reply,
    required this.bundle,
    required this.version,
  }) : super(key: ValueKey((reply, bundle, version)));

  final ApiClient client;
  final EndpointInfo? endpoint;
  final String bundle;
  final String version;

  @override
  State<ContentPanel> createState() => _ContentPanelState();
}

class _ContentPanelState extends State<ContentPanel>
    with AutomaticKeepAliveClientMixin {
  bool _busy = false;
  ApiFailure? _failure;
  Widget? _content;

  @override
  bool get wantKeepAlive => _busy || _content != null || _failure != null;

  Future<void> _load() async {
    final watch = Stopwatch()..start();
    setState(() {
      _busy = true;
      _failure = null;
    });
    updateKeepAlive();
    final result = await widget.client.post(
      batchPath,
      jsonEncode({
        'pairs': [
          {'bundle': widget.bundle, 'version': widget.version},
        ],
        'include': [releaseNotesField, sbomField],
      }),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      switch (result) {
        case ApiFailure():
          _failure = result;
        case ApiOk():
          _content = _read(result.body);
          if (_content == null) {
            _failure = ApiFailure(
              ApiFailureKind.unexpectedReply,
              status: result.status,
            );
          }
      }
    });
    widget.client.recorder.recordAfterFrame(
      routeLabel('POST', batchPath),
      result,
      watch,
    );
  }

  Widget? _read(String body) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (json is! Map || json['found'] is! List) return null;
    final found = json['found'] as List;
    if (found.isEmpty) return const Text(notInCatalogText);
    final record = found.first;
    if (record is! Map ||
        !record.containsKey(releaseNotesField) ||
        !record.containsKey(sbomField)) {
      return null;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Note(note: record[releaseNotesField]),
        const SizedBox(height: 12),
        _Sbom(sbom: record[sbomField]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final failure = _failure;
    return ExpansionTile(
      dense: true,
      title: const Text(contentTitle),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.all(12),
      onExpansionChanged: (open) {
        if (open && !_busy && _content == null) _load();
      },
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (failure != null)
          ErrorDisplay(failure: failure, endpoint: widget.endpoint),
        ?_content,
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.note});

  final Object? note;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    if (note is! Map) return const Text(noNoteText);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Release notes, author: ${note['author'] ?? 'none'}, '
          'added: ${note['date_added'] ?? 'none'}',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        SelectableText('${note['text']}', key: const Key('release-note-text')),
      ],
    );
  }
}

class _Sbom extends StatelessWidget {
  _Sbom({required this.sbom}) : parts = sbomParts(sbom);

  final Object? sbom;
  final List<SbomPart>? parts;

  @override
  Widget build(BuildContext context) {
    final parts = this.parts;
    if (sbom == null) return const Text(noSbomText);
    if (parts == null) return const Text(unknownSbomText);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SBOM, ${parts.length} parts',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: (parts.length * sbomRowHeight).clamp(0, sbomListHeight),
          child: ListView.builder(
            key: const Key('sbom-parts'),
            primary: false,
            itemExtent: sbomRowHeight,
            itemCount: parts.length,
            itemBuilder: (context, i) => Padding(
              padding: EdgeInsets.only(left: parts[i].depth * sbomIndent),
              child: Text(
                parts[i].line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
