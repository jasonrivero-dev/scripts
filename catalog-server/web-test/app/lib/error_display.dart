import 'package:material_ui/material_ui.dart';

import 'models.dart';

String describeFailure(ApiFailure failure, EndpointInfo? endpoint) {
  final name = endpoint?.name ?? 'unknown';
  final remote = endpoint?.remote ?? false;
  switch (failure.kind) {
    case ApiFailureKind.apiError:
      return 'HTTP ${failure.status} ${failure.code}: ${failure.message}';
    case ApiFailureKind.tokenRefused:
      return remote
          ? 'Endpoint $name: the token was refused; renew the file named for $name in web-test.conf.'
          : 'Endpoint $name: the token was refused; run api-token.sh.';
    case ApiFailureKind.apiUnreachable:
      return remote
          ? 'Endpoint $name: the API server cannot be reached; check the address in web-test.conf and the network.'
          : 'Endpoint $name: the API server cannot be reached; check it with cat-ctl.sh status all.';
    case ApiFailureKind.serverUnreachable:
      return 'The web test server cannot be reached; check that it is still running.';
    case ApiFailureKind.unexpectedReply:
      return 'HTTP ${failure.status}: The reply was not the expected JSON.';
  }
}

class ErrorDisplay extends StatelessWidget {
  const ErrorDisplay({super.key, required this.failure, this.endpoint});

  final ApiFailure failure;
  final EndpointInfo? endpoint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('error'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      color: scheme.errorContainer,
      child: SelectableText(
        describeFailure(failure, endpoint),
        style: TextStyle(color: scheme.onErrorContainer),
      ),
    );
  }
}
