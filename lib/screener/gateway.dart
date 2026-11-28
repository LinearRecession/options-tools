import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;

import 'config.dart';
import 'data/binance_client.dart';
import 'data/deribit_provider.dart';
import 'data/http_transport.dart';
import 'data/polymarket_client.dart';
import 'providers.dart';
import 'scanner.dart';

@JS()
external set scanPolymarketDart(JSFunction value);

@JS('Error')
external JSObject _newJsError(JSString message);

class _ScannerContextKey {
  final String proxyBaseUrl;
  final int maxConcurrentHttpCalls;
  final int requestTimeoutSeconds;
  final int maxRetries;

  const _ScannerContextKey({
    required this.proxyBaseUrl,
    required this.maxConcurrentHttpCalls,
    required this.requestTimeoutSeconds,
    required this.maxRetries,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _ScannerContextKey &&
          proxyBaseUrl == other.proxyBaseUrl &&
          maxConcurrentHttpCalls == other.maxConcurrentHttpCalls &&
          requestTimeoutSeconds == other.requestTimeoutSeconds &&
          maxRetries == other.maxRetries;

  @override
  int get hashCode => Object.hash(
        proxyBaseUrl,
        maxConcurrentHttpCalls,
        requestTimeoutSeconds,
        maxRetries,
      );
}

class _ScannerContext {
  final _ScannerContextKey key;
  final HttpTransport transport;
  final DeribitProvider deribitProvider;
  final PolymarketScanner scanner;

  const _ScannerContext({
    required this.key,
    required this.transport,
    required this.deribitProvider,
    required this.scanner,
  });

  void dispose() {
    transport.close();
    deribitProvider.close();
  }
}

_ScannerContext? _cachedContext;
int _latestRequestGeneration = 0;

/// Normalizes and validates an optional Cloudflare Worker proxy base URL.
///
/// Returns an empty string when omitted or blank so clients fall back to their
/// direct public API endpoints.
String normalizeProxyBaseUrl(String? raw) {
  if (raw == null) return '';
  var trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  while (trimmed.endsWith('/')) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw ArgumentError.value(
      raw,
      'proxyBaseUrl',
      'must be a valid http:// or https:// URL',
    );
  }
  return trimmed;
}

/// Rewrites public upstream API requests to the 7 strictly allowlisted routes
/// exposed by `worker/screener.js` when a Cloudflare Worker proxy is configured.
class _WorkerProxyHttpClient extends http.BaseClient {
  final http.Client _inner;
  final String _proxyBaseUrl;

  _WorkerProxyHttpClient(this._proxyBaseUrl, {http.Client? inner})
      : _inner = inner ?? http.Client();

  Uri _rewriteUri(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path;
    String? mappedPath;
    if (host == 'gamma-api.polymarket.com' && path == '/markets') {
      mappedPath = '/polymarket/markets';
    } else if (host == 'clob.polymarket.com' && path == '/book') {
      mappedPath = '/polymarket/book';
    } else if (host == 'clob.polymarket.com' && path == '/fee-rate') {
      mappedPath = '/polymarket/fees';
    } else if (host == 'data-api.binance.vision' && path == '/api/v3/klines') {
      mappedPath = '/binance/klines';
    } else if (host == 'data-api.binance.vision' &&
        path == '/api/v3/ticker/price') {
      mappedPath = '/binance/spot';
    } else if (host == 'www.deribit.com' &&
        path == '/api/v2/public/get_book_summary_by_currency') {
      mappedPath = '/deribit/options';
    } else if (host == 'www.deribit.com' &&
        path == '/api/v2/public/get_instruments') {
      mappedPath = '/deribit/instruments';
    }
    if (mappedPath == null) {
      throw UnsupportedError('Route not allowlisted for screener proxy: $uri');
    }
    final query = uri.hasQuery ? '?${uri.query}' : '';
    return Uri.parse('$_proxyBaseUrl$mappedPath$query');
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final rewritten = http.Request(request.method, _rewriteUri(request.url));
    rewritten.headers.addAll(request.headers);
    return _inner.send(rewritten);
  }

