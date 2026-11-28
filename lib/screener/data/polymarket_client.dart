import '../models.dart';
import '../providers.dart';
import 'http_transport.dart';
import 'polymarket_dto.dart';

/// Read-only Polymarket REST client implementing [PolymarketProvider] over
/// Gamma (market discovery & fee metadata) and CLOB (independent token order
/// books).
class PolymarketClient implements PolymarketProvider {
  static const String defaultGammaBaseUrl = 'https://gamma-api.polymarket.com';
  static const String defaultClobBaseUrl = 'https://clob.polymarket.com';
  static const int defaultPageSize = 100;
  static const int defaultMaxPages = 20;

  final HttpTransport _transport;
  final Clock _clock;
  final String _gammaBaseUrl;
  final String _clobBaseUrl;
  final int _pageSize;
  final int _maxPages;
  final Map<String, FeeSchedule?> _feeScheduleCache = <String, FeeSchedule?>{};

  PolymarketClient({
    required HttpTransport transport,
    Clock? clock,
    String gammaBaseUrl = defaultGammaBaseUrl,
    String clobBaseUrl = defaultClobBaseUrl,
    int pageSize = defaultPageSize,
    int maxPages = defaultMaxPages,
  })  : _transport = transport,
        _clock = clock ?? transport.clock,
        _gammaBaseUrl = _stripTrailingSlash(gammaBaseUrl),
        _clobBaseUrl = _stripTrailingSlash(clobBaseUrl),
        _pageSize = pageSize,
        _maxPages = maxPages {
    if (_gammaBaseUrl.isEmpty) {
      throw ArgumentError.value(
        gammaBaseUrl,
        'gammaBaseUrl',
        'must not be empty',
      );
    }
    if (_clobBaseUrl.isEmpty) {
      throw ArgumentError.value(
        clobBaseUrl,
        'clobBaseUrl',
        'must not be empty',
      );
    }
    if (_pageSize <= 0) {
      throw ArgumentError.value(pageSize, 'pageSize', 'must be > 0');
    }
    if (_maxPages <= 0) {
      throw ArgumentError.value(maxPages, 'maxPages', 'must be > 0');
    }
  }

  /// Paginates Gamma `/markets?closed=false&active=true&limit=...&offset=...`
  /// until a page returns fewer than `pageSize` items, an empty page is
  /// returned, or `maxPages` is reached.
  ///
  /// Deduplicates markets by `conditionId`, filters to active, non-closed,
  /// order-book-enabled markets (and respects `[fromUtc, toUtc]` when
  /// `endDate` is present), and caches parsed fee schedules by `conditionId`.
  @override
  Future<List<RawPolymarketMarket>> discoverMarkets(
    DateTime fromUtc,
    DateTime toUtc,
  ) async {
    final normalizedFrom = fromUtc.toUtc();
    final normalizedTo = toUtc.toUtc();
    if (normalizedTo.isBefore(normalizedFrom)) {
      throw ArgumentError(
        'toUtc ($normalizedTo) must not be before fromUtc ($normalizedFrom)',
      );
    }

    final discovered = <RawPolymarketMarket>[];
    final seenConditionIds = <String>{};
    var offset = 0;

    for (var page = 0; page < _maxPages; page++) {
      final uri = Uri.parse('$_gammaBaseUrl/markets').replace(
        queryParameters: <String, String>{
          'closed': 'false',
          'active': 'true',
          'end_date_min': normalizedFrom.toIso8601String(),
          'end_date_max': normalizedTo.toIso8601String(),
          'order': 'volume24hr',
          'ascending': 'false',
          'limit': '$_pageSize',
          'offset': '$offset',
        },
      );

      final List<Object?> rawPage;
      try {
        rawPage = await _transport.getJsonList(uri);
      } on HttpTransportException catch (e) {
        // Gamma API enforces an offset ceiling (HTTP 422); preserve markets
        // already discovered on earlier pages rather than discarding them.
        if (page > 0 && e.statusCode == 422) {
          break;
        }
        rethrow;
      }
      if (rawPage.isEmpty) {
        break;
      }

      for (final item in rawPage) {
        if (item is! Map) {
          continue;
        }
        final RawPolymarketMarket market;
        try {
          market = PolymarketDto.parseGammaMarket(
            Map<String, Object?>.from(item),
          );
        } on FormatException {
          // One malformed market must not invalidate unrelated markets.
          continue;
        } on ArgumentError {
          continue;
        }

        if (!market.active || market.closed || !market.enableOrderBook) {
          continue;
        }

        if (market.endDate != null &&
            (market.endDate!.isBefore(normalizedFrom) ||
                market.endDate!.isAfter(normalizedTo))) {
          continue;
        }

        if (!seenConditionIds.add(market.conditionId)) {
          continue;
        }

        discovered.add(market);
        _feeScheduleCache[market.conditionId] =
            PolymarketDto.parseFeeSchedule(market);
      }

      if (rawPage.length < _pageSize) {
        break;
      }
      offset += rawPage.length;
    }

    return discovered;
  }

  /// Fetches the live order book for a single outcome [tokenId] independently
  /// from CLOB `/book?token_id=...`.
  ///
  /// Never derives NO quotes from YES quotes. Preserves the exchange timestamp
  /// and records `receivedAtUtc` from the injected [Clock].
  @override
  Future<OrderBookSnapshot> getOrderBook(String tokenId) async {
    final normalizedTokenId = tokenId.trim();
    if (normalizedTokenId.isEmpty) {
      throw ArgumentError.value(tokenId, 'tokenId', 'must not be empty');
    }

    final uri = Uri.parse('$_clobBaseUrl/book').replace(
      queryParameters: <String, String>{
        'token_id': normalizedTokenId,
      },
    );

    final json = await _transport.getJsonObject(uri);
    final receivedAtUtc = _clock.nowUtc();
    return PolymarketDto.parseOrderBook(
      json,
      tokenId: normalizedTokenId,
      receivedAtUtc: receivedAtUtc,
    );
  }

  /// Returns the cached verified [FeeSchedule] for [conditionId], or `null` if
  /// not discovered or if the market's fee schedule was missing/unverified.
  @override
  Future<FeeSchedule?> getFeeSchedule(String conditionId) async {
    final normalized = conditionId.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        conditionId,
        'conditionId',
        'must not be empty',
      );
    }
    return _feeScheduleCache[normalized];
  }

  static String _stripTrailingSlash(String url) {
    var trimmed = url.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }
}
