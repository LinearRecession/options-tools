import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:options_tools/screener/config.dart';
import 'package:options_tools/screener/data/binance_client.dart';
import 'package:options_tools/screener/data/deribit_provider.dart';
import 'package:options_tools/screener/data/http_transport.dart';
import 'package:options_tools/screener/data/polymarket_client.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/providers.dart';
import 'package:options_tools/screener/scanner.dart';
import 'package:test/test.dart';

class _MutableClock implements Clock {
  DateTime _nowUtc;

  _MutableClock(DateTime initialUtc) : _nowUtc = initialUtc.toUtc();

  @override
  DateTime nowUtc() => _nowUtc;

  void advance(Duration delta) {
    _nowUtc = _nowUtc.add(delta);
  }
}

String _readFixture(String relativePath) {
  final file = File('test/screener/fixtures/$relativePath');
  if (!file.existsSync()) {
    throw StateError('Missing fixture: ${file.path}');
  }
  return file.readAsStringSync();
}

RawPolymarketMarket _makeTerminalRawMarket({
  required String id,
  required String conditionId,
  required String yesTokenId,
  required String noTokenId,
  required String assetName,
  required String pair,
  required double strike,
  required String dateLabel,
  required DateTime endDateUtc,
  String direction = 'above',
}) {
  final strikeStr = strike.toStringAsFixed(0);
  final slugAsset = assetName.toLowerCase();
  final comparisonPhrase = direction == 'above' ? 'higher than' : 'lower than';
  return RawPolymarketMarket(
    id: id,
    conditionId: conditionId,
    slug: '$slugAsset-$direction-$strikeStr-on-november-30-2026',
    eventSlug: '$slugAsset-$direction-on-november-30-2026',
    question: 'Will the price of $assetName be $direction \$$strikeStr on '
        '$dateLabel?',
    description: 'This market will resolve to "Yes" if the Binance 1 minute '
        'candle for $pair closing at 12:00 in the ET timezone (noon) on '
        'November 30, 2026 has a final "Close" price $comparisonPhrase the '
        'price specified in the title. Otherwise, this market will resolve to '
        '"No".\n\nThe resolution source for this market is Binance, '
        'specifically the $pair "Close" prices currently available at '
        'https://www.binance.com/en/trade/${pair.replaceAll('/', '_')} with '
        '"1m" and "Candles" selected on the top bar.',
    resolutionSource:
        'https://www.binance.com/en/trade/${pair.replaceAll('/', '_')}',
    startDate: DateTime.utc(2026, 11, 23, 17, 0, 0),
    endDate: endDateUtc,
    outcomes: const ['Yes', 'No'],
    clobTokenIds: [yesTokenId, noTokenId],
    active: true,
    closed: false,
    acceptingOrders: true,
    enableOrderBook: true,
    feesEnabled: true,
    feeType: 'crypto_fees_v2',
  );
}

RawPolymarketMarket _makeTouchRawMarket({
  required String id,
  required String conditionId,
  required String yesTokenId,
  required String noTokenId,
  required String assetName,
  required String pair,
  required double strike,
  required DateTime startDateUtc,
  required DateTime endDateUtc,
  bool isDown = false,
}) {
  final strikeStr = strike.toStringAsFixed(0);
  final slugAsset = assetName.toLowerCase();
  final verb = isDown ? 'dip to' : 'reach';
  final field = isDown ? 'Low' : 'High';
  final opPhrase =
      isDown ? 'equal to or less than' : 'equal to or greater than';
  return RawPolymarketMarket(
    id: id,
    conditionId: conditionId,
    slug:
        'will-$slugAsset-${isDown ? 'dip' : 'reach'}-$strikeStr-in-november-2026',
    eventSlug: 'what-price-will-$slugAsset-hit-in-november-2026',
    question: 'Will $assetName $verb \$$strikeStr in November?',
    description: 'This market will immediately resolve to "Yes" if any Binance '
        '1 minute candle for $pair during the month specified in the title '
        '(from 00:00 AM ET on the first day to 11:59 PM ET on the last), has a '
        'final $field price $opPhrase the price specified in the title. '
        'Otherwise, this market will resolve to "No."\n\nThe resolution source '
        'for this market is Binance, specifically the $pair $field prices '
        'available at '
        'https://www.binance.com/en/trade/${pair.replaceAll('/', '_')}, with '
        'the chart settings on "1m" for one-minute candles selected on the top '
        'bar.',
    resolutionSource:
        'https://www.binance.com/en/trade/${pair.replaceAll('/', '_')}',
    startDate: startDateUtc,
    endDate: endDateUtc,
    outcomes: const ['Yes', 'No'],
    clobTokenIds: [yesTokenId, noTokenId],
    active: true,
    closed: false,
    acceptingOrders: true,
    enableOrderBook: true,
    feesEnabled: true,
    feeType: 'crypto_fees_v2',
  );
}

RawPolymarketMarket _makeFiveMinuteMarket() => RawPolymarketMarket(
      id: '999001',
      conditionId: '0x5min-up-down',
      slug: 'btc-up-or-down-5-minute',
      question: 'Bitcoin Up or Down in the next 5 minutes?',
      description: 'Resolves Up if BTC/USDT is higher in 5 minutes on Binance.',
      resolutionSource: 'https://www.binance.com/en/trade/BTC_USDT',
      startDate: DateTime.utc(2026, 11, 28, 14, 20),
      endDate: DateTime.utc(2026, 11, 28, 14, 25),
      outcomes: const ['Up', 'Down'],
      clobTokenIds: const ['up-tok', 'down-tok'],
      active: true,
      closed: false,
      acceptingOrders: true,
      enableOrderBook: true,
    );

ProbabilitySurface _makeSurface({
  required CryptoAsset asset,
  required DateTime observedAtUtc,
  required double spotPrice,
  required List<ProbabilityPoint> points,
  DateTime? expiry1Utc,
  DateTime? expiry2Utc,
}) {
  final t1 = expiry1Utc ?? DateTime.utc(2026, 11, 30, 8, 0, 0);
  final t2 = expiry2Utc ?? DateTime.utc(2026, 12, 2, 8, 0, 0);
  return ProbabilitySurface(
    asset: asset,
    observedAtUtc: observedAtUtc,
    spotPrice: spotPrice,
    quoteCurrency: 'USDC',
    settlementCurrency: 'USDC',
    distributions: [
      ExpiryDistribution(expiryUtc: t1, points: points),
      ExpiryDistribution(expiryUtc: t2, points: points),
    ],
  );
}