  @override
  void close() {
    _inner.close();
  }
}

_ScannerContext _getOrCreateScannerContext({
  required String proxyBaseUrl,
  required ScanConfig config,
}) {
  final key = _ScannerContextKey(
    proxyBaseUrl: proxyBaseUrl,
    maxConcurrentHttpCalls: config.maxConcurrentHttpCalls,
    requestTimeoutSeconds: config.requestTimeout.inSeconds,
    maxRetries: config.maxRetries,
  );

  final existing = _cachedContext;
  if (existing != null && existing.key == key) {
    return existing;
  }

  existing?.dispose();

  const clock = SystemClock();
  final useProxy = proxyBaseUrl.isNotEmpty;
  final httpClient =
      useProxy ? _WorkerProxyHttpClient(proxyBaseUrl) : http.Client();
  final transport = HttpTransport(
    client: httpClient,
    clock: clock,
    timeout: config.requestTimeout,
    maxRetries: config.maxRetries,
    maxConcurrentRequests: config.maxConcurrentHttpCalls,
  );

  final polymarketClient = PolymarketClient(
    transport: transport,
    clock: clock,
  );

  final deribitProvider = DeribitProvider(
    httpGet: (uri) => transport.getString(uri),
    clock: clock,
    requestTimeout: config.requestTimeout,
  );

  final binanceClient = BinanceClient(
    transport: transport,
    clock: clock,
  );

  final scanner = PolymarketScanner(
    polymarketProvider: polymarketClient,
    deribitProvider: deribitProvider,
    resolutionPriceProvider: binanceClient,
    clock: clock,
  );

  final created = _ScannerContext(
    key: key,
    transport: transport,
    deribitProvider: deribitProvider,
    scanner: scanner,
  );
  _cachedContext = created;
  return created;
}

/// Executes a read-only Polymarket x Deribit screening scan from a JSON-encoded
/// configuration object and returns the JSON-encoded [ScanResult] enriched with
/// request generation metadata (`scanId`, `requestGeneration`, `superseded`) so
/// the browser UI can discard obsolete responses cleanly.
Future<String> scanPolymarket(String configJson) async {
  final trimmed = configJson.trim();
  final Map<String, Object?> jsonMap;
  if (trimmed.isEmpty) {
    jsonMap = const <String, Object?>{};
  } else {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw ArgumentError.value(
        configJson,
        'configJson',
        'must decode to a JSON object',
      );
    }
    jsonMap = Map<String, Object?>.from(decoded);
  }

  final rawProxy = jsonMap['proxyBaseUrl'];
  if (rawProxy != null && rawProxy is! String) {
    throw ArgumentError.value(rawProxy, 'proxyBaseUrl', 'must be a String');
  }
  final proxyBaseUrl = normalizeProxyBaseUrl(rawProxy as String?);

  final rawForceRefresh = jsonMap['forceRefreshMarkets'];
  if (rawForceRefresh != null && rawForceRefresh is! bool) {
    throw ArgumentError.value(
      rawForceRefresh,
      'forceRefreshMarkets',
      'must be a bool',
    );
  }
  final forceRefreshMarkets = (rawForceRefresh as bool?) ?? false;

  final Object? requestedScanId = jsonMap['scanId'];
  final config = ScanConfig.fromJson(jsonMap);

  final requestGeneration = ++_latestRequestGeneration;
  final context = _getOrCreateScannerContext(
    proxyBaseUrl: proxyBaseUrl,
    config: config,
  );

  final result = await context.scanner.scan(
    config,
    forceRefreshMarkets: forceRefreshMarkets,
  );

  final payload = <String, Object?>{
    ...result.toJson(),
    'scanId': requestedScanId ?? requestGeneration,
    'requestGeneration': requestGeneration,
    'superseded': requestGeneration != _latestRequestGeneration,
  };
  return jsonEncode(payload);
}

JSPromise<JSString> _toJsPromise(Future<String> future) {
  return JSPromise<JSString>(
    (JSFunction resolve, JSFunction reject) {
      future.then(
        (value) {
          resolve.callAsFunction(null, value.toJS);
        },
        onError: (Object error, StackTrace stackTrace) {
          String msg = error.toString();
          if (error is JsonUnsupportedObjectError && error.cause != null) {
            msg = '$msg (cause: ${error.cause})';
          }
          reject.callAsFunction(null, _newJsError(msg.toJS));
        },
      );
    }.toJS,
  );
}

/// Registers the Polymarket screener JS interop gateway on the global scope.
void setupPolymarketJsInterop() {
  scanPolymarketDart = (JSString configJson) {
    return _toJsPromise(scanPolymarket(configJson.toDart));
  }.toJS;
}
