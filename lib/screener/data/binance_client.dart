import 'dart:collection';
import 'dart:math' as math;

import '../models.dart';
import '../providers.dart';
import 'http_transport.dart';

/// Exception thrown by [BinanceClient] on malformed, out-of-order, or
/// conflicting Binance API payloads.
class BinanceClientException implements Exception {
  final String message;
  final Uri? uri;
  final Object? cause;

  const BinanceClientException(
    this.message, {
    this.uri,
    this.cause,
  });

  @override
  String toString() {
    final uriPart = uri != null ? ' for $uri' : '';
    final causePart = cause != null ? ': $cause' : '';
    return 'BinanceClientException$uriPart: $message$causePart';
  }
}

/// Closed millisecond interval `[startMs, endMs]` aligned to 1-minute open times.
class _MinuteRange {
  final int startMs;
  final int endMs;

  const _MinuteRange(this.startMs, this.endMs);
}

class _AssetCandleCache {
  final SplayTreeMap<int, PriceCandle> candlesByOpenMs =
      SplayTreeMap<int, PriceCandle>();
  final List<_MinuteRange> coveredRanges = <_MinuteRange>[];

  /// Computes uncovered minute-aligned sub-ranges of `[startMs, endMs]`.
  List<_MinuteRange> missingRanges(int startMs, int endMs) {
    if (startMs > endMs) {
      return const <_MinuteRange>[];
    }
    final missing = <_MinuteRange>[];
    var cursor = startMs;
    for (final covered in coveredRanges) {
      if (covered.endMs < cursor) {
        continue;
      }
      if (covered.startMs > endMs) {
        break;
      }
      if (covered.startMs > cursor) {
        final gapEnd = covered.startMs - BinanceClient.oneMinuteMs;
        if (gapEnd >= cursor) {
          missing.add(_MinuteRange(cursor, gapEnd));
        }
      }
      final nextCursor = covered.endMs + BinanceClient.oneMinuteMs;
      if (nextCursor > cursor) {
        cursor = nextCursor;
      }
      if (cursor > endMs) {
        break;
      }
    }
    if (cursor <= endMs) {
      missing.add(_MinuteRange(cursor, endMs));
    }
    return missing;
  }

  /// Marks `[startMs, endMs]` as covered, coalescing overlapping or adjacent
  /// 1-minute ranges.
  void markCovered(int startMs, int endMs) {
    if (startMs > endMs) {
      return;
    }
    coveredRanges.add(_MinuteRange(startMs, endMs));
    coveredRanges.sort((a, b) => a.startMs.compareTo(b.startMs));

    final merged = <_MinuteRange>[];
    for (final range in coveredRanges) {
      if (merged.isEmpty) {
        merged.add(range);
        continue;
      }
      final prev = merged.last;
      if (range.startMs <= prev.endMs + BinanceClient.oneMinuteMs) {
        merged[merged.length - 1] = _MinuteRange(
          prev.startMs,
          math.max(prev.endMs, range.endMs),
        );
      } else {
        merged.add(range);
      }
    }
    coveredRanges
      ..clear()
      ..addAll(merged);
  }
}

/// Read-only Binance Vision REST client implementing [ResolutionPriceProvider].
///
/// Maintains a shared per-asset in-memory cache of completed 1-minute candles
/// so multiple touch contracts for the same asset reuse cached history and
/// fetch only missing or incremental tail ranges.
class BinanceClient implements ResolutionPriceProvider {
  static const String defaultBaseUrl = 'https://data-api.binance.vision';
  static const int maxKlinesPerRequest = 1000;
  static const int oneMinuteMs = 60000;
  static const int oneMinuteCloseOffsetMs = 59999;

  final HttpTransport _transport;
  final Clock _clock;
  final Uri _baseUri;
  final Map<CryptoAsset, _AssetCandleCache> _candleCaches =
      <CryptoAsset, _AssetCandleCache>{};

  BinanceClient({
    required HttpTransport transport,
    Clock? clock,
    String baseUrl = defaultBaseUrl,
  })  : _transport = transport,
        _clock = clock ?? const SystemClock(),
        _baseUri = Uri.parse(baseUrl) {
    if (baseUrl.trim().isEmpty ||
        !_baseUri.hasScheme ||
        _baseUri.host.isEmpty) {
      throw ArgumentError.value(
        baseUrl,
        'baseUrl',
        'must be a valid absolute HTTP(S) URL',
      );
    }
  }

  String get baseUrl => _baseUri.toString();

  /// Clears cached 1-minute candles for [asset], or for all assets if omitted.
  void clearCache([CryptoAsset? asset]) {
    if (asset == null) {
      _candleCaches.clear();
    } else {
      _candleCaches.remove(asset);
    }
  }

