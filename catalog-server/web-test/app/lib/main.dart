import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'api_client.dart';
import 'error_display.dart';
import 'diagnostics/panel.dart';
import 'models.dart';
import 'screens/api_page.dart';
import 'screens/bundle_batch.dart';
import 'screens/bundle_list.dart';
import 'screens/robot_search.dart';
import 'screens/robots.dart';
import 'widgets/about_line.dart';
import 'widgets/help_tab_bar.dart';

const screens = [
  HelpTab(
    'Bundle batch',
    'Check bundle versions you already know.\n'
        'Type one bundle:version per line, for example novarc-bundle-3rd:1.1.0.\n'
        'Shows which ones the catalog has, with their components, SBOM and release notes.',
  ),
  HelpTab(
    'Bundle list',
    'Browse the bundle versions of the catalog.\n'
        'Filter by bundle (full name, for example novarc-bundle-3rd), released, and stage (unstable, staging or prod).\n'
        'Leave everything empty to list them all.',
  ),
  HelpTab(
    'Robots',
    'See what is installed on robots you already know.\n'
        'Type one robot_id or bucket:robot_id per line, for example NovAI-1113.\n'
        'Shows the bundles, components and other packages of each robot\'s last readable report.',
  ),
  HelpTab(
    'Robot search',
    'Find the robots that have a bundle.\n'
        'Type the bundle (full name, for example novarc-bundle-3rd); it is required.\n'
        'Narrow it by version, stage, buckets or robots.',
  ),
];

const diagnosticsMaxHeight = 240.0;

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
    routes: {apiPageRoute: (context) => ApiPage(client: client)},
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
            actions: [
              TextButton(
                key: const Key('api-link'),
                onPressed: () => Navigator.pushNamed(context, apiPageRoute),
                child: const Text('API'),
              ),
              const SizedBox(width: 8),
            ],
            bottom: const HelpTabBar(tabs: screens),
          ),
          body: Column(
            children: [
              EndpointBanner(result: result, info: info),
              Expanded(
                child: TabBarView(
                  children: [
                    BundleBatchScreen(client: widget.client, endpoint: info),
                    BundleListScreen(client: widget.client, endpoint: info),
                    RobotsScreen(client: widget.client, endpoint: info),
                    RobotSearchScreen(client: widget.client, endpoint: info),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxHeight: diagnosticsMaxHeight,
                ),
                child: SingleChildScrollView(
                  child: DiagnosticsPanel(recorder: widget.client.recorder),
                ),
              ),
              AboutLine(info: info),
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
      color: endpoint != null && !endpoint.local
          ? Colors.orange.shade200
          : Colors.green.shade100,
      child: Text(text),
    );
  }
}
