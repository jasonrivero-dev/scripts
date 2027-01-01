import 'package:material_ui/material_ui.dart';

import '../api_client.dart';
import '../api_description.dart';
import '../download.dart';
import '../error_display.dart';
import '../models.dart';

const apiPageRoute = '/api';
const apiPageMaxWidth = 1100.0;
const successStatus = '200';
const _mono = TextStyle(fontFamily: 'monospace', fontSize: 13);

class ApiPage extends StatefulWidget {
  const ApiPage({
    super.key,
    required this.client,
    this.download = downloadFile,
  });

  final ApiClient client;
  final void Function(String path) download;

  @override
  State<ApiPage> createState() => _ApiPageState();
}

class _ApiPageState extends State<ApiPage> {
  late final Future<ApiResult> _file = widget.client.get(descriptionPath);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Catalog API: endpoints')),
    body: FutureBuilder<ApiResult>(
      future: _file,
      builder: (context, snapshot) {
        final result = snapshot.data;
        if (result == null) return const SizedBox.shrink();
        if (result is ApiFailure) return ErrorDisplay(failure: result);
        final api = ApiDescription.tryParse((result as ApiOk).body);
        if (api == null) {
          return const ErrorDisplay(
            failure: ApiFailure(ApiFailureKind.unexpectedReply),
          );
        }
        return SelectionArea(child: _content(context, api));
      },
    ),
  );

  Widget _content(BuildContext context, ApiDescription api) =>
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: apiPageMaxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  api.title,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(api.text),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  key: const Key('api-download'),
                  onPressed: () => widget.download(descriptionPath),
                  child: const Text('Download for Postman (OpenAPI)'),
                ),
                const SizedBox(height: 12),
                for (final endpoint in api.endpoints) _Endpoint(endpoint),
              ],
            ),
          ),
        ),
      );
}

class _Endpoint extends StatelessWidget {
  const _Endpoint(this.endpoint);

  final ApiEndpoint endpoint;

  @override
  Widget build(BuildContext context) {
    final errors = endpoint.replies.where((r) => r.status != successStatus);
    final ok = endpoint.replies.where((r) => r.status == successStatus);
    final theme = Theme.of(context).textTheme;
    return Card(
      key: Key('api-${endpoint.method}-${endpoint.path}'),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${endpoint.method} ${endpoint.path}',
              style: theme.titleMedium?.copyWith(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 4),
            Text(endpoint.summary, style: theme.titleSmall),
            Text(endpoint.text),
            Text('Try it in the tab ${endpoint.tab}.'),
            _heading(context, 'Parameters'),
            _table(
              context,
              const ['Name', 'Required', 'Type', 'What it is'],
              [
                for (final p in endpoint.params)
                  [p.name, p.required ? 'yes' : 'no', p.type, p.text],
              ],
            ),
            _heading(context, 'Errors'),
            _table(
              context,
              const ['Status', 'When'],
              [
                for (final e in errors) [e.status, e.text],
              ],
            ),
            _example('Example request', endpoint.exampleRequest),
            for (final reply in ok)
              _example('Example reply', prettyJson(reply.example)),
          ],
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge),
  );

  Widget _table(
    BuildContext context,
    List<String> head,
    List<List<String>> rows,
  ) => Table(
    defaultColumnWidth: const IntrinsicColumnWidth(),
    columnWidths: {head.length - 1: const FlexColumnWidth()},
    border: TableBorder(
      horizontalInside: BorderSide(color: Theme.of(context).dividerColor),
    ),
    children: [
      for (final (i, row) in [head, ...rows].indexed)
        TableRow(
          children: [
            for (final (column, cell) in row.indexed)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 4, 16, 4),
                child: Text(
                  cell,
                  style: i == 0
                      ? const TextStyle(fontWeight: FontWeight.bold)
                      : column == 0
                      ? _mono
                      : null,
                ),
              ),
          ],
        ),
    ],
  );

  Widget _example(String title, String text) => ExpansionTile(
    title: Text(title),
    tilePadding: EdgeInsets.zero,
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    children: [Text(text, style: _mono)],
  );
}
