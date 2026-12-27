import 'dart:io';

/// Dio, package:http, images and streaming caches can outlive a route change.
/// Close the real pools (including CONNECT and in-flight requests), not the
/// reusable adapter that owns them. Android pins new sockets and DNS natively.
class VpnRoute {
  static bool blocked = Platform.isAndroid;
  static int _generation = 0;
  static int get generation => _generation;
  static final _pools = <WeakReference<HttpClient>>[];

  static void close() {
    blocked = true;
    _generation++;
    for (final pool in _pools) {
      pool.target?.close(force: true);
    }
    _pools.clear();
  }

  static void requireOpen() {
    if (blocked) throw const SocketException('VPN unavailable');
  }
}

class VpnHttpClient implements HttpClient {
  VpnHttpClient(this._create) {
    _client = _newPool();
  }

  final HttpClient Function() _create;
  late HttpClient _client;
  int _generation = VpnRoute._generation;
  bool _closed = false;
  final _options = <String, void Function(HttpClient)>{};

  HttpClient _newPool() {
    final client = _create();
    VpnRoute._pools.removeWhere((ref) => ref.target == null);
    VpnRoute._pools.add(WeakReference(client));
    return client;
  }

  HttpClient get _pool {
    if (_closed) throw StateError('HttpClient closed');
    VpnRoute.requireOpen();
    if (_generation != VpnRoute._generation) {
      final previous = _client;
      _client = _newPool()
        ..idleTimeout = previous.idleTimeout
        ..connectionTimeout = previous.connectionTimeout
        ..maxConnectionsPerHost = previous.maxConnectionsPerHost
        ..autoUncompress = previous.autoUncompress
        ..userAgent = previous.userAgent;
      for (final apply in _options.values) {
        apply(_client);
      }
      _generation = VpnRoute._generation;
    }
    return _client;
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    _client.close(force: force);
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _pool.openUrl(method, url);
  @override
  Future<HttpClientRequest> open(String method, String host, int port, String path) async =>
      _pool.open(method, host, port, path);
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<HttpClientRequest> get(String host, int port, String path) => open('GET', host, port, path);
  @override
  Future<HttpClientRequest> head(String host, int port, String path) => open('HEAD', host, port, path);
  @override
  Future<HttpClientRequest> post(String host, int port, String path) => open('POST', host, port, path);
  @override
  Future<HttpClientRequest> put(String host, int port, String path) => open('PUT', host, port, path);
  @override
  Future<HttpClientRequest> patch(String host, int port, String path) => open('PATCH', host, port, path);
  @override
  Future<HttpClientRequest> delete(String host, int port, String path) => open('DELETE', host, port, path);

  @override
  Duration get idleTimeout => _client.idleTimeout;
  @override
  set idleTimeout(Duration value) => _client.idleTimeout = value;
  @override
  Duration? get connectionTimeout => _client.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _client.connectionTimeout = value;
  @override
  int? get maxConnectionsPerHost => _client.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) => _client.maxConnectionsPerHost = value;
  @override
  bool get autoUncompress => _client.autoUncompress;
  @override
  set autoUncompress(bool value) => _client.autoUncompress = value;
  @override
  String? get userAgent => _client.userAgent;
  @override
  set userAgent(String? value) => _client.userAgent = value;

  void _set(String key, void Function(HttpClient) apply) {
    _options[key] = apply;
    apply(_client);
  }

  @override
  set authenticate(Future<bool> Function(Uri, String, String?)? f) => _set('auth', (c) => c.authenticate = f);
  @override
  set authenticateProxy(Future<bool> Function(String, int, String, String?)? f) =>
      _set('proxyAuth', (c) => c.authenticateProxy = f);
  @override
  set connectionFactory(Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f) =>
      _set('factory', (c) => c.connectionFactory = f);
  @override
  set findProxy(String Function(Uri)? f) => _set('proxy', (c) => c.findProxy = f);
  @override
  set badCertificateCallback(bool Function(X509Certificate, String, int)? f) =>
      _set('certificate', (c) => c.badCertificateCallback = f);
  @override
  set keyLog(Function(String)? f) => _set('keyLog', (c) => c.keyLog = f);
  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) =>
      _client.addCredentials(url, realm, credentials);
  @override
  void addProxyCredentials(String host, int port, String realm, HttpClientCredentials credentials) =>
      _client.addProxyCredentials(host, port, realm, credentials);
}
