import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:options_tools/screener/contracts/barrier_state_service.dart';
import 'package:options_tools/screener/data/binance_client.dart';
import 'package:options_tools/screener/data/http_transport.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/providers.dart';
import 'package:test/test.dart';

class _MutableClock implements Clock {
  DateTime _nowUtc;

  _MutableClock(DateTime initialUtc) : _nowUtc = initialUtc.toUtc();

  void setNow(DateTime nextUtc) {
    _nowUtc = nextUtc.toUtc();
  }

  @override
  DateTime nowUtc() => _nowUtc;
}

String _readFixture(String relativePath) =>
    File('test/screener/fixtures/binance/$relativePath').readAsStringSync();

List<Object?> _klineJson({
  required int openMs,
  required double open,
  required double high,
  required double low,
  required double close,
  double volume = 10.0,
  int? closeMs,
}) =>
    <Object?>[
      openMs,
      open.toStringAsFixed(2),
      high.toStringAsFixed(2),
      low.toStringAsFixed(2),
      close.toStringAsFixed(2),
      volume.toStringAsFixed(4),
      closeMs ?? (openMs + 59999),
      '0',
      1,
      '0',
      '0',
      '0',
    ];

PriceCandle _candle({
  required int openMs,
  required double open,
  required double high,
  required double low,
  required double close,
  double volume = 5.0,
  int? closeMs,
}) =>
    PriceCandle(
      openTimeUtc: DateTime.fromMillisecondsSinceEpoch(openMs, isUtc: true),
      closeTimeUtc: DateTime.fromMillisecondsSinceEpoch(
        closeMs ?? (openMs + 59999),
        isUtc: true,
      ),
      open: open,
      high: high,
      low: low,
      close: close,
      volume: volume,
    );

CryptoContract _touchContract({
  String conditionId = 'cond-touch-1',
  CryptoAsset asset = CryptoAsset.btc,
  required ContractType type,
  required ComparisonOperator comparison,
  required double strike,
  required DateTime observationStartUtc,
  required DateTime expiryUtc,
}) =>
    CryptoContract(
      marketId: 'mkt-$conditionId',
      conditionId: conditionId,
      yesTokenId: 'yes-$conditionId',
      noTokenId: 'no-$conditionId',
      marketSlug: 'slug-$conditionId',
      question: 'Will ${asset.symbol} touch $strike?',
      resolutionRules: 'Binance 1m ${asset.binanceSymbol}',
      resolutionSource: 'Binance',
      asset: asset,
      type: type,
      comparison: comparison,
      strike: strike,
      observationStartUtc: observationStartUtc,
      expiryUtc: expiryUtc,
      resolutionSymbol: asset.binanceSymbol,
      observationInterval: '1m',
    );

CryptoContract _expiryContract({
  String conditionId = 'cond-exp-1',
  ContractType type = ContractType.expiryAbove,
  double strike = 60000.0,
  required DateTime expiryUtc,
}) =>
    CryptoContract(
      marketId: 'mkt-$conditionId',
      conditionId: conditionId,
      yesTokenId: 'yes-$conditionId',
      noTokenId: 'no-$conditionId',
      marketSlug: 'slug-$conditionId',
      question: 'Will BTC be above $strike?',
      resolutionRules: 'Binance 1m BTCUSDT close',
      resolutionSource: 'Binance',
      asset: CryptoAsset.btc,
      type: type,
      comparison: type == ContractType.expiryAbove
          ? ComparisonOperator.greaterThanOrEqual
          : ComparisonOperator.lessThanOrEqual,
      strike: strike,
      expiryUtc: expiryUtc,
      resolutionSymbol: 'BTCUSDT',
      observationInterval: '1m',
    );

