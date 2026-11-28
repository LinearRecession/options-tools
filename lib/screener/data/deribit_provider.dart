import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../assets.dart';
import '../../markets.dart';
import '../../strategies.dart';
import '../models.dart';
import '../providers.dart';

/// Callback signature for fetching raw response bodies over HTTP GET.
typedef DeribitHttpGet = Future<String> Function(Uri uri);

/// Explicit error thrown when Deribit option-chain fetching or validation fails.
class DeribitProviderException implements Exception {
  final String message;
  final Uri? uri;
  final int? statusCode;

  DeribitProviderException(
    this.message, {
    this.uri,
    this.statusCode,
  });

  @override
  String toString() {
    final details = <String>[
      message,
      if (statusCode != null) 'status=$statusCode',
      if (uri != null) 'uri=$uri',
    ];
    return 'DeribitProviderException(${details.join(', ')})';
  }
}

/// Concrete [DeribitProbabilityProvider] fetching linear USDC-settled BTC/ETH
/// option chains from Deribit and deriving option-implied survival surfaces via
/// [VerticalSpread.generateAll] and [Probabilities].
class DeribitProvider implements DeribitProbabilityProvider {
  static const String defaultBaseUrl = 'https://www.deribit.com';
  static const Duration defaultCacheTtl = Duration(seconds: 30);
  static const Duration defaultRequestTimeout = Duration(seconds: 15);
  static const Duration defaultHorizonBuffer = Duration(hours: 72);
  static const double _monotonicityTolerance = 1e-12;

  final http.Client? _httpClient;
  final bool _ownsHttpClient;
  final DeribitHttpGet? _httpGet;
  final Clock _clock;
  final Duration _cacheTtl;
  final Uri _baseUri;
  final Duration _requestTimeout;
  final Duration _horizonBuffer;

  _CachedDeribitFeed? _cachedFeed;
  Future<_CachedDeribitFeed>? _inFlightFetch;

