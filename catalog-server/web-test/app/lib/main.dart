import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'api_client.dart';
import 'error_display.dart';
import 'models.dart';
import 'notes_field.dart';
import 'screens/bundle_batch.dart';
import 'screens/bundle_list.dart';

const screens = [
  ('bundle-batch', 'Bundle batch'),
  ('bundle-list', 'Bundle list'),
  ('robots', 'Robots'),
];
const placeholderText = 'This screen is added in a later step.';

void main() {
  runApp(WebTestApp(client: ApiClient(http.Client(), Uri.base)));
}

class WebTestApp extends StatelessWidget {
  const WebTestApp({super.key, required this.client});

  final ApiClient client;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Catalog API web test',
    theme: ThemeData(colorSchemeSeed: Colors.indigo),
    home: Shell(client: client),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key, required this.client});

  final ApiClient client;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late final Future<ApiResult> _endpoint = widget.client.getEndpoint();

  @override
  Widget build(BuildContext context) => FutureBuilder<ApiResult>(
    future: _endpoint,
    builder: (context, snapshot) {
      final result = snapshot.data;
      final info = result is ApiOk ? EndpointInfo.tryParse(result.body) : null;
      return DefaultTabController(
        length: screens.length,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Catalog API web test'),
            bottom: TabBar(tabs: [for (final s in screens) Tab(text: s.$2)]),
          ),
          body: Column(
            children: [
              EndpointBanner(result: result, info: info),
              Expanded(
                child: TabBarView(
                  children: [
                    for (final s in screens)
                      if (s.$1 == batchScreen)
                        BundleBatchScreen(client: widget.client, endpoint: info)
                      else if (s.$1 == listScreen)
                        BundleListScreen(client: widget.client, endpoint: info)
                      else
                        ScreenStub(
                          client: widget.client,
                          screen: s.$1,
                          endpoint: info,
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class EndpointBanner extends StatelessWidget {
  const EndpointBanner({super.key, required this.result, required this.info});

  final ApiResult? result;
  final EndpointInfo? info;

  @override
  Widget build(BuildContext context) {
    final current = result;
    if (current is ApiFailure) return ErrorDisplay(failure: current);
    final endpoint = info;
    final text = endpoint == null
        ? 'Endpoint: loading'
        : 'Endpoint: ${endpoint.name} (${endpoint.address})';
    return Container(
      key: const Key('banner'),
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      color: endpoint != null && endpoint.remote
          ? Colors.orange.shade200
          : Colors.green.shade100,
      child: Text(text),
    );
  }
}

class ScreenStub extends StatelessWidget {
  const ScreenStub({
    super.key,
    required this.client,
    required this.screen,
    this.endpoint,
  });

  final ApiClient client;
  final String screen;
  final EndpointInfo? endpoint;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(placeholderText),
      const SizedBox(height: 16),
      NotesField(client: client, screen: screen, endpoint: endpoint),
    ],
  );
}