  @override
  Future<double> getSpotPrice(CryptoAsset asset) async {
    final expectedSymbol = asset.binanceSymbol;
    final uri = _buildUri(
      '/api/v3/ticker/price',
      <String, String>{'symbol': expectedSymbol},
    );

    final json = await _transport.getJsonObject(uri);
    final rawSymbol = json['symbol'];
    if (rawSymbol != null) {
      if (rawSymbol is! String ||
          rawSymbol.trim().toUpperCase() != expectedSymbol) {
        throw BinanceClientException(
          'Unexpected symbol "$rawSymbol" (expected "$expectedSymbol")',
          uri: uri,
        );
      }
    }

    final price = _parsePositiveDouble(json['price'], 'price', uri);
    return price;
  }

  @override
  Future<List<PriceCandle>> getCandles(
    CryptoAsset asset,
    DateTime startUtc,
    DateTime endUtc,
  ) async {
    final start = startUtc.toUtc();
    final end = endUtc.toUtc();
    if (end.isBefore(start)) {
      throw ArgumentError(
        'endUtc ($end) must not be before startUtc ($start)',
      );
    }

    final nowUtc = _clock.nowUtc().toUtc();
    final effectiveEndUtc = end.isBefore(nowUtc) ? end : nowUtc;
    final effectiveEndMs = effectiveEndUtc.millisecondsSinceEpoch;
    if (effectiveEndMs < oneMinuteCloseOffsetMs) {
      return const <PriceCandle>[];
    }

    // Latest minute openTime whose 1m candle has closed at or before
    // min(endUtc, nowUtc).
    final requestedStartOpenMs = _ceilToMinuteMs(start.millisecondsSinceEpoch);
    final requestedEndOpenMs =
        ((effectiveEndMs - oneMinuteCloseOffsetMs) ~/ oneMinuteMs) *
            oneMinuteMs;

    if (requestedStartOpenMs > requestedEndOpenMs) {
      return const <PriceCandle>[];
    }

    final cache = _candleCaches.putIfAbsent(asset, _AssetCandleCache.new);
    final missingSegments = cache.missingRanges(
      requestedStartOpenMs,
      requestedEndOpenMs,
    );

    for (final segment in missingSegments) {
      await _fetchSegmentIntoCache(
        asset: asset,
        cache: cache,
        segmentStartMs: segment.startMs,
        segmentEndMs: segment.endMs,
        nowUtc: nowUtc,
      );
    }

    final result = <PriceCandle>[];
    for (final entry in cache.candlesByOpenMs.entries) {
      final openMs = entry.key;
      if (openMs < requestedStartOpenMs) {
        continue;
      }
      if (openMs > requestedEndOpenMs) {
        break;
      }
      final candle = entry.value;
      if (!candle.closeTimeUtc.isAfter(effectiveEndUtc)) {
        result.add(candle);
      }
    }
    return List<PriceCandle>.unmodifiable(result);
  }

  Future<void> _fetchSegmentIntoCache({
    required CryptoAsset asset,
    required _AssetCandleCache cache,
    required int segmentStartMs,
    required int segmentEndMs,
    required DateTime nowUtc,
  }) async {
    var cursorMs = segmentStartMs;
    int? highestCompletedOpenMs;

    while (cursorMs <= segmentEndMs) {
      final uri = _buildUri(
        '/api/v3/klines',
        <String, String>{
          'symbol': asset.binanceSymbol,
          'interval': '1m',
          'startTime': cursorMs.toString(),
          'endTime': segmentEndMs.toString(),
          'limit': maxKlinesPerRequest.toString(),
        },
      );

      final rawList = await _transport.getJsonList(uri);
      if (rawList.isEmpty) {
        break;
      }

      int? prevPageOpenMs;
      PriceCandle? prevPageCandle;

      for (var i = 0; i < rawList.length; i++) {
        final candle = _parseKline(rawList[i], i, uri);
        final openMs = candle.openTimeUtc.millisecondsSinceEpoch;

        if (prevPageOpenMs != null) {
          if (openMs < prevPageOpenMs) {
            throw BinanceClientException(
              'Klines are not chronologically ordered at index $i: '
              '${candle.openTimeUtc} after ${prevPageCandle!.openTimeUtc}',
              uri: uri,
            );
          }
          if (openMs == prevPageOpenMs) {
            if (!_candlesEqual(prevPageCandle!, candle)) {
              throw BinanceClientException(
                'Duplicate conflicting kline at ${candle.openTimeUtc}',
                uri: uri,
              );
            }
            continue;
          }
        }

        prevPageOpenMs = openMs;
        prevPageCandle = candle;

        // Exclude incomplete/in-progress candles whose closeTimeUtc > nowUtc.
        if (candle.closeTimeUtc.isAfter(nowUtc)) {
          continue;
        }

        final existing = cache.candlesByOpenMs[openMs];
        if (existing != null) {
          if (!_candlesEqual(existing, candle)) {
            throw BinanceClientException(
              'Cached kline conflict at ${candle.openTimeUtc}',
              uri: uri,
            );
          }
        } else {
          cache.candlesByOpenMs[openMs] = candle;
        }

        if (highestCompletedOpenMs == null || openMs > highestCompletedOpenMs) {
          highestCompletedOpenMs = openMs;
        }
      }

      if (prevPageOpenMs == null || prevPageOpenMs < cursorMs) {
        throw BinanceClientException(
          'Kline pagination cursor did not advance (cursor=$cursorMs, '
          'lastOpen=$prevPageOpenMs)',
          uri: uri,
        );
      }

      if (rawList.length < maxKlinesPerRequest) {
        break;
      }

      cursorMs = prevPageOpenMs + oneMinuteMs;
    }

    if (highestCompletedOpenMs != null) {
      final coveredEndMs = math.min(segmentEndMs, highestCompletedOpenMs);
      cache.markCovered(segmentStartMs, coveredEndMs);
    }
  }