  DeribitProvider({
    http.Client? httpClient,
    DeribitHttpGet? httpGet,
    Clock clock = const SystemClock(),
    Duration cacheTtl = defaultCacheTtl,
    String baseUrl = defaultBaseUrl,
    Duration requestTimeout = defaultRequestTimeout,
    Duration horizonBuffer = defaultHorizonBuffer,
  })  : _httpGet = httpGet,
        _httpClient = httpGet == null ? (httpClient ?? http.Client()) : null,
        _ownsHttpClient = httpGet == null && httpClient == null,
        _clock = clock,
        _cacheTtl = cacheTtl,
        _baseUri = _parseBaseUri(baseUrl),
        _requestTimeout = requestTimeout,
        _horizonBuffer = horizonBuffer {
    if (httpClient != null && httpGet != null) {
      throw ArgumentError(
        'Provide either httpClient or httpGet, not both.',
      );
    }
    if (cacheTtl < Duration.zero) {
      throw ArgumentError.value(
        cacheTtl,
        'cacheTtl',
        'must be >= Duration.zero',
      );
    }
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        requestTimeout,
        'requestTimeout',
        'must be > Duration.zero',
      );
    }
    if (horizonBuffer < Duration.zero) {
      throw ArgumentError.value(
        horizonBuffer,
        'horizonBuffer',
        'must be >= Duration.zero',
      );
    }
  }

  /// Clears any cached Deribit feed and surfaces so the next [getSurface] call
  /// fetches fresh market data.
  void clearCache() {
    _cachedFeed = null;
  }

  /// Releases the underlying HTTP client if this provider created it.
  void close() {
    if (_ownsHttpClient) {
      _httpClient?.close();
    }
  }

  @override
  Future<ProbabilitySurface> getSurface(
    CryptoAsset asset,
    DateTime asOfUtc,
    Duration maxHorizon,
  ) async {
    if (maxHorizon < Duration.zero) {
      throw ArgumentError.value(
        maxHorizon,
        'maxHorizon',
        'must be >= Duration.zero',
      );
    }

    final normalizedAsOf = asOfUtc.toUtc();
    final feed = await _getOrFetchFeed();
    final cacheKey = _SurfaceCacheKey(asset, normalizedAsOf, maxHorizon);
    final cachedSurface = feed.surfaces[cacheKey];
    if (cachedSurface != null) {
      return cachedSurface;
    }

    final surface = _buildSurface(
      feed: feed,
      asset: asset,
      asOfUtc: normalizedAsOf,
      maxHorizon: maxHorizon,
    );
    if (_cacheTtl > Duration.zero) {
      feed.surfaces[cacheKey] = surface;
    }
    return surface;
  }

  Future<_CachedDeribitFeed> _getOrFetchFeed() async {
    final nowUtc = _clock.nowUtc();
    final cached = _cachedFeed;
    if (cached != null && _isFresh(cached.fetchedAtUtc, nowUtc)) {
      return cached;
    }

    if (_cacheTtl > Duration.zero && _inFlightFetch != null) {
      return _inFlightFetch!;
    }

    final future = _fetchFeed();
    if (_cacheTtl > Duration.zero) {
      _inFlightFetch = future;
    }

    try {
      final fresh = await future;
      if (_cacheTtl > Duration.zero) {
        _cachedFeed = fresh;
      }
      return fresh;
    } finally {
      if (identical(_inFlightFetch, future)) {
        _inFlightFetch = null;
      }
    }
  }

  bool _isFresh(DateTime fetchedAtUtc, DateTime nowUtc) {
    if (_cacheTtl <= Duration.zero) {
      return false;
    }
    final age = nowUtc.difference(fetchedAtUtc);
    return age >= Duration.zero && age < _cacheTtl;
  }

  Future<_CachedDeribitFeed> _fetchFeed() async {
    final instrumentsUri = _buildUri(
      '/api/v2/public/get_instruments',
      const {
        'currency': 'USDC',
        'kind': 'option',
        'expired': 'false',
      },
    );
    final bookSummaryUri = _buildUri(
      '/api/v2/public/get_book_summary_by_currency',
      const {
        'currency': 'USDC',
        'kind': 'option',
      },
    );

    final responses = await Future.wait([
      _fetchString(instrumentsUri),
      _fetchString(bookSummaryUri),
    ]);

    final fetchedAtUtc = _clock.nowUtc();
    final rawInstruments = _decodeResultList(responses[0], instrumentsUri);
    final rawBookSummaries = _decodeResultList(responses[1], bookSummaryUri);

    return _CachedDeribitFeed(
      fetchedAtUtc: fetchedAtUtc,
      rawInstruments: rawInstruments,
      rawBookSummaries: rawBookSummaries,
    );
  }

  Future<String> _fetchString(Uri uri) async {
    final httpGet = _httpGet;
    if (httpGet != null) {
      return httpGet(uri).timeout(_requestTimeout);
    }

    final response = await _httpClient!.get(uri).timeout(_requestTimeout);
    if (response.statusCode != 200) {
      throw DeribitProviderException(
        'Deribit request failed with non-200 HTTP status',
        uri: uri,
        statusCode: response.statusCode,
      );
    }
    return response.body;
  }

  List<Map<String, dynamic>> _decodeResultList(String rawJson, Uri uri) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException catch (e) {
      throw DeribitProviderException(
        'Invalid JSON from Deribit: ${e.message}',
        uri: uri,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw DeribitProviderException(
        'Expected JSON object from Deribit',
        uri: uri,
      );
    }

    final apiError = decoded['error'];
    if (apiError != null) {
      throw DeribitProviderException(
        'Deribit API returned error: $apiError',
        uri: uri,
      );
    }

    final result = decoded['result'];
    if (result is! List) {
      throw DeribitProviderException(
        'Expected "result" list in Deribit response',
        uri: uri,
      );
    }

    final maps = <Map<String, dynamic>>[];
    for (final entry in result) {
      if (entry is Map<String, dynamic>) {
        maps.add(entry);
      } else if (entry is Map) {
        maps.add(Map<String, dynamic>.from(entry));
      }
    }
    return maps;
  }

  ProbabilitySurface _buildSurface({
    required _CachedDeribitFeed feed,
    required CryptoAsset asset,
    required DateTime asOfUtc,
    required Duration maxHorizon,
  }) {
    final instrumentsByName = _parseInstruments(feed.rawInstruments, asset);
    if (instrumentsByName.isEmpty) {
      throw DeribitProviderException(
        'No active linear USDC option instruments found for ${asset.symbol}',
      );
    }

    final summariesByName = _parseBookSummaries(
      feed.rawBookSummaries,
      asset,
      instrumentsByName,
    );
    if (summariesByName.isEmpty) {
      throw DeribitProviderException(
        'No linear USDC option book summaries found for ${asset.symbol}',
      );
    }

    final maxExpiryUtc = asOfUtc.add(maxHorizon).add(_horizonBuffer);
    final allMatched = <_MatchedOption>[];
    final matchedNonExpired = <_MatchedOption>[];
    final matchedInHorizon = <_MatchedOption>[];

    for (final summary in summariesByName.values) {
      final instrument = instrumentsByName[summary.instrumentName];
      if (instrument == null) continue;

      final matched = _MatchedOption(instrument: instrument, summary: summary);
      allMatched.add(matched);
      if (!instrument.expirationUtc.isAfter(asOfUtc)) continue;

      matchedNonExpired.add(matched);
      if (!instrument.expirationUtc.isAfter(maxExpiryUtc)) {
        matchedInHorizon.add(matched);
      }
    }

    final validQuotedInHorizon =
        matchedInHorizon.where((m) => m.hasValidScaledQuote).toList();

    final representativeEntries = validQuotedInHorizon.isNotEmpty
        ? validQuotedInHorizon
        : (matchedInHorizon.isNotEmpty
            ? matchedInHorizon
            : (matchedNonExpired.isNotEmpty ? matchedNonExpired : allMatched));

    final spotPrice = _selectSpotPrice(representativeEntries);
    if (spotPrice == null) {
      throw DeribitProviderException(
        'No valid linear USDC underlying_price or estimated_delivery_price '
        'found for ${asset.symbol}',
      );
    }

    final observedAtUtc = _selectObservedAtUtc(
      representativeEntries,
      feed.fetchedAtUtc,
    );

    final underlying = Commodity(asset.symbol, source: DataSource.deribit);
    const money = Commodity('USDC');

    final dedupedOptions =
        <({DateTime expiry, double strike, bool isCall}), _MatchedOption>{};
    for (final matched in validQuotedInHorizon) {
      final key = (
        expiry: matched.instrument.expirationUtc,
        strike: matched.instrument.strike,
        isCall: matched.instrument.isCall,
      );
      final existing = dedupedOptions[key];
      if (existing == null || matched.isTighterThan(existing)) {
        dedupedOptions[key] = matched;
      }
    }

    final List<ExpiryDistribution> distributions;
    if (dedupedOptions.isEmpty) {
      distributions = const [];
    } else {
      final markets = <Market>[
        Market.create(
          asset: underlying,
          money: money,
          bidPrice: spotPrice,
          askPrice: spotPrice,
        ),
      ];

      for (final matched in dedupedOptions.values) {
        final inst = matched.instrument;
        final option = Option(
          inst.instrumentName,
          underlying: underlying,
          money: money,
          strike: inst.strike,
          isCall: inst.isCall,
          isPut: !inst.isCall,
          expiration: inst.expirationUtc,
          contractLot: inst.contractSize,
          minSize: inst.minTradeAmount,
          source: DataSource.deribit,
        );
        markets.add(
          Market.create(
            asset: option,
            money: money,
            bidPrice: matched.scaledBid!,
            askPrice: matched.scaledAsk!,
          ),
        );
      }

      final spreads = VerticalSpread.generateAll(
        markets,
        underlying: underlying,
        money: money,
        slippage: 0.5,
      ).toList();
      final probs = Probabilities(
        spreads,
        underlying: underlying,
        money: money,
      );
      distributions = _convertDistributions(
        probs: probs,
        asOfUtc: asOfUtc,
        maxExpiryUtc: maxExpiryUtc,
      );
    }

    return ProbabilitySurface(
      asset: asset,
      observedAtUtc: observedAtUtc,
      spotPrice: spotPrice,
      quoteCurrency: 'USDC',
      settlementCurrency: 'USDC',
      distributions: distributions,
    );
  }

  Map<String, _ParsedInstrument> _parseInstruments(
    List<Map<String, dynamic>> rawInstruments,
    CryptoAsset asset,
  ) {
    final targetBase = asset.symbol;
    final parsed = <String, _ParsedInstrument>{};

    for (final raw in rawInstruments) {
      final name = _nonEmptyString(raw['instrument_name']);
      if (name == null) continue;

      if (raw['base_currency'] != targetBase) continue;
      if (raw['instrument_type'] != 'linear') continue;
      if (raw['quote_currency'] != 'USDC') continue;
      if (raw['settlement_currency'] != 'USDC') continue;

      final counterCurrency = raw['counter_currency'];
      if (counterCurrency != null && counterCurrency != 'USDC') continue;

      final kind = raw['kind'];
      if (kind != null && kind != 'option') continue;

      final isActive = raw['is_active'];
      if (isActive != null && isActive != true) continue;

      final state = raw['state'];
      if (state != null && state != 'open') continue;

      final isCall = _parseOptionDirection(raw['option_type'], name);
      if (isCall == null) continue;

      final strike = _positiveFiniteDouble(raw['strike']);
      final contractSize = _positiveFiniteDouble(raw['contract_size']);
      final expirationMs = _positiveInt(raw['expiration_timestamp']);
      if (strike == null || contractSize == null || expirationMs == null) {
        continue;
      }

      final rawMinTrade = raw['min_trade_amount'];
      final double minTradeAmount;
      if (rawMinTrade == null) {
        minTradeAmount = 1.0;
      } else {
        final parsedMinTrade = _positiveFiniteDouble(rawMinTrade);
        if (parsedMinTrade == null) continue;
        minTradeAmount = parsedMinTrade;
      }

      parsed[name] = _ParsedInstrument(
        instrumentName: name,
        isCall: isCall,
        strike: strike,
        contractSize: contractSize,
        minTradeAmount: minTradeAmount,
        expirationUtc:
            DateTime.fromMillisecondsSinceEpoch(expirationMs, isUtc: true),
      );
    }

    return parsed;
  }

  Map<String, _ParsedBookSummary> _parseBookSummaries(
    List<Map<String, dynamic>> rawSummaries,
    CryptoAsset asset,
    Map<String, _ParsedInstrument> instrumentsByName,
  ) {
    final targetBase = asset.symbol;
    final parsed = <String, _ParsedBookSummary>{};

    for (final raw in rawSummaries) {
      final name = _nonEmptyString(raw['instrument_name']);
      if (name == null) continue;
      if (!instrumentsByName.containsKey(name)) continue;

      final baseCurrency = raw['base_currency'];
      if (baseCurrency != null && baseCurrency != targetBase) continue;

      final quoteCurrency = raw['quote_currency'];
      if (quoteCurrency != null && quoteCurrency != 'USDC') continue;

      final creationMs = _positiveInt(raw['creation_timestamp']);
      final creationTimestampUtc = creationMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(creationMs, isUtc: true);

      final bidPrice = _positiveFiniteDouble(raw['bid_price']);
      final askPrice = _positiveFiniteDouble(raw['ask_price']);
      final hasValidQuote =
          bidPrice != null && askPrice != null && bidPrice <= askPrice;

      final candidate = _ParsedBookSummary(
        instrumentName: name,
        creationTimestampUtc: creationTimestampUtc,
        bidPrice: hasValidQuote ? bidPrice : null,
        askPrice: hasValidQuote ? askPrice : null,
        underlyingPrice: _positiveFiniteDouble(raw['underlying_price']),
        estimatedDeliveryPrice:
            _positiveFiniteDouble(raw['estimated_delivery_price']),
      );

      final existing = parsed[name];
      if (existing == null || _shouldReplaceSummary(existing, candidate)) {
        parsed[name] = candidate;
      }
    }

    return parsed;
  }

  bool _shouldReplaceSummary(
    _ParsedBookSummary existing,
    _ParsedBookSummary candidate,
  ) {
    final existingTs = existing.creationTimestampUtc;
    final candidateTs = candidate.creationTimestampUtc;
    if (existingTs != null && candidateTs != null) {
      if (candidateTs.isAfter(existingTs)) return true;
      if (candidateTs.isBefore(existingTs)) return false;
    } else if (existingTs == null && candidateTs != null) {
      return true;
    } else if (existingTs != null && candidateTs == null) {
      return false;
    }
    return candidate.hasValidQuote && !existing.hasValidQuote;
  }

  double? _selectSpotPrice(List<_MatchedOption> candidates) {
    if (candidates.isEmpty) return null;

    final sorted = List<_MatchedOption>.from(candidates)
      ..sort((a, b) {
        final expCmp =
            a.instrument.expirationUtc.compareTo(b.instrument.expirationUtc);
        if (expCmp != 0) return expCmp;

        final tsA = a.summary.creationTimestampUtc;
        final tsB = b.summary.creationTimestampUtc;
        if (tsA != null && tsB != null) {
          final tsCmp = tsB.compareTo(tsA);
          if (tsCmp != 0) return tsCmp;
        } else if (tsB != null) {
          return 1;
        } else if (tsA != null) {
          return -1;
        }

        return a.instrument.instrumentName
            .compareTo(b.instrument.instrumentName);
      });

    for (final entry in sorted) {
      if (entry.summary.estimatedDeliveryPrice != null) {
        return entry.summary.estimatedDeliveryPrice;
      }
    }
    for (final entry in sorted) {
      if (entry.summary.underlyingPrice != null) {
        return entry.summary.underlyingPrice;
      }
    }
    return null;
  }

  DateTime _selectObservedAtUtc(
    List<_MatchedOption> candidates,
    DateTime fallbackUtc,
  ) {
    DateTime? minTs;
    for (final entry in candidates) {
      final ts = entry.summary.creationTimestampUtc;
      if (ts == null) continue;
      if (minTs == null || ts.isBefore(minTs)) {
        minTs = ts;
      }
    }
    return (minTs ?? fallbackUtc).toUtc();
  }

  List<ExpiryDistribution> _convertDistributions({
    required Probabilities probs,
    required DateTime asOfUtc,
    required DateTime maxExpiryUtc,
  }) {
    final result = <ExpiryDistribution>[];

    for (final entry in probs.distributions.entries) {
      final expiryUtc = entry.key.toUtc();
      if (!expiryUtc.isAfter(asOfUtc) || expiryUtc.isAfter(maxExpiryUtc)) {
        continue;
      }

      final rawPoints = entry.value;
      final sortedStrikes = rawPoints.keys.toList()..sort();
      final points = <ProbabilityPoint>[];
      var validOrder = true;

      for (final strike in sortedStrikes) {
        final rawProb = rawPoints[strike];
        if (!strike.isFinite ||
            strike <= 0.0 ||
            rawProb == null ||
            !rawProb.isFinite ||
            rawProb < 0.0 ||
            rawProb > 1.0) {
          validOrder = false;
          break;
        }

        var prob = rawProb;
        if (points.isNotEmpty) {
          final prev = points.last;
          if (strike <= prev.strike) {
            continue;
          }
          if (prob > prev.probabilityAbove + _monotonicityTolerance) {
            validOrder = false;
            break;
          }
          if (prob > prev.probabilityAbove) {
            prob = prev.probabilityAbove;
          }
        }

        points.add(ProbabilityPoint(strike: strike, probabilityAbove: prob));
      }

      if (!validOrder || points.length < 3) {
        continue;
      }

      final rawDiscount = probs.discountFactors[entry.key];
      final discountFactor =
          (rawDiscount != null && rawDiscount.isFinite && rawDiscount > 0.0)
              ? rawDiscount
              : null;

      final rawMedian = probs.getMedianStrike(entry.key);
      final medianStrike =
          (rawMedian != null && rawMedian.isFinite && rawMedian > 0.0)
              ? rawMedian
              : null;

      result.add(
        ExpiryDistribution(
          expiryUtc: expiryUtc,
          discountFactor: discountFactor,
          medianStrike: medianStrike,
          points: points,
        ),
      );
    }

    result.sort((a, b) => a.expiryUtc.compareTo(b.expiryUtc));
    return result;
  }

  Uri _buildUri(String path, Map<String, String> queryParameters) {
    final basePath = _baseUri.path.endsWith('/')
        ? _baseUri.path.substring(0, _baseUri.path.length - 1)
        : _baseUri.path;
    return _baseUri.replace(
      path: '$basePath$path',
      queryParameters: queryParameters,
    );
  }

  static Uri _parseBaseUri(String baseUrl) {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(baseUrl, 'baseUrl', 'must not be empty');
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw ArgumentError.value(
        baseUrl,
        'baseUrl',
        'must be a valid http/https URL with a host',
      );
    }
    return parsed;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static double? _positiveFiniteDouble(Object? value) {
    if (value is! num) return null;
    final d = value.toDouble();
    return d.isFinite && d > 0.0 ? d : null;
  }

  static int? _positiveInt(Object? value) {
    if (value is int) return value > 0 ? value : null;
    if (value is num) {
      final d = value.toDouble();
      if (!d.isFinite || d <= 0.0 || d != d.truncateToDouble()) return null;
      return d.toInt();
    }
    return null;
  }

  static bool? _parseOptionDirection(Object? optionType, String name) {
    if (optionType == 'call') return true;
    if (optionType == 'put') return false;
    if (optionType != null) return null;
    if (name.endsWith('-C')) return true;
    if (name.endsWith('-P')) return false;
    return null;
  }
}

