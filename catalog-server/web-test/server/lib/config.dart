const loopbackHosts = {'127.0.0.1', 'localhost'};

const msgAddressEmpty = 'endpoint address is empty';
const msgAddressNoHost = 'endpoint address has no host';
const msgAddressScheme = 'endpoint address must be https';
const msgAddressUserInfo =
    'endpoint address must not hold a user name or password';
const msgAddressPath = 'endpoint address must have no path other than /';
const msgAddressQuery = 'endpoint address must have no query or fragment';
const msgBindHost = 'bind host must be 127.0.0.1 or localhost';
const msgPageHosts =
    'page hosts must be names separated by commas (letters, digits, dots and dashes)';
const msgBindFormat = 'bind must be host:port with a port from 1 to 65535';

const _maxPort = 65535;
const _pageHostsOption = 'page-hosts';
const _outsideBindHost = '0.0.0.0';
final _pageHost = RegExp(r'^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$');

class ConfigError implements Exception {
  ConfigError(this.message);
  final String message;

  @override
  String toString() => message;
}

class Bind {
  Bind(this.host, this.port);
  final String host;
  final int port;
}

Uri validateEndpointAddress(String raw) {
  if (raw.trim().isEmpty) throw ConfigError(msgAddressEmpty);
  final Uri uri;
  try {
    uri = Uri.parse(raw);
  } on FormatException {
    throw ConfigError(msgAddressScheme);
  }
  if (uri.host.isEmpty) throw ConfigError(msgAddressNoHost);
  if (uri.scheme != 'https') throw ConfigError(msgAddressScheme);
  if (uri.userInfo.isNotEmpty) throw ConfigError(msgAddressUserInfo);
  if (uri.path.isNotEmpty && uri.path != '/') throw ConfigError(msgAddressPath);
  if (uri.hasQuery || uri.hasFragment) throw ConfigError(msgAddressQuery);
  return uri;
}

Set<String> parsePageHosts(String raw) {
  final names = raw.split(',').map((n) => n.trim().toLowerCase()).toSet();
  if (!names.every(_pageHost.hasMatch)) throw ConfigError(msgPageHosts);
  return names;
}

Bind parseBind(String raw, {bool outside = false}) {
  final colon = raw.lastIndexOf(':');
  if (colon <= 0) throw ConfigError(msgBindFormat);
  final host = raw.substring(0, colon);
  final port = int.tryParse(raw.substring(colon + 1));
  if (port == null || port < 1 || port > _maxPort)
    throw ConfigError(msgBindFormat);
  if (!loopbackHosts.contains(host) && !(outside && host == _outsideBindHost))
    throw ConfigError(msgBindHost);
  return Bind(host, port);
}

class Config {
  Config._({
    required this.bind,
    required this.pageHosts,
    required this.endpointName,
    required this.apiUrl,
    required this.tokenFile,
    required this.notesFile,
    required this.webRoot,
    required this.noteMaxChars,
    required this.noteBodyMaxBytes,
    required this.proxyBodyMaxBytes,
    required this.proxySearchBodyMaxBytes,
    required this.apiTimeoutSeconds,
  });

  final Bind bind;

  /// Names the page is opened under from other machines; empty: this machine only.
  final Set<String> pageHosts;
  final String endpointName;
  final Uri apiUrl;
  final String tokenFile;
  final String notesFile;
  final String webRoot;
  final int noteMaxChars;
  final int noteBodyMaxBytes;
  final int proxyBodyMaxBytes;
  final int proxySearchBodyMaxBytes;
  final int apiTimeoutSeconds;

  static const _options = [
    'bind',
    'endpoint-name',
    'api-url',
    'token-file',
    'notes-file',
    'web-root',
    'note-max-chars',
    'note-body-max-bytes',
    'proxy-body-max-bytes',
    'proxy-search-body-max-bytes',
    'api-timeout-seconds',
  ];

  static Config fromArgs(List<String> args) {
    final values = <String, String>{};
    var i = 0;
    while (i < args.length) {
      final arg = args[i];
      final option = arg.startsWith('--') ? arg.substring(2) : '';
      if (!_options.contains(option) && option != _pageHostsOption) {
        throw ConfigError('unknown option: $arg');
      }
      if (i + 1 >= args.length) throw ConfigError('missing value for $arg');
      values[option] = args[i + 1];
      i += 2;
    }
    for (final option in _options) {
      if (!values.containsKey(option))
        throw ConfigError('missing option: --$option');
    }
    final name = values['endpoint-name']!;
    if (name.isEmpty) throw ConfigError('endpoint name is empty');
    final pageHosts =
        values.containsKey(_pageHostsOption)
            ? parsePageHosts(values[_pageHostsOption]!)
            : const <String>{};
    return Config._(
      bind: parseBind(values['bind']!, outside: pageHosts.isNotEmpty),
      pageHosts: pageHosts,
      endpointName: name,
      apiUrl: validateEndpointAddress(values['api-url']!),
      tokenFile: _nonEmpty(values, 'token-file'),
      notesFile: _nonEmpty(values, 'notes-file'),
      webRoot: _nonEmpty(values, 'web-root'),
      noteMaxChars: _positive(values, 'note-max-chars'),
      noteBodyMaxBytes: _positive(values, 'note-body-max-bytes'),
      proxyBodyMaxBytes: _positive(values, 'proxy-body-max-bytes'),
      proxySearchBodyMaxBytes: _positive(values, 'proxy-search-body-max-bytes'),
      apiTimeoutSeconds: _positive(values, 'api-timeout-seconds'),
    );
  }

  static String _nonEmpty(Map<String, String> values, String option) {
    final value = values[option]!;
    if (value.isEmpty) throw ConfigError('empty value for --$option');
    return value;
  }

  static int _positive(Map<String, String> values, String option) {
    final value = int.tryParse(values[option]!);
    if (value == null || value < 1)
      throw ConfigError('--$option must be a whole number of 1 or more');
    return value;
  }
}