OrderBookSnapshot _makeBook({
  required String tokenId,
  required DateTime timestampUtc,
  required double askPrice,
  double askSize = 500.0,
  double? bidPrice,
  double bidSize = 500.0,
}) {
  final effectiveBid = bidPrice ?? math.max(0.001, askPrice - 0.01);
  return OrderBookSnapshot(
    tokenId: tokenId,
    exchangeTimestampUtc: timestampUtc,
    receivedAtUtc: timestampUtc,
    bids: [OrderBookLevel(price: effectiveBid, size: bidSize)],
    asks: [OrderBookLevel(price: askPrice, size: askSize)],
    tickSize: 0.001,
    minimumOrderSize: 5.0,
  );
}

List<PriceCandle> _buildContinuousCandles({
  required DateTime startUtc,
  required DateTime endUtc,
  required double open,
  required double high,
  required double low,
  required double close,
}) {
  final candles = <PriceCandle>[];
  var openMs = startUtc.toUtc().millisecondsSinceEpoch;
  if (openMs % 60000 != 0) {
    openMs += 60000 - (openMs % 60000);
  }
  final endMs = endUtc.toUtc().millisecondsSinceEpoch;
  while (openMs + 59999 <= endMs) {
    candles.add(
      PriceCandle(
        openTimeUtc: DateTime.fromMillisecondsSinceEpoch(openMs, isUtc: true),
        closeTimeUtc:
            DateTime.fromMillisecondsSinceEpoch(openMs + 59999, isUtc: true),
        open: open,
        high: high,
        low: low,
        close: close,
        volume: 10.0,
      ),
    );
    openMs += 60000;
  }
  return candles;
}

class _RecordingConcurrencyTracker {
  int inFlight = 0;
  int maxObserved = 0;

  Future<T> track<T>(Future<T> Function() fn) async {
    inFlight++;
    if (inFlight > maxObserved) {
      maxObserved = inFlight;
    }
    try {
      return await fn();
    } finally {
      inFlight--;
    }
  }
}

class _FakePolymarketProvider implements PolymarketProvider {
  final List<RawPolymarketMarket> markets;
  final Map<String, OrderBookSnapshot> booksByTokenId;
  final Map<String, FeeSchedule?> feesByConditionId;
  final Set<String> failingBookTokens;
  final Duration delay;
  final _RecordingConcurrencyTracker? tracker;
  final Future<void> Function()? onDiscoverGate;

  int discoverCalls = 0;
  final List<String> orderBookCalls = <String>[];
  final List<String> feeScheduleCalls = <String>[];

  _FakePolymarketProvider({
    required this.markets,
    required this.booksByTokenId,
    required this.feesByConditionId,
    this.failingBookTokens = const {},
    this.delay = Duration.zero,
    this.tracker,
    this.onDiscoverGate,
  });

  @override
  Future<List<RawPolymarketMarket>> discoverMarkets(
    DateTime fromUtc,
    DateTime toUtc,
  ) async {
    discoverCalls++;
    if (onDiscoverGate != null) {
      await onDiscoverGate!();
    }
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return List<RawPolymarketMarket>.from(markets);
  }

  @override
  Future<OrderBookSnapshot> getOrderBook(String tokenId) {
    orderBookCalls.add(tokenId);
    Future<OrderBookSnapshot> execute() async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      if (failingBookTokens.contains(tokenId)) {
        throw StateError('Simulated CLOB failure for $tokenId');
      }
      final book = booksByTokenId[tokenId];
      if (book == null) {
        throw StateError('No fake book configured for $tokenId');
      }
      return book;
    }

    return tracker == null ? execute() : tracker!.track(execute);
  }

  @override
  Future<FeeSchedule?> getFeeSchedule(String conditionId) {
    feeScheduleCalls.add(conditionId);
    Future<FeeSchedule?> execute() async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      return feesByConditionId[conditionId];
    }

    return tracker == null ? execute() : tracker!.track(execute);
  }
}

class _FakeDeribitProvider implements DeribitProbabilityProvider {
  final Map<CryptoAsset, ProbabilitySurface> surfaces;
  final Set<CryptoAsset> failingAssets;
  final Duration delay;
  final _RecordingConcurrencyTracker? tracker;

  final List<CryptoAsset> surfaceCalls = <CryptoAsset>[];

  _FakeDeribitProvider({
    required this.surfaces,
    this.failingAssets = const {},
    this.delay = Duration.zero,
    this.tracker,
  });

  @override
  Future<ProbabilitySurface> getSurface(
    CryptoAsset asset,
    DateTime asOfUtc,
    Duration maxHorizon,
  ) {
    surfaceCalls.add(asset);
    Future<ProbabilitySurface> execute() async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      if (failingAssets.contains(asset)) {
        throw StateError('Simulated Deribit failure for ${asset.symbol}');
      }
      final surface = surfaces[asset];
      if (surface == null) {
        throw StateError('Missing fake surface for ${asset.symbol}');
      }
      return surface;
    }

    return tracker == null ? execute() : tracker!.track(execute);
  }
}

class _CandleCall {
  final CryptoAsset asset;
  final DateTime startUtc;
  final DateTime endUtc;

  const _CandleCall(this.asset, this.startUtc, this.endUtc);
}

class _FakeResolutionPriceProvider implements ResolutionPriceProvider {
  final Map<CryptoAsset, double> spots;
  final Map<CryptoAsset, List<PriceCandle>> candles;
  final Duration delay;
  final _RecordingConcurrencyTracker? tracker;

  final List<CryptoAsset> spotCalls = <CryptoAsset>[];
  final List<_CandleCall> candleCalls = <_CandleCall>[];

  _FakeResolutionPriceProvider({
    required this.spots,
    this.candles = const {},
    this.delay = Duration.zero,
    this.tracker,
  });