class _SurfaceCacheKey {
  final CryptoAsset asset;
  final DateTime asOfUtc;
  final Duration maxHorizon;

  const _SurfaceCacheKey(this.asset, this.asOfUtc, this.maxHorizon);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SurfaceCacheKey &&
          asset == other.asset &&
          asOfUtc == other.asOfUtc &&
          maxHorizon == other.maxHorizon;

  @override
  int get hashCode => Object.hash(asset, asOfUtc, maxHorizon);
}

class _CachedDeribitFeed {
  final DateTime fetchedAtUtc;
  final List<Map<String, dynamic>> rawInstruments;
  final List<Map<String, dynamic>> rawBookSummaries;
  final Map<_SurfaceCacheKey, ProbabilitySurface> surfaces = {};

  _CachedDeribitFeed({
    required this.fetchedAtUtc,
    required this.rawInstruments,
    required this.rawBookSummaries,
  });
}

class _ParsedInstrument {
  final String instrumentName;
  final bool isCall;
  final double strike;
  final double contractSize;
  final double minTradeAmount;
  final DateTime expirationUtc;

  const _ParsedInstrument({
    required this.instrumentName,
    required this.isCall,
    required this.strike,
    required this.contractSize,
    required this.minTradeAmount,
    required this.expirationUtc,
  });
}