void main() {
  group('BinanceClient', () {
    test('parses real BTC and ETH spot fixtures', () async {
      final btcSpotJson = _readFixture('spot_BTCUSDT.json');
      final ethSpotJson = _readFixture('spot_ETHUSDT.json');
      final requestedUris = <Uri>[];

      final mockClient = MockClient((request) async {
        requestedUris.add(request.url);
        if (request.url.path == '/api/v3/ticker/price') {
          final symbol = request.url.queryParameters['symbol'];
          if (symbol == 'BTCUSDT') {
            return http.Response(btcSpotJson, 200);
          }
          if (symbol == 'ETHUSDT') {
            return http.Response(ethSpotJson, 200);
          }
        }
        return http.Response('not found', 404);
      });

      final transport = HttpTransport(
        client: mockClient,
        delay: (_) async {},
      );
      final client = BinanceClient(transport: transport);

      final btcPrice = await client.getSpotPrice(CryptoAsset.btc);
      final ethPrice = await client.getSpotPrice(CryptoAsset.eth);

      expect(btcPrice, closeTo(59302.12, 1e-9));
      expect(ethPrice, closeTo(1647.26, 1e-9));
      expect(
        requestedUris.map((u) => u.toString()),
        equals(<String>[
          'https://data-api.binance.vision/api/v3/ticker/price?symbol=BTCUSDT',
          'https://data-api.binance.vision/api/v3/ticker/price?symbol=ETHUSDT',
        ]),
      );
    });

    test('rejects malformed or non-positive spot payloads', () async {
      final responses = <String>[
        '{"symbol": "BTCUSDT", "price": "0.0"}',
        '{"symbol": "BTCUSDT", "price": "-100.5"}',
        '{"symbol": "BTCUSDT", "price": "NaN"}',
        '{"symbol": "ETHUSDT", "price": "59302.12"}',
        '{"symbol": "BTCUSDT"}',
      ];
      var index = 0;

      final mockClient = MockClient((_) async {
        final body = responses[index++];
        return http.Response(body, 200);
      });

      final client = BinanceClient(
        transport: HttpTransport(client: mockClient, delay: (_) async {}),
      );

      for (var i = 0; i < responses.length; i++) {
        await expectLater(
          client.getSpotPrice(CryptoAsset.btc),
          throwsA(isA<BinanceClientException>()),
        );
      }
    });

    test('parses real 1m klines fixtures and excludes incomplete candles',
        () async {
      final btcKlinesJson = _readFixture('klines_BTCUSDT_1m.json');
      final ethKlinesJson = _readFixture('klines_ETHUSDT_1m.json');

      // Fixture candles span openTime 1795875420000 .. 1795875960000
      // with last closeTime = 1795876019999.
      // Set clock to 1795875960000 (right when candle #9 opens, so candle #8
      // with closeTime 1795875959999 is complete, and candle #9 with closeTime
      // 1795876019999 is incomplete and must be excluded).
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(1795875960000, isUtc: true),
      );

      final mockClient = MockClient((request) async {
        final symbol = request.url.queryParameters['symbol'];
        if (symbol == 'BTCUSDT') {
          return http.Response(btcKlinesJson, 200);
        }
        if (symbol == 'ETHUSDT') {
          return http.Response(ethKlinesJson, 200);
        }
        return http.Response('[]', 200);
      });

      final client = BinanceClient(
        transport: HttpTransport(client: mockClient, delay: (_) async {}),
        clock: clock,
      );

      final startUtc =
          DateTime.fromMillisecondsSinceEpoch(1795875420000, isUtc: true);
      final endUtc =
          DateTime.fromMillisecondsSinceEpoch(1795876020000, isUtc: true);

      final btcCandles = await client.getCandles(
        CryptoAsset.btc,
        startUtc,
        endUtc,
      );
      final ethCandles = await client.getCandles(
        CryptoAsset.eth,
        startUtc,
        endUtc,
      );

      expect(btcCandles, hasLength(9));
      expect(btcCandles.first.openTimeUtc.millisecondsSinceEpoch,
          equals(1795875420000));
      expect(btcCandles.first.open, closeTo(59201.47, 1e-9));
      expect(btcCandles.first.low, closeTo(59176.28, 1e-9));
      expect(btcCandles.last.openTimeUtc.millisecondsSinceEpoch,
          equals(1795875900000));
      expect(btcCandles.last.closeTimeUtc.millisecondsSinceEpoch,
          equals(1795875959999));

      expect(ethCandles, hasLength(9));
      expect(ethCandles.first.open, closeTo(1645.09, 1e-9));
      expect(ethCandles.last.close, closeTo(1648.0, 1e-9));

      // Advance clock past candle #9 closeTime (1795876019999) and verify all
      // 10 candles are returned.
      clock.setNow(
        DateTime.fromMillisecondsSinceEpoch(1795876020000, isUtc: true),
      );
      final allBtcCandles = await client.getCandles(
        CryptoAsset.btc,
        startUtc,
        endUtc,
      );
      expect(allBtcCandles, hasLength(10));
      expect(allBtcCandles.last.high, closeTo(59315.37, 1e-9));
    });

    test('paginates across >1000 1m candles (2500 candles across 3 pages)',
        () async {
      const baseOpenMs = 1795800000000; // divisible by 60000
      const totalCandles = 2500;
      final allKlines = List<List<Object?>>.generate(
        totalCandles,
        (i) => _klineJson(
          openMs: baseOpenMs + i * 60000,
          open: 60000.0 + i * 0.1,
          high: 60010.0 + i * 0.1,
          low: 59990.0 + i * 0.1,
          close: 60005.0 + i * 0.1,
        ),
      );

      final requests = <Uri>[];
      final mockClient = MockClient((request) async {
        requests.add(request.url);
        expect(request.url.path, equals('/api/v3/klines'));
        expect(request.url.queryParameters['symbol'], equals('BTCUSDT'));
        expect(request.url.queryParameters['interval'], equals('1m'));
        expect(request.url.queryParameters['limit'], equals('1000'));

        final reqStart = int.parse(request.url.queryParameters['startTime']!);
        final reqEnd = int.parse(request.url.queryParameters['endTime']!);
        final page = allKlines
            .where((k) {
              final openMs = k[0] as int;
              return openMs >= reqStart && openMs <= reqEnd;
            })
            .take(1000)
            .toList();
        return http.Response(jsonEncode(page), 200);
      });

      final startUtc =
          DateTime.fromMillisecondsSinceEpoch(baseOpenMs, isUtc: true);
      final endUtc = DateTime.fromMillisecondsSinceEpoch(
        baseOpenMs + totalCandles * 60000,
        isUtc: true,
      );

      final client = BinanceClient(
        transport: HttpTransport(client: mockClient, delay: (_) async {}),
        clock: FixedClock(endUtc.add(const Duration(minutes: 5))),
      );

      final candles = await client.getCandles(
        CryptoAsset.btc,
        startUtc,
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + (totalCandles - 1) * 60000 + 59999,
          isUtc: true,
        ),
      );

      expect(requests, hasLength(3));
      expect(candles, hasLength(totalCandles));
      expect(
          candles.first.openTimeUtc.millisecondsSinceEpoch, equals(baseOpenMs));
      expect(
        candles.last.openTimeUtc.millisecondsSinceEpoch,
        equals(baseOpenMs + (totalCandles - 1) * 60000),
      );
      for (var i = 1; i < candles.length; i++) {
        expect(
          candles[i].openTimeUtc.millisecondsSinceEpoch -
              candles[i - 1].openTimeUtc.millisecondsSinceEpoch,
          equals(60000),
        );
      }
    });

    test('reuses shared cache and fetches only incremental tail ranges',
        () async {
      const baseOpenMs = 1795875420000; // divisible by 60000
      final allKlines = List<List<Object?>>.generate(
        20,
        (i) => _klineJson(
          openMs: baseOpenMs + i * 60000,
          open: 60000.0 + i,
          high: 60050.0 + i,
          low: 59950.0 + i,
          close: 60010.0 + i,
        ),
      );

      final requests = <Uri>[];
      final mockClient = MockClient((request) async {
        requests.add(request.url);
        final reqStart = int.parse(request.url.queryParameters['startTime']!);
        final reqEnd = int.parse(request.url.queryParameters['endTime']!);
        final page = allKlines.where((k) {
          final openMs = k[0] as int;
          return openMs >= reqStart && openMs <= reqEnd;
        }).toList();
        return http.Response(jsonEncode(page), 200);
      });

      // Initially 10 candles completed (indices 0..9).
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 10 * 60000,
          isUtc: true,
        ),
      );

      final client = BinanceClient(
        transport: HttpTransport(client: mockClient, delay: (_) async {}),
        clock: clock,
      );

      final startUtc =
          DateTime.fromMillisecondsSinceEpoch(baseOpenMs, isUtc: true);
      final initialEndUtc = DateTime.fromMillisecondsSinceEpoch(
        baseOpenMs + 10 * 60000,
        isUtc: true,
      );

      // Call 1: fetches indices 0..9 (1 HTTP request).
      final first =
          await client.getCandles(CryptoAsset.btc, startUtc, initialEndUtc);
      expect(first, hasLength(10));
      expect(requests, hasLength(1));

      // Call 2: overlapping sub-window [index 2 .. index 7] -> 0 HTTP requests.
      final sub = await client.getCandles(
        CryptoAsset.btc,
        DateTime.fromMillisecondsSinceEpoch(baseOpenMs + 2 * 60000,
            isUtc: true),
        DateTime.fromMillisecondsSinceEpoch(baseOpenMs + 8 * 60000,
            isUtc: true),
      );
      expect(sub, hasLength(6));
      expect(requests, hasLength(1));

      // Call 3: same window while still inside minute 10 (no new completed
      // candle yet) -> 0 HTTP requests.
      clock.setNow(
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 10 * 60000 + 30000,
          isUtc: true,
        ),
      );
      final sameWindow = await client.getCandles(
        CryptoAsset.btc,
        startUtc,
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 15 * 60000,
          isUtc: true,
        ),
      );
      expect(sameWindow, hasLength(10));
      expect(requests, hasLength(1));

      // Call 4: advance clock by 3 minutes (indices 10..12 now completed) ->
      // only 1 incremental tail request starting at index 10!
      clock.setNow(
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 13 * 60000,
          isUtc: true,
        ),
      );
      final extended = await client.getCandles(
        CryptoAsset.btc,
        startUtc,
        DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 15 * 60000,
          isUtc: true,
        ),
      );
      expect(extended, hasLength(13));
      expect(requests, hasLength(2));
      expect(
        int.parse(requests.last.queryParameters['startTime']!),
        equals(baseOpenMs + 10 * 60000),
      );
      expect(
        int.parse(requests.last.queryParameters['endTime']!),
        equals(baseOpenMs + 12 * 60000),
      );
    });

    test('rejects out-of-order and duplicate conflicting klines', () async {
      const baseOpenMs = 1795875420000;
      final outOfOrder = <List<Object?>>[
        _klineJson(
          openMs: baseOpenMs + 60000,
          open: 60000,
          high: 60100,
          low: 59900,
          close: 60050,
        ),
        _klineJson(
          openMs: baseOpenMs,
          open: 60000,
          high: 60100,
          low: 59900,
          close: 60050,
        ),
      ];

      final duplicateConflicting = <List<Object?>>[
        _klineJson(
          openMs: baseOpenMs,
          open: 60000,
          high: 60100,
          low: 59900,
          close: 60050,
        ),
        _klineJson(
          openMs: baseOpenMs,
          open: 60000,
          high: 60250,
          low: 59900,
          close: 60050,
        ),
      ];

      final startUtc =
          DateTime.fromMillisecondsSinceEpoch(baseOpenMs, isUtc: true);
      final endUtc = DateTime.fromMillisecondsSinceEpoch(
        baseOpenMs + 2 * 60000,
        isUtc: true,
      );
      final clock = FixedClock(endUtc.add(const Duration(minutes: 1)));

      final outOfOrderClient = BinanceClient(
        transport: HttpTransport(
          client: MockClient(
            (_) async => http.Response(jsonEncode(outOfOrder), 200),
          ),
          delay: (_) async {},
        ),
        clock: clock,
      );
      await expectLater(
        outOfOrderClient.getCandles(CryptoAsset.btc, startUtc, endUtc),
        throwsA(isA<BinanceClientException>()),
      );

      final conflictClient = BinanceClient(
        transport: HttpTransport(
          client: MockClient(
            (_) async => http.Response(jsonEncode(duplicateConflicting), 200),
          ),
          delay: (_) async {},
        ),
        clock: clock,
      );
      await expectLater(
        conflictClient.getCandles(CryptoAsset.btc, startUtc, endUtc),
        throwsA(isA<BinanceClientException>()),
      );
    });
  });

  group('BarrierStateService', () {
    const baseOpenMs = 1795875420000; // aligned to minute boundary
    final obsStart =
        DateTime.fromMillisecondsSinceEpoch(baseOpenMs, isUtc: true);
    final expiryUtc = DateTime.fromMillisecondsSinceEpoch(
      baseOpenMs + 5 * 60000,
      isUtc: true,
    );
    final asOfAfterWindow = expiryUtc;

    List<PriceCandle> fiveContiguousCandles({
      double peakHigh = 60000.0,
      double troughLow = 58000.0,
    }) =>
        <PriceCandle>[
          _candle(
            openMs: baseOpenMs,
            open: 59000,
            high: 59200,
            low: 58900,
            close: 59100,
          ),
          _candle(
            openMs: baseOpenMs + 60000,
            open: 59100,
            high: 59400,
            low: troughLow,
            close: 59000,
          ),
          _candle(
            openMs: baseOpenMs + 2 * 60000,
            open: 59000,
            high: peakHigh,
            low: 58950,
            close: 59500,
          ),
          _candle(
            openMs: baseOpenMs + 3 * 60000,
            open: 59500,
            high: 59600,
            low: 59200,
            close: 59300,
          ),
          _candle(
            openMs: baseOpenMs + 4 * 60000,
            open: 59300,
            high: 59400,
            low: 59100,
            close: 59200,
          ),
        ];

    test('returns notApplicable for non-touch contracts', () {
      final service = BarrierStateService();
      final above = _expiryContract(
        type: ContractType.expiryAbove,
        expiryUtc: expiryUtc,
      );
      final below = _expiryContract(
        conditionId: 'cond-exp-2',
        type: ContractType.expiryBelow,
        expiryUtc: expiryUtc,
      );

      expect(
        service
            .evaluate(
              contract: above,
              candles: const <PriceCandle>[],
              asOfUtc: asOfAfterWindow,
            )
            .state,
        equals(BarrierState.notApplicable),
      );
      expect(
        service
            .evaluate(
              contract: below,
              candles: const <PriceCandle>[],
              asOfUtc: asOfAfterWindow,
            )
            .state,
        equals(BarrierState.notApplicable),
      );
    });

    test('enforces exact touch semantics (>= vs > on touchUp)', () {
      final candles = fiveContiguousCandles(peakHigh: 60000.0);

      final gteContract = _touchContract(
        conditionId: 'up-gte',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 60000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );
      final gtContract = _touchContract(
        conditionId: 'up-gt',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThan,
        strike: 60000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final gteEval = service.evaluate(
        contract: gteContract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );
      final gtEval = service.evaluate(
        contract: gtContract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );

      expect(gteEval.state, equals(BarrierState.alreadyHit));
      expect(gteEval.observedExtreme, equals(60000.0));
      expect(
        gteEval.hitAtUtc,
        equals(DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 2 * 60000,
          isUtc: true,
        )),
      );
      expect(gteEval.qualityFlags, isEmpty);

      expect(gtEval.state, equals(BarrierState.untouched));
      expect(gtEval.observedExtreme, equals(60000.0));
      expect(gtEval.hitAtUtc, isNull);
      expect(gtEval.qualityFlags, isEmpty);
    });

    test('enforces exact touch semantics (<= vs < on touchDown)', () {
      final candles = fiveContiguousCandles(troughLow: 58000.0);

      final lteContract = _touchContract(
        conditionId: 'down-lte',
        type: ContractType.touchDown,
        comparison: ComparisonOperator.lessThanOrEqual,
        strike: 58000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );
      final ltContract = _touchContract(
        conditionId: 'down-lt',
        type: ContractType.touchDown,
        comparison: ComparisonOperator.lessThan,
        strike: 58000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final lteEval = service.evaluate(
        contract: lteContract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );
      final ltEval = service.evaluate(
        contract: ltContract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );

      expect(lteEval.state, equals(BarrierState.alreadyHit));
      expect(lteEval.observedExtreme, equals(58000.0));
      expect(
        lteEval.hitAtUtc,
        equals(DateTime.fromMillisecondsSinceEpoch(
          baseOpenMs + 60000,
          isUtc: true,
        )),
      );

      expect(ltEval.state, equals(BarrierState.untouched));
      expect(ltEval.observedExtreme, equals(58000.0));
      expect(ltEval.hitAtUtc, isNull);
    });

    test('ignores barrier hits outside [observationStartUtc, expiryUtc]', () {
      final beforeWindowHit = _candle(
        openMs: baseOpenMs - 60000,
        open: 59000,
        high: 70000,
        low: 50000,
        close: 59000,
      );
      final afterExpiryHit = _candle(
        openMs: baseOpenMs + 5 * 60000,
        open: 59000,
        high: 70000,
        low: 50000,
        close: 59000,
      );
      final candles = <PriceCandle>[
        beforeWindowHit,
        ...fiveContiguousCandles(peakHigh: 59800.0, troughLow: 58500.0),
        afterExpiryHit,
      ];

      final upContract = _touchContract(
        conditionId: 'window-up',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 65000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );
      final downContract = _touchContract(
        conditionId: 'window-down',
        type: ContractType.touchDown,
        comparison: ComparisonOperator.lessThanOrEqual,
        strike: 55000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final upEval = service.evaluate(
        contract: upContract,
        candles: candles,
        asOfUtc: expiryUtc.add(const Duration(minutes: 10)),
      );
      final downEval = service.evaluate(
        contract: downContract,
        candles: candles,
        asOfUtc: expiryUtc.add(const Duration(minutes: 10)),
      );

      expect(upEval.state, equals(BarrierState.untouched));
      expect(upEval.evaluatedCandleCount, equals(5));
      expect(downEval.state, equals(BarrierState.untouched));
      expect(downEval.evaluatedCandleCount, equals(5));
    });

    test('returns unknown + incompletePriceHistory on missing minute gap', () {
      final candles = fiveContiguousCandles(peakHigh: 59800.0)
        ..removeAt(2); // Drop minute index 2.

      final contract = _touchContract(
        conditionId: 'gap-contract',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 65000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final result = service.evaluate(
        contract: contract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );

      expect(result.state, equals(BarrierState.unknown));
      expect(
        result.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );
    });

    test('returns unknown + incompletePriceHistory on missing start/end', () {
      final missingStart = fiveContiguousCandles(peakHigh: 59800.0)
        ..removeAt(0);
      final missingEnd = fiveContiguousCandles(peakHigh: 59800.0)..removeLast();

      final contract = _touchContract(
        conditionId: 'coverage-contract',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 65000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final startResult = service.evaluate(
        contract: contract,
        candles: missingStart,
        asOfUtc: asOfAfterWindow,
      );
      final endResult = service.evaluate(
        contract: contract,
        candles: missingEnd,
        asOfUtc: asOfAfterWindow,
      );

      expect(startResult.state, equals(BarrierState.unknown));
      expect(
        startResult.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );
      expect(endResult.state, equals(BarrierState.unknown));
      expect(
        endResult.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );
    });

    test(
        'returns unknown + incompletePriceHistory on duplicate conflicting candle',
        () {
      final candles = fiveContiguousCandles(peakHigh: 59800.0)
        ..add(
          _candle(
            openMs: baseOpenMs + 60000,
            open: 59100,
            high: 59999, // Conflicts with 59400 at index 1.
            low: 58000,
            close: 59000,
          ),
        );

      final contract = _touchContract(
        conditionId: 'dup-conflict',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 65000.0,
        observationStartUtc: obsStart,
        expiryUtc: expiryUtc,
      );

      final service = BarrierStateService();
      final result = service.evaluate(
        contract: contract,
        candles: candles,
        asOfUtc: asOfAfterWindow,
      );

      expect(result.state, equals(BarrierState.unknown));
      expect(
        result.qualityFlags,
        contains(QualityFlag.incompletePriceHistory),
      );
    });

    test('persists verified alreadyHit without re-fetching from provider',
        () async {
      final btcKlinesJson = _readFixture('klines_BTCUSDT_1m.json');
      var httpCalls = 0;

      final mockClient = MockClient((request) async {
        httpCalls++;
        return http.Response(btcKlinesJson, 200);
      });

      final fixtureStart =
          DateTime.fromMillisecondsSinceEpoch(1795875420000, isUtc: true);
      final fixtureEnd =
          DateTime.fromMillisecondsSinceEpoch(1795876020000, isUtc: true);

      final binanceClient = BinanceClient(
        transport: HttpTransport(client: mockClient, delay: (_) async {}),
        clock: FixedClock(fixtureEnd),
      );

      // In klines_BTCUSDT_1m.json, candle #9 reaches high 59315.37.
      final contract = _touchContract(
        conditionId: 'persisted-hit-1',
        type: ContractType.touchUp,
        comparison: ComparisonOperator.greaterThanOrEqual,
        strike: 59315.0,
        observationStartUtc: fixtureStart,
        expiryUtc: fixtureEnd,
      );

      final service = BarrierStateService();

      // First evaluation fetches candles and verifies the hit.
      final firstEval = await service.evaluateWithProvider(
        contract: contract,
        priceProvider: binanceClient,
        asOfUtc: fixtureEnd,
      );
      expect(firstEval.state, equals(BarrierState.alreadyHit));
      expect(firstEval.observedExtreme, closeTo(59315.37, 1e-9));
      expect(service.isVerifiedHit(contract.conditionId), isTrue);
      expect(httpCalls, equals(1));

      // Clear BinanceClient cache to prove BarrierStateService does NOT call
      // the provider again once verified hit.
      binanceClient.clearCache();

      final secondEval = await service.evaluateWithProvider(
        contract: contract,
        priceProvider: binanceClient,
        asOfUtc: fixtureEnd.add(const Duration(minutes: 5)),
      );
      expect(secondEval.state, equals(BarrierState.alreadyHit));
      expect(httpCalls, equals(1));

      // Even synchronous evaluate with empty candles preserves verified hit.
      final thirdEval = service.evaluate(
        contract: contract,
        candles: const <PriceCandle>[],
        asOfUtc: fixtureEnd,
      );
      expect(thirdEval.state, equals(BarrierState.alreadyHit));
    });
  });
}