  @override
  Future<double> getSpotPrice(CryptoAsset asset) {
    spotCalls.add(asset);
    Future<double> execute() async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      final spot = spots[asset];
      if (spot == null) {
        throw StateError('Missing fake spot for ${asset.symbol}');
      }
      return spot;
    }

    return tracker == null ? execute() : tracker!.track(execute);
  }

  @override
  Future<List<PriceCandle>> getCandles(
    CryptoAsset asset,
    DateTime startUtc,
    DateTime endUtc,
  ) {
    candleCalls.add(_CandleCall(asset, startUtc.toUtc(), endUtc.toUtc()));
    Future<List<PriceCandle>> execute() async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      return candles[asset] ?? const <PriceCandle>[];
    }

    return tracker == null ? execute() : tracker!.track(execute);
  }
}

void main() {
  group('PolymarketScanner — end-to-end real fixtures', () {
    test(
      'runs deterministic offline scan with real Deribit, Polymarket, and '
      'Binance fixtures',
      () async {
        // Fixture CLOB book timestamp is 1795875982201 ms =
        // 2026-11-28T14:26:22.201Z; Deribit summary is 14:26:33.026Z.
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 27, 0);
        final clock = FixedClock(asOfUtc);

        final instrumentsFixture =
            _readFixture('deribit/instruments_usdc_sample.json');
        final bookSummaryFixture =
            _readFixture('deribit/book_summary_usdc_sample.json');
        final gammaFixtureRaw =
            _readFixture('polymarket/gamma_markets_sample.json');
        final clobFixture = (jsonDecode(
          _readFixture('polymarket/clob_books_sample.json'),
        ) as Map<String, Object?>)
            .map(
          (k, v) => MapEntry(k, Map<String, Object?>.from(v as Map)),
        );
        final spotBtcFixture = _readFixture('binance/spot_BTCUSDT.json');
        final spotEthFixture = _readFixture('binance/spot_ETHUSDT.json');
        final klinesBtcFixture = _readFixture('binance/klines_BTCUSDT_1m.json');
        final klinesEthFixture = _readFixture('binance/klines_ETHUSDT_1m.json');

        // Inject:
        // 1. One Nov 29 BTC terminal market ($58k) bracketed by the real
        //    Deribit fixture expiries (Nov 29 08:00Z and Nov 30 08:00Z).
        // 2. One unsupported 5-minute market to verify rejection end-to-end.
        final nov29Market = Map<String, Object?>.from(
          (jsonDecode(gammaFixtureRaw) as List<Object?>)[3] as Map,
        )
          ..['id'] = '7288699'
          ..['conditionId'] = '0xnov29-btc-58k'
          ..['slug'] = 'bitcoin-above-58k-on-november-29-2026'
          ..['question'] =
              'Will the price of Bitcoin be above \$58,000 on November 29?'
          ..['endDate'] = '2026-11-29T17:00:00Z'
          ..['endDateIso'] = '2026-11-29'
          ..['clobTokenIds'] = '["nov29-58k-yes", "nov29-58k-no"]'
          ..['events'] = [
            {
              'slug': 'bitcoin-above-on-november-29-2026',
              'title': 'Bitcoin above ___ on November 29?',
            }
          ];

        final gammaList = List<Object?>.from(
          jsonDecode(gammaFixtureRaw) as List<Object?>,
        )
          ..add(nov29Market)
          ..add({
            'id': '9999991',
            'conditionId': '0x5m-fixture-unsupported',
            'slug': 'bitcoin-up-or-down-5-minute',
            'question': 'Will Bitcoin go Up or Down in the next 5 minutes?',
            'description':
                'Resolves Up if BTC/USDT rises over the next 5 minutes.',
            'resolutionSource': 'https://www.binance.com/en/trade/BTC_USDT',
            'startDate': '2026-11-28T14:25:00Z',
            'endDate': '2026-11-28T14:30:00Z',
            'outcomes': '["Up", "Down"]',
            'clobTokenIds': '["tok-up", "tok-down"]',
            'active': true,
            'closed': false,
            'acceptingOrders': true,
            'enableOrderBook': true,
          });
        final gammaPayload = jsonEncode(gammaList);

        String buildFallbackBookJson(String tokenId) => jsonEncode({
              'market': '0xfallback',
              'asset_id': tokenId,
              'timestamp': '1795875982201',
              'bids': [
                {'price': '0.45', 'size': '500'},
              ],
              'asks': [
                {'price': '0.46', 'size': '500'},
              ],
              'min_order_size': '5',
              'tick_size': '0.001',
            });

        PolymarketScanner buildScanner() {
          final deribitProvider = DeribitProvider(
            clock: clock,
            httpGet: (uri) async {
              if (uri.path.endsWith('/get_instruments')) {
                return instrumentsFixture;
              }
              if (uri.path.endsWith('/get_book_summary_by_currency')) {
                return bookSummaryFixture;
              }
              throw StateError('Unexpected Deribit URI: $uri');
            },
          );

          final polyHttp = MockClient((request) async {
            final uri = request.url;
            const jsonHeaders = {
              'content-type': 'application/json; charset=utf-8',
            };
            if (uri.host == 'gamma-api.polymarket.com' &&
                uri.path == '/markets') {
              final offset = int.tryParse(uri.queryParameters['offset'] ?? '0');
              if (offset == 0) {
                return http.Response(gammaPayload, 200, headers: jsonHeaders);
              }
              return http.Response('[]', 200, headers: jsonHeaders);
            }
            if (uri.host == 'clob.polymarket.com' && uri.path == '/book') {
              final tokenId = uri.queryParameters['token_id'] ?? '';
              final realBook = clobFixture[tokenId];
              if (realBook != null) {
                return http.Response(
                  jsonEncode(realBook),
                  200,
                  headers: jsonHeaders,
                );
              }
              return http.Response(
                buildFallbackBookJson(tokenId),
                200,
                headers: jsonHeaders,
              );
            }
            return http.Response('Not found', 404);
          });

          final binanceHttp = MockClient((request) async {
            final uri = request.url;
            if (uri.path == '/api/v3/ticker/price') {
              final symbol = uri.queryParameters['symbol'];
              if (symbol == 'BTCUSDT') {
                return http.Response(spotBtcFixture, 200);
              }
              if (symbol == 'ETHUSDT') {
                return http.Response(spotEthFixture, 200);
              }
            }
            if (uri.path == '/api/v3/klines') {
              final symbol = uri.queryParameters['symbol'];
              if (symbol == 'BTCUSDT') {
                return http.Response(klinesBtcFixture, 200);
              }
              if (symbol == 'ETHUSDT') {
                return http.Response(klinesEthFixture, 200);
              }
            }
            return http.Response('Not found', 404);
          });

          final polymarketClient = PolymarketClient(
            transport: HttpTransport(client: polyHttp, clock: clock),
            clock: clock,
          );
          final binanceClient = BinanceClient(
            transport: HttpTransport(client: binanceHttp, clock: clock),
            clock: clock,
          );

          return PolymarketScanner(
            polymarketProvider: polymarketClient,
            deribitProvider: deribitProvider,
            resolutionPriceProvider: binanceClient,
            clock: clock,
          );
        }

        final config = ScanConfig();
        final result1 = await buildScanner().scan(config);
        final result2 = await buildScanner().scan(config);

        expect(result1.scannedAtUtc, asOfUtc);
        expect(result1.rows, hasLength(9));
        expect(result1.rejectedMarkets, hasLength(1));
        expect(result1.rejectedMarkets.single.marketId, '9999991');
        expect(
          result1.sourcesUsed,
          containsAll(<String>[
            'polymarket:gamma',
            'polymarket:clob',
            'deribit:options',
            'binance:spot',
            'binance:klines',
          ]),
        );

        // Verify the real $52,000 BTC Nov 30 market loaded both independent
        // YES and NO CLOB fixture order books and failed closed on expiry
        // extrapolation (Deribit fixture ends Nov 30 08:00Z < Nov 30 17:00Z).
        final btc52k = result1.rows.firstWhere(
          (r) => r.contract.marketId == '7288606',
        );
        expect(btc52k.contract.asset, CryptoAsset.btc);
        expect(btc52k.contract.type, ContractType.expiryAbove);
        expect(btc52k.contract.strike, 52000.0);
        expect(btc52k.barrierState, BarrierState.notApplicable);
        expect(
          btc52k.qualityFlags,
          contains(QualityFlag.expiryOutsideDistribution),
        );
        expect(btc52k.yesOrderBook, isNotNull);
        expect(btc52k.noOrderBook, isNotNull);
        expect(btc52k.yesOrderBook!.bestAsk, closeTo(0.989, 1e-9));
        expect(btc52k.noOrderBook!.bestAsk, closeTo(0.015, 1e-9));
        expect(btc52k.yes, isNotNull);
        expect(btc52k.no, isNotNull);

        // Verify the bracketed Nov 29 $58,000 BTC terminal market was priced
        // against the real Deribit USDC fixture surface.
        final btcNov29 = result1.rows.firstWhere(
          (r) => r.contract.marketId == '7288699',
        );
        expect(btcNov29.contract.strike, 58000.0);
        expect(
          btcNov29.pricing,
          isNotNull,
          reason: 'flags=${btcNov29.qualityFlags}, '
              'diag=${btcNov29.diagnostics}, '
              'scanDiag=${result1.diagnostics}',
        );
        expect(btcNov29.pricing!.matchType, MatchType.interpolated);
        expect(btcNov29.pricing!.probabilityYes, inInclusiveRange(0.0, 1.0));
        expect(btcNov29.yes, isNotNull);
        expect(btcNov29.no, isNotNull);

        // Deterministic JSON serialization across independent runs.
        expect(
          jsonEncode(result1.toJson()),
          equals(jsonEncode(result2.toJson())),
        );
      },
    );
  });

  group('PolymarketScanner — orchestration & batching', () {
    test(
      'fetches one Deribit surface per asset, one grouped Binance candle '
      'window per asset reused across touch strikes, and independent YES/NO '
      'order books',
      () async {
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 26, 0);
        final clock = FixedClock(asOfUtc);

        // Two BTC touch markets with different strikes (reusing one grouped
        // Binance candle fetch) + one BTC terminal market + two ETH touch
        // markets.
        final btcTouch1 = _makeTouchRawMarket(
          id: 'btc-t1',
          conditionId: '0xbtc-t1',
          yesTokenId: 'btc-t1-yes',
          noTokenId: 'btc-t1-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 65000,
          startDateUtc: DateTime.utc(2026, 11, 1, 4, 0, 0),
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );
        final btcTouch2 = _makeTouchRawMarket(
          id: 'btc-t2',
          conditionId: '0xbtc-t2',
          yesTokenId: 'btc-t2-yes',
          noTokenId: 'btc-t2-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 70000,
          startDateUtc: DateTime.utc(2026, 11, 1, 4, 0, 0),
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );
        final btcTerm = _makeTerminalRawMarket(
          id: 'btc-term',
          conditionId: '0xbtc-term',
          yesTokenId: 'btc-term-yes',
          noTokenId: 'btc-term-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final ethTouch1 = _makeTouchRawMarket(
          id: 'eth-t1',
          conditionId: '0xeth-t1',
          yesTokenId: 'eth-t1-yes',
          noTokenId: 'eth-t1-no',
          assetName: 'Ethereum',
          pair: 'ETH/USDT',
          strike: 1950,
          startDateUtc: DateTime.utc(2026, 11, 1, 4, 0, 0),
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );
        final ethTouch2 = _makeTouchRawMarket(
          id: 'eth-t2',
          conditionId: '0xeth-t2',
          yesTokenId: 'eth-t2-yes',
          noTokenId: 'eth-t2-no',
          assetName: 'Ethereum',
          pair: 'ETH/USDT',
          strike: 2200,
          startDateUtc: DateTime.utc(2026, 11, 1, 4, 0, 0),
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );

        final allMarkets = [
          btcTouch1,
          btcTouch2,
          btcTerm,
          ethTouch1,
          ethTouch2
        ];
        final books = <String, OrderBookSnapshot>{};
        final fees = <String, FeeSchedule?>{};
        for (final m in allMarkets) {
          books[m.clobTokenIds[0]] = _makeBook(
            tokenId: m.clobTokenIds[0],
            timestampUtc: asOfUtc,
            askPrice: 0.30,
          );
          books[m.clobTokenIds[1]] = _makeBook(
            tokenId: m.clobTokenIds[1],
            timestampUtc: asOfUtc,
            askPrice: 0.72,
          );
          fees[m.conditionId] = FeeSchedule(
            feesEnabled: true,
            isZeroVerified: false,
            rate: 0.01,
            exponent: 1.0,
          );
        }

        final poly = _FakePolymarketProvider(
          markets: allMarkets,
          booksByTokenId: books,
          feesByConditionId: fees,
        );
        final deribit = _FakeDeribitProvider(
          surfaces: {
            CryptoAsset.btc: _makeSurface(
              asset: CryptoAsset.btc,
              observedAtUtc: asOfUtc,
              spotPrice: 59300,
              points: [
                ProbabilityPoint(strike: 55000, probabilityAbove: 0.85),
                ProbabilityPoint(strike: 60000, probabilityAbove: 0.48),
                ProbabilityPoint(strike: 65000, probabilityAbove: 0.22),
                ProbabilityPoint(strike: 70000, probabilityAbove: 0.10),
              ],
            ),
            CryptoAsset.eth: _makeSurface(
              asset: CryptoAsset.eth,
              observedAtUtc: asOfUtc,
              spotPrice: 1650,
              points: [
                ProbabilityPoint(strike: 1600, probabilityAbove: 0.65),
                ProbabilityPoint(strike: 1900, probabilityAbove: 0.30),
                ProbabilityPoint(strike: 2000, probabilityAbove: 0.20),
                ProbabilityPoint(strike: 2200, probabilityAbove: 0.08),
              ],
            ),
          },
        );
        final binance = _FakeResolutionPriceProvider(
          spots: {
            CryptoAsset.btc: 59302.0,
            CryptoAsset.eth: 1647.0,
          },
          candles: {
            CryptoAsset.btc: const <PriceCandle>[],
            CryptoAsset.eth: const <PriceCandle>[],
          },
        );

        final scanner = PolymarketScanner(
          polymarketProvider: poly,
          deribitProvider: deribit,
          resolutionPriceProvider: binance,
          clock: clock,
        );

        final result = await scanner.scan(ScanConfig());

        expect(result.rows, hasLength(5));
        // Exactly ONE Deribit surface fetch per active asset.
        expect(
          deribit.surfaceCalls.where((a) => a == CryptoAsset.btc),
          hasLength(1),
        );
        expect(
          deribit.surfaceCalls.where((a) => a == CryptoAsset.eth),
          hasLength(1),
        );
        // Exactly ONE spot fetch per active asset.
        expect(
          binance.spotCalls.where((a) => a == CryptoAsset.btc),
          hasLength(1),
        );
        expect(
          binance.spotCalls.where((a) => a == CryptoAsset.eth),
          hasLength(1),
        );
        // Exactly ONE grouped candle fetch per asset (reused across both touch
        // strikes of each asset).
        expect(
          binance.candleCalls.where((c) => c.asset == CryptoAsset.btc),
          hasLength(1),
        );
        expect(
          binance.candleCalls.where((c) => c.asset == CryptoAsset.eth),
          hasLength(1),
        );
        // Independent YES and NO order book fetches for every contract.
        expect(poly.orderBookCalls, hasLength(10));
        expect(
          poly.orderBookCalls.toSet(),
          equals(books.keys.toSet()),
        );
      },
    );

    test(
      'enforces bounded concurrency <= config.maxConcurrentHttpCalls',
      () async {
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 26, 0);
        final clock = FixedClock(asOfUtc);
        final tracker = _RecordingConcurrencyTracker();

        final markets = List<RawPolymarketMarket>.generate(
          6,
          (i) => _makeTerminalRawMarket(
            id: 'm-$i',
            conditionId: '0xcond-$i',
            yesTokenId: 'yes-$i',
            noTokenId: 'no-$i',
            assetName: 'Bitcoin',
            pair: 'BTC/USDT',
            strike: 56000 + i * 1000.0,
            dateLabel: 'November 30',
            endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
          ),
        );

        final books = <String, OrderBookSnapshot>{};
        final fees = <String, FeeSchedule?>{};
        for (final m in markets) {
          books[m.clobTokenIds[0]] = _makeBook(
            tokenId: m.clobTokenIds[0],
            timestampUtc: asOfUtc,
            askPrice: 0.40,
          );
          books[m.clobTokenIds[1]] = _makeBook(
            tokenId: m.clobTokenIds[1],
            timestampUtc: asOfUtc,
            askPrice: 0.62,
          );
          fees[m.conditionId] = FeeSchedule(
            feesEnabled: false,
            isZeroVerified: true,
          );
        }

        final scanner = PolymarketScanner(
          polymarketProvider: _FakePolymarketProvider(
            markets: markets,
            booksByTokenId: books,
            feesByConditionId: fees,
            delay: const Duration(milliseconds: 10),
            tracker: tracker,
          ),
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: asOfUtc,
                spotPrice: 59300,
                points: [
                  ProbabilityPoint(strike: 55000, probabilityAbove: 0.85),
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.50),
                  ProbabilityPoint(strike: 65000, probabilityAbove: 0.20),
                ],
              ),
            },
            delay: const Duration(milliseconds: 10),
            tracker: tracker,
          ),
          resolutionPriceProvider: _FakeResolutionPriceProvider(
            spots: {CryptoAsset.btc: 59300.0},
            delay: const Duration(milliseconds: 10),
            tracker: tracker,
          ),
          clock: clock,
        );

        final config = ScanConfig(maxConcurrentHttpCalls: 2);
        final result = await scanner.scan(config);

        expect(result.rows, hasLength(6));
        expect(tracker.maxObserved, lessThanOrEqualTo(2));
        expect(tracker.maxObserved, equals(2));
        expect(tracker.inFlight, equals(0));
      },
    );

    test(
      'isolates single market order-book failure without failing unrelated '
      'markets, and isolates per-asset surface failure',
      () async {
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 26, 0);
        final clock = FixedClock(asOfUtc);

        final mGood = _makeTerminalRawMarket(
          id: 'm-good',
          conditionId: '0xgood',
          yesTokenId: 'good-yes',
          noTokenId: 'good-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 58000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final mBrokenBook = _makeTerminalRawMarket(
          id: 'm-broken',
          conditionId: '0xbroken',
          yesTokenId: 'broken-yes',
          noTokenId: 'broken-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final mEthNoSurface = _makeTerminalRawMarket(
          id: 'm-eth',
          conditionId: '0xeth',
          yesTokenId: 'eth-yes',
          noTokenId: 'eth-no',
          assetName: 'Ethereum',
          pair: 'ETH/USDT',
          strike: 1700,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );

        final scanner = PolymarketScanner(
          polymarketProvider: _FakePolymarketProvider(
            markets: [mGood, mBrokenBook, mEthNoSurface],
            booksByTokenId: {
              'good-yes': _makeBook(
                tokenId: 'good-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.40,
              ),
              'good-no': _makeBook(
                tokenId: 'good-no',
                timestampUtc: asOfUtc,
                askPrice: 0.62,
              ),
              'eth-yes': _makeBook(
                tokenId: 'eth-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.45,
              ),
              'eth-no': _makeBook(
                tokenId: 'eth-no',
                timestampUtc: asOfUtc,
                askPrice: 0.57,
              ),
            },
            feesByConditionId: {
              '0xgood': FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xbroken': FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xeth': FeeSchedule(feesEnabled: false, isZeroVerified: true),
            },
            failingBookTokens: {'broken-yes', 'broken-no'},
          ),
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: asOfUtc,
                spotPrice: 59300,
                points: [
                  ProbabilityPoint(strike: 56000, probabilityAbove: 0.80),
                  ProbabilityPoint(strike: 58000, probabilityAbove: 0.70),
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.50),
                ],
              ),
            },
            failingAssets: {CryptoAsset.eth},
          ),
          resolutionPriceProvider: _FakeResolutionPriceProvider(
            spots: {
              CryptoAsset.btc: 59300.0,
              CryptoAsset.eth: 1650.0,
            },
          ),
          clock: clock,
        );

        final result = await scanner.scan(ScanConfig());

        expect(result.rows, hasLength(3));

        final goodRow =
            result.rows.firstWhere((r) => r.contract.conditionId == '0xgood');
        expect(goodRow.status, SignalStatus.researchSignal);
        expect(goodRow.yes!.bufferedGap, greaterThan(0.05));

        final brokenRow =
            result.rows.firstWhere((r) => r.contract.conditionId == '0xbroken');
        expect(brokenRow.status, SignalStatus.insufficientData);
        expect(brokenRow.yesOrderBook, isNull);
        expect(brokenRow.noOrderBook, isNull);
        expect(
          brokenRow.diagnostics.any((d) => d.contains('YES order book')),
          isTrue,
        );
        expect(
          brokenRow.diagnostics.any((d) => d.contains('NO order book')),
          isTrue,
        );

        final ethRow =
            result.rows.firstWhere((r) => r.contract.conditionId == '0xeth');
        expect(ethRow.status, SignalStatus.insufficientData);
        expect(ethRow.qualityFlags, contains(QualityFlag.missingOptionChain));
        expect(
          result.diagnostics.any((d) => d.contains('ETH')),
          isTrue,
        );
      },
    );

    test(
      'sorts rows deterministically: signals first, then best buffered gap '
      'descending, nulls last, tie-break by conditionId',
      () async {
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 26, 0);
        final clock = FixedClock(asOfUtc);

        // Exact expiry match at 2026-11-30 17:00 UTC to keep buffers clean
        // (terminal buffer = 0.03, zero fee).
        final expiryUtc = DateTime.utc(2026, 11, 30, 17, 0, 0);

        // 1. Signal (NO side has huge buffered gap: modelNo=0.70, ask=0.40 =>
        //    bufferedGap = 0.70 - 0.40 - 0.03 = 0.27)
        final mSigHigh = _makeTerminalRawMarket(
          id: 'sig-high',
          conditionId: '0xz-sig-high',
          yesTokenId: 'sh-yes',
          noTokenId: 'sh-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 62000,
          dateLabel: 'November 30',
          endDateUtc: expiryUtc,
        );
        // 2. Signal (YES side buffered gap: modelYes=0.70, ask=0.55 =>
        //    bufferedGap = 0.70 - 0.55 - 0.03 = 0.12)
        final mSigLow = _makeTerminalRawMarket(
          id: 'sig-low',
          conditionId: '0xa-sig-low',
          yesTokenId: 'sl-yes',
          noTokenId: 'sl-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 58000,
          dateLabel: 'November 30',
          endDateUtc: expiryUtc,
        );
        // 3. NoSignal (buffered gap = 0.01 < 0.05)
        final mNoSig = _makeTerminalRawMarket(
          id: 'no-sig',
          conditionId: '0xm-no-sig',
          yesTokenId: 'ns-yes',
          noTokenId: 'ns-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: expiryUtc,
        );
        // 4 & 5. Null buffered gaps (missing books) -> tie-break by conditionId
        final mNullB = _makeTerminalRawMarket(
          id: 'null-b',
          conditionId: '0xnull-b',
          yesTokenId: 'nb-yes',
          noTokenId: 'nb-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: expiryUtc,
        );
        final mNullA = _makeTerminalRawMarket(
          id: 'null-a',
          conditionId: '0xnull-a',
          yesTokenId: 'na-yes',
          noTokenId: 'na-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: expiryUtc,
        );

        final scanner = PolymarketScanner(
          polymarketProvider: _FakePolymarketProvider(
            // Deliberately unsorted input order.
            markets: [mNullB, mNoSig, mSigLow, mNullA, mSigHigh],
            booksByTokenId: {
              'sh-yes': _makeBook(
                tokenId: 'sh-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.65,
              ),
              'sh-no': _makeBook(
                tokenId: 'sh-no',
                timestampUtc: asOfUtc,
                askPrice: 0.40,
              ),
              'sl-yes': _makeBook(
                tokenId: 'sl-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.55,
              ),
              'sl-no': _makeBook(
                tokenId: 'sl-no',
                timestampUtc: asOfUtc,
                askPrice: 0.50,
              ),
              'ns-yes': _makeBook(
                tokenId: 'ns-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.46,
              ),
              'ns-no': _makeBook(
                tokenId: 'ns-no',
                timestampUtc: asOfUtc,
                askPrice: 0.55,
              ),
            },
            feesByConditionId: {
              '0xz-sig-high':
                  FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xa-sig-low':
                  FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xm-no-sig':
                  FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xnull-a': FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xnull-b': FeeSchedule(feesEnabled: false, isZeroVerified: true),
            },
            failingBookTokens: {'na-yes', 'na-no', 'nb-yes', 'nb-no'},
          ),
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: asOfUtc,
                spotPrice: 60000,
                expiry1Utc: expiryUtc,
                expiry2Utc: expiryUtc.add(const Duration(days: 2)),
                points: [
                  ProbabilityPoint(strike: 58000, probabilityAbove: 0.70),
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.50),
                  ProbabilityPoint(strike: 62000, probabilityAbove: 0.30),
                ],
              ),
            },
          ),
          resolutionPriceProvider: _FakeResolutionPriceProvider(
            spots: {CryptoAsset.btc: 60000.0},
          ),
          clock: clock,
        );

        final result = await scanner.scan(ScanConfig());

        expect(
          result.rows.map((r) => r.contract.conditionId).toList(),
          equals([
            '0xz-sig-high',
            '0xa-sig-low',
            '0xm-no-sig',
            '0xnull-a',
            '0xnull-b',
          ]),
        );
        expect(result.rows[0].status, SignalStatus.researchSignal);
        expect(result.rows[1].status, SignalStatus.researchSignal);
        expect(result.rows[2].status, SignalStatus.noSignal);
        expect(result.rows[3].status, SignalStatus.insufficientData);
        expect(result.rows[4].status, SignalStatus.insufficientData);
      },
    );

    test(
      'routes unsupported 5-minute markets, excluded assets, and out-of-horizon '
      'markets to rejectedMarkets and deduplicates conditionIds',
      () async {
        final asOfUtc = DateTime.utc(2026, 11, 28, 14, 26, 0);
        final clock = FixedClock(asOfUtc);

        final validBtc = _makeTerminalRawMarket(
          id: 'btc-ok',
          conditionId: '0xbtc-ok',
          yesTokenId: 'ok-yes',
          noTokenId: 'ok-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final duplicateBtc = _makeTerminalRawMarket(
          id: 'btc-dup',
          conditionId: '0xbtc-ok',
          yesTokenId: 'ok-yes',
          noTokenId: 'ok-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final fiveMin = _makeFiveMinuteMarket();
        final ethExcluded = _makeTerminalRawMarket(
          id: 'eth-excluded',
          conditionId: '0xeth-excluded',
          yesTokenId: 'eth-yes',
          noTokenId: 'eth-no',
          assetName: 'Ethereum',
          pair: 'ETH/USDT',
          strike: 1700,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );
        final tooFarOut = _makeTerminalRawMarket(
          id: 'btc-far',
          conditionId: '0xbtc-far',
          yesTokenId: 'far-yes',
          noTokenId: 'far-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'December 30',
          endDateUtc: DateTime.utc(2026, 12, 30, 17, 0, 0),
        );

        final scanner = PolymarketScanner(
          polymarketProvider: _FakePolymarketProvider(
            markets: [validBtc, duplicateBtc, fiveMin, ethExcluded, tooFarOut],
            booksByTokenId: {
              'ok-yes': _makeBook(
                tokenId: 'ok-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.45,
              ),
              'ok-no': _makeBook(
                tokenId: 'ok-no',
                timestampUtc: asOfUtc,
                askPrice: 0.56,
              ),
            },
            feesByConditionId: {
              '0xbtc-ok': FeeSchedule(feesEnabled: false, isZeroVerified: true),
            },
          ),
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: asOfUtc,
                spotPrice: 60000,
                points: [
                  ProbabilityPoint(strike: 58000, probabilityAbove: 0.70),
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.50),
                  ProbabilityPoint(strike: 62000, probabilityAbove: 0.30),
                ],
              ),
            },
          ),
          resolutionPriceProvider: _FakeResolutionPriceProvider(
            spots: {CryptoAsset.btc: 60000.0},
          ),
          clock: clock,
        );

        final result = await scanner.scan(
          ScanConfig(assets: const {CryptoAsset.btc}),
        );

        expect(result.rows, hasLength(1));
        expect(result.rows.single.contract.conditionId, '0xbtc-ok');

        final rejectedIds =
            result.rejectedMarkets.map((r) => r.marketId).toSet();
        expect(
          rejectedIds,
          containsAll(<String>['999001', 'eth-excluded', 'btc-far']),
        );
        expect(
          result.diagnostics.any((d) => d.contains('Duplicate market')),
          isTrue,
        );
      },
    );

    test(
      'caches market discovery within marketDiscoveryRefresh, supports '
      'forceRefreshMarkets, and serializes overlapping scans with monotonic '
      'scanGeneration',
      () async {
        final clock = _MutableClock(DateTime.utc(2026, 11, 28, 14, 26, 0));
        final gate = Completer<void>();
        var firstDiscoverEntered = false;

        final m = _makeTerminalRawMarket(
          id: 'btc-1',
          conditionId: '0xbtc-1',
          yesTokenId: 'y1',
          noTokenId: 'n1',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 60000,
          dateLabel: 'November 30',
          endDateUtc: DateTime.utc(2026, 11, 30, 17, 0, 0),
        );

        final poly = _FakePolymarketProvider(
          markets: [m],
          booksByTokenId: {
            'y1': _makeBook(
              tokenId: 'y1',
              timestampUtc: clock.nowUtc(),
              askPrice: 0.45,
            ),
            'n1': _makeBook(
              tokenId: 'n1',
              timestampUtc: clock.nowUtc(),
              askPrice: 0.56,
            ),
          },
          feesByConditionId: {
            '0xbtc-1': FeeSchedule(feesEnabled: false, isZeroVerified: true),
          },
          onDiscoverGate: () async {
            if (!firstDiscoverEntered) {
              firstDiscoverEntered = true;
              await gate.future;
            }
          },
        );

        final scanner = PolymarketScanner(
          polymarketProvider: poly,
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: clock.nowUtc(),
                spotPrice: 60000,
                points: [
                  ProbabilityPoint(strike: 58000, probabilityAbove: 0.70),
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.50),
                  ProbabilityPoint(strike: 62000, probabilityAbove: 0.30),
                ],
              ),
            },
          ),
          resolutionPriceProvider: _FakeResolutionPriceProvider(
            spots: {CryptoAsset.btc: 60000.0},
          ),
          clock: clock,
        );

        final config = ScanConfig(
          marketDiscoveryRefresh: const Duration(seconds: 300),
        );

        // Start two overlapping scans on the same scanner instance.
        final f1 = scanner.scan(config);
        final f2 = scanner.scan(config);

        // Let microtasks run so scan 1 enters discovery and blocks on gate.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(scanner.isScanInProgress, isTrue);
        expect(scanner.scanGeneration, equals(1));
        expect(poly.discoverCalls, equals(1));

        // Release scan 1; scan 2 should then run sequentially and hit cache.
        gate.complete();
        final results = await Future.wait([f1, f2]);
        expect(results, hasLength(2));
        expect(scanner.isScanInProgress, isFalse);
        expect(scanner.scanGeneration, equals(2));
        expect(poly.discoverCalls, equals(1));

        // Force refresh bypasses cache.
        await scanner.scan(config, forceRefreshMarkets: true);
        expect(scanner.scanGeneration, equals(3));
        expect(poly.discoverCalls, equals(2));

        // Advancing clock past marketDiscoveryRefresh refreshes cache.
        clock.advance(const Duration(seconds: 301));
        await scanner.scan(config);
        expect(scanner.scanGeneration, equals(4));
        expect(poly.discoverCalls, equals(3));
      },
    );

    test(
      'evaluates touch barrier hit and untouched states from shared asset '
      'candles',
      () async {
        final obsStart = DateTime.utc(2026, 11, 1, 4, 0, 0);
        final asOfUtc = DateTime.utc(2026, 11, 1, 4, 5, 0);
        final clock = FixedClock(asOfUtc);

        final hitMarket = _makeTouchRawMarket(
          id: 'touch-hit',
          conditionId: '0xtouch-hit',
          yesTokenId: 'th-yes',
          noTokenId: 'th-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 61000,
          startDateUtc: obsStart,
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );
        final untouchedMarket = _makeTouchRawMarket(
          id: 'touch-open',
          conditionId: '0xtouch-open',
          yesTokenId: 'to-yes',
          noTokenId: 'to-no',
          assetName: 'Bitcoin',
          pair: 'BTC/USDT',
          strike: 65000,
          startDateUtc: obsStart,
          endDateUtc: DateTime.utc(2026, 12, 1, 5, 0, 0),
        );

        final sharedCandles = _buildContinuousCandles(
          startUtc: obsStart,
          endUtc: asOfUtc,
          open: 60000,
          high: 61500, // Hits 61000, does NOT hit 65000
          low: 59500,
          close: 60200,
        );

        final binance = _FakeResolutionPriceProvider(
          spots: {CryptoAsset.btc: 60200.0},
          candles: {CryptoAsset.btc: sharedCandles},
        );

        final scanner = PolymarketScanner(
          polymarketProvider: _FakePolymarketProvider(
            markets: [hitMarket, untouchedMarket],
            booksByTokenId: {
              'th-yes': _makeBook(
                tokenId: 'th-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.99,
              ),
              'th-no': _makeBook(
                tokenId: 'th-no',
                timestampUtc: asOfUtc,
                askPrice: 0.02,
              ),
              'to-yes': _makeBook(
                tokenId: 'to-yes',
                timestampUtc: asOfUtc,
                askPrice: 0.15,
              ),
              'to-no': _makeBook(
                tokenId: 'to-no',
                timestampUtc: asOfUtc,
                askPrice: 0.86,
              ),
            },
            feesByConditionId: {
              '0xtouch-hit':
                  FeeSchedule(feesEnabled: false, isZeroVerified: true),
              '0xtouch-open':
                  FeeSchedule(feesEnabled: false, isZeroVerified: true),
            },
          ),
          deribitProvider: _FakeDeribitProvider(
            surfaces: {
              CryptoAsset.btc: _makeSurface(
                asset: CryptoAsset.btc,
                observedAtUtc: asOfUtc,
                spotPrice: 60200,
                expiry1Utc: DateTime.utc(2026, 11, 30, 8, 0, 0),
                expiry2Utc: DateTime.utc(2026, 12, 2, 8, 0, 0),
                points: [
                  ProbabilityPoint(strike: 60000, probabilityAbove: 0.55),
                  ProbabilityPoint(strike: 65000, probabilityAbove: 0.25),
                  ProbabilityPoint(strike: 70000, probabilityAbove: 0.10),
                ],
              ),
            },
          ),
          resolutionPriceProvider: binance,
          clock: clock,
        );

        final result = await scanner.scan(
          ScanConfig(maxContractDte: const Duration(days: 35)),
        );

        expect(binance.candleCalls, hasLength(1));
        final hitRow = result.rows
            .firstWhere((r) => r.contract.conditionId == '0xtouch-hit');
        final openRow = result.rows
            .firstWhere((r) => r.contract.conditionId == '0xtouch-open');

        expect(hitRow.barrierState, BarrierState.alreadyHit);
        expect(hitRow.status, SignalStatus.alreadyResolved);
        expect(openRow.barrierState, BarrierState.untouched);
        expect(openRow.pricing, isNotNull);
        expect(openRow.pricing!.probabilityYes, closeTo(0.50, 1e-9));
        expect(openRow.status, SignalStatus.researchSignal);
      },
    );
  });
}