class _ParsedBookSummary {
  final String instrumentName;
  final DateTime? creationTimestampUtc;
  final double? bidPrice;
  final double? askPrice;
  final double? underlyingPrice;
  final double? estimatedDeliveryPrice;

  const _ParsedBookSummary({
    required this.instrumentName,
    required this.creationTimestampUtc,
    required this.bidPrice,
    required this.askPrice,
    required this.underlyingPrice,
    required this.estimatedDeliveryPrice,
  });

  bool get hasValidQuote => bidPrice != null && askPrice != null;
}

class _MatchedOption {
  final _ParsedInstrument instrument;
  final _ParsedBookSummary summary;
  final double? scaledBid;
  final double? scaledAsk;

  _MatchedOption({
    required this.instrument,
    required this.summary,
  })  : scaledBid = _scale(summary.bidPrice, instrument.contractSize),
        scaledAsk = _scale(summary.askPrice, instrument.contractSize);

  static double? _scale(double? price, double contractSize) {
    if (price == null) return null;
    final scaled = price * contractSize;
    return scaled.isFinite && scaled > 0.0 ? scaled : null;
  }

  bool get hasValidScaledQuote =>
      scaledBid != null && scaledAsk != null && scaledBid! <= scaledAsk!;

  bool isTighterThan(_MatchedOption other) {
    final spreadA =
        (scaledAsk! - scaledBid!) / ((scaledAsk! + scaledBid!) / 2.0);
    final spreadB = (other.scaledAsk! - other.scaledBid!) /
        ((other.scaledAsk! + other.scaledBid!) / 2.0);
    return spreadA < spreadB;
  }
}