  PriceCandle _parseKline(Object? rawItem, int index, Uri uri) {
    if (rawItem is! List || rawItem.length < 7) {
      throw BinanceClientException(
        'Malformed kline entry at index $index: expected array with >= 7 elements',
        uri: uri,
      );
    }

    final openTimeMs = _parseEpochMs(rawItem[0], 'openTime', uri);
    final open = _parsePositiveDouble(rawItem[1], 'open', uri);
    final high = _parsePositiveDouble(rawItem[2], 'high', uri);
    final low = _parsePositiveDouble(rawItem[3], 'low', uri);
    final close = _parsePositiveDouble(rawItem[4], 'close', uri);
    final volume = _parseNonNegativeDouble(rawItem[5], 'volume', uri);
    final closeTimeMs = _parseEpochMs(rawItem[6], 'closeTime', uri);

    try {
      return PriceCandle(
        openTimeUtc:
            DateTime.fromMillisecondsSinceEpoch(openTimeMs, isUtc: true),
        closeTimeUtc:
            DateTime.fromMillisecondsSinceEpoch(closeTimeMs, isUtc: true),
        open: open,
        high: high,
        low: low,
        close: close,
        volume: volume,
      );
    } on ArgumentError catch (error) {
      throw BinanceClientException(
        'Invalid OHLCV kline at index $index',
        uri: uri,
        cause: error,
      );
    }
  }

  Uri _buildUri(String endpointPath, Map<String, String> queryParameters) {
    final normalizedBasePath = _baseUri.path.endsWith('/')
        ? _baseUri.path.substring(0, _baseUri.path.length - 1)
        : _baseUri.path;
    final normalizedEndpoint =
        endpointPath.startsWith('/') ? endpointPath : '/$endpointPath';
    return _baseUri.replace(
      path: '$normalizedBasePath$normalizedEndpoint',
      queryParameters: queryParameters,
    );
  }

  static int _ceilToMinuteMs(int epochMs) {
    final remainder = epochMs % oneMinuteMs;
    if (remainder == 0) {
      return epochMs;
    }
    return epochMs + (oneMinuteMs - remainder);
  }

  static int _parseEpochMs(Object? raw, String field, Uri uri) {
    if (raw is int && raw >= 0) {
      return raw;
    }
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null && parsed >= 0) {
        return parsed;
      }
    }
    throw BinanceClientException(
      'Invalid epoch ms for "$field": $raw',
      uri: uri,
    );
  }

  static double _parsePositiveDouble(Object? raw, String field, Uri uri) {
    final parsed = _parseDouble(raw, field, uri);
    if (!parsed.isFinite || parsed <= 0.0) {
      throw BinanceClientException(
        'Expected finite positive value for "$field", got $raw',
        uri: uri,
      );
    }
    return parsed;
  }

  static double _parseNonNegativeDouble(Object? raw, String field, Uri uri) {
    final parsed = _parseDouble(raw, field, uri);
    if (!parsed.isFinite || parsed < 0.0) {
      throw BinanceClientException(
        'Expected finite non-negative value for "$field", got $raw',
        uri: uri,
      );
    }
    return parsed;
  }

  static double _parseDouble(Object? raw, String field, Uri uri) {
    if (raw is num) {
      return raw.toDouble();
    }
    if (raw is String) {
      final parsed = double.tryParse(raw.trim());
      if (parsed != null) {
        return parsed;
      }
    }
    throw BinanceClientException(
      'Expected numeric value for "$field", got $raw',
      uri: uri,
    );
  }

  static bool _candlesEqual(PriceCandle a, PriceCandle b) =>
      a.openTimeUtc.isAtSameMomentAs(b.openTimeUtc) &&
      a.closeTimeUtc.isAtSameMomentAs(b.closeTimeUtc) &&
      a.open == b.open &&
      a.high == b.high &&
      a.low == b.low &&
      a.close == b.close &&
      a.volume == b.volume;
}
