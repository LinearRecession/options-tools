import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:options_tools/data/deribit.dart';
import 'package:options_tools/screener/data/deribit_provider.dart';
import 'package:options_tools/screener/models.dart';
import 'package:options_tools/screener/providers.dart';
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

class _FakeHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) _handler;

  _FakeHttpClient(this._handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(response.body)),
      response.statusCode,
      request: request,
      headers: response.headers,
    );
  }
}

Map<String, dynamic> _makeInstrument({
  required String name,
  String baseCurrency = 'BTC',
  String quoteCurrency = 'USDC',
  String settlementCurrency = 'USDC',
  String counterCurrency = 'USDC',
  String instrumentType = 'linear',
  String kind = 'option',
  bool isActive = true,
  String state = 'open',
  required String optionType,
  required double strike,
  double? contractSize = 1.0,
  double? minTradeAmount = 0.01,
  required int expirationTimestampMs,
}) =>
    {
      'instrument_name': name,
      'base_currency': baseCurrency,
      'quote_currency': quoteCurrency,
      'settlement_currency': settlementCurrency,
      'counter_currency': counterCurrency,
      'instrument_type': instrumentType,
      'kind': kind,
      'is_active': isActive,
      'state': state,
      'option_type': optionType,
      'strike': strike,
      if (contractSize != null) 'contract_size': contractSize,
      if (minTradeAmount != null) 'min_trade_amount': minTradeAmount,
      'expiration_timestamp': expirationTimestampMs,
    };

Map<String, dynamic> _makeBookEntry({
  required String name,
  String baseCurrency = 'BTC',
  String quoteCurrency = 'USDC',
  double? bidPrice,
  double? askPrice,
  double? underlyingPrice = 60000.0,
  double? estimatedDeliveryPrice,
  int? creationTimestampMs = 1795875993000,
}) =>
    {
      'instrument_name': name,
      'base_currency': baseCurrency,
      'quote_currency': quoteCurrency,
      if (bidPrice != null) 'bid_price': bidPrice,
      if (askPrice != null) 'ask_price': askPrice,
      if (underlyingPrice != null) 'underlying_price': underlyingPrice,
      if (estimatedDeliveryPrice != null)
        'estimated_delivery_price': estimatedDeliveryPrice,
      if (creationTimestampMs != null)
        'creation_timestamp': creationTimestampMs,
    };

/// Builds a synthetic linear USDC call/put chain around [spot] with monotonic
/// convex option prices yielding >= 3 valid probability points per expiry.
({List<Map<String, dynamic>> instruments, List<Map<String, dynamic>> books})
    _buildSyntheticChain({
  required String baseCurrency,
  required String dateTag,
  required DateTime expiryUtc,
  required double spot,
  required List<({double strike, double callMid, double putMid})> rows,
  double contractSize = 1.0,
  double spreadRatio = 0.02,
  int creationTimestampMs = 1795875993000,
}) {
  final instruments = <Map<String, dynamic>>[];
  final books = <Map<String, dynamic>>[];
  final expMs = expiryUtc.toUtc().millisecondsSinceEpoch;

  for (final row in rows) {
    final callHalf =
        (row.callMid * spreadRatio / 2.0).clamp(0.1, row.callMid * 0.25);
    final putHalf =
        (row.putMid * spreadRatio / 2.0).clamp(0.1, row.putMid * 0.25);
    final strikeLabel = row.strike == row.strike.truncateToDouble()
        ? row.strike.toInt().toString()
        : row.strike.toString();
    final callName = '${baseCurrency}_USDC-$dateTag-$strikeLabel-C';
    final putName = '${baseCurrency}_USDC-$dateTag-$strikeLabel-P';

    instruments.addAll([
      _makeInstrument(
        name: callName,
        baseCurrency: baseCurrency,
        optionType: 'call',
        strike: row.strike,
        contractSize: contractSize,
        expirationTimestampMs: expMs,
      ),
      _makeInstrument(
        name: putName,
        baseCurrency: baseCurrency,
        optionType: 'put',
        strike: row.strike,
        contractSize: contractSize,
        expirationTimestampMs: expMs,
      ),
    ]);

    books.addAll([
      _makeBookEntry(
        name: callName,
        baseCurrency: baseCurrency,
        bidPrice: row.callMid - callHalf,
        askPrice: row.callMid + callHalf,
        underlyingPrice: spot,
        creationTimestampMs: creationTimestampMs,
      ),
      _makeBookEntry(
        name: putName,
        baseCurrency: baseCurrency,
        bidPrice: row.putMid - putHalf,
        askPrice: row.putMid + putHalf,
        underlyingPrice: spot,
        creationTimestampMs: creationTimestampMs,
      ),
    ]);
  }

  return (instruments: instruments, books: books);
}

List<({double strike, double callMid, double putMid})> _sampleBtcRows() =>
    const [
      (strike: 54000.0, callMid: 6500.0, putMid: 500.0),
      (strike: 56000.0, callMid: 4900.0, putMid: 900.0),
      (strike: 58000.0, callMid: 3500.0, putMid: 1500.0),
      (strike: 60000.0, callMid: 2400.0, putMid: 2400.0),
      (strike: 62000.0, callMid: 1500.0, putMid: 3500.0),
      (strike: 64000.0, callMid: 900.0, putMid: 4900.0),
    ];

void main() {
  group('Deribit legacy _parseDate fix', () {
    test('parses Deribit expiry at 08:00 UTC without local timezone shift', () {
      final instr = ListedInstrument(
        instrument_name: 'BTC_USDC-29NOV26-51000-C',
        base_currency: 'BTC',
        quote_currency: 'USDC',
        mark_price: 8240.0,
        bid_price: 8160.0,
        ask_price: 8320.0,
      );

      final market = instr.toMarket();
      expect(market, isNotNull);
      final expiry = market!.asset.toExpirable.expiration;
      expect(expiry.isUtc, isTrue);
      expect(expiry, DateTime.utc(2026, 11, 29, 8, 0, 0));
    });
  });

  group('DeribitProvider fixtures', () {
    late String instrumentsJson;
    late String bookSummaryJson;

    setUpAll(() {
      instrumentsJson = File(
        'test/screener/fixtures/deribit/instruments_usdc_sample.json',
      ).readAsStringSync();
      bookSummaryJson = File(
        'test/screener/fixtures/deribit/book_summary_usdc_sample.json',
      ).readAsStringSync();
    });

    test('builds valid BTC and ETH surfaces from real Deribit USDC fixtures',
        () async {
      final requestedUris = <Uri>[];
      final clock = _MutableClock(DateTime.utc(2026, 11, 28, 14, 27, 0));
      final provider = DeribitProvider(
        clock: clock,
        cacheTtl: const Duration(seconds: 30),
        httpGet: (uri) async {
          requestedUris.add(uri);
          if (uri.path == '/api/v2/public/get_instruments') {
            expect(uri.queryParameters, {
              'currency': 'USDC',
              'kind': 'option',
              'expired': 'false',
            });
            return instrumentsJson;
          }
          if (uri.path == '/api/v2/public/get_book_summary_by_currency') {
            expect(uri.queryParameters, {
              'currency': 'USDC',
              'kind': 'option',
            });
            return bookSummaryJson;
          }
          fail('Unexpected URI requested: $uri');
        },
      );

      final asOf = DateTime.utc(2026, 11, 28, 14, 27, 0);
      final btcSurface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      final ethSurface = await provider.getSurface(
        CryptoAsset.eth,
        asOf,
        const Duration(days: 7),
      );

      // Shared USDC endpoints fetched once within cacheTtl.
      expect(requestedUris.length, 2);

      expect(btcSurface.asset, CryptoAsset.btc);
      expect(btcSurface.quoteCurrency, 'USDC');
      expect(btcSurface.settlementCurrency, 'USDC');
      expect(
        btcSurface.observedAtUtc,
        DateTime.fromMillisecondsSinceEpoch(1795875993026, isUtc: true),
      );
      expect(btcSurface.spotPrice, closeTo(59246.47, 1e-6));
      expect(btcSurface.distributions.length, 2);
      expect(
        btcSurface.distributions.map((d) => d.expiryUtc).toList(),
        [
          DateTime.utc(2026, 11, 29, 8, 0, 0),
          DateTime.utc(2026, 11, 30, 8, 0, 0),
        ],
      );

      for (final dist in btcSurface.distributions) {
        expect(dist.expiryUtc.isUtc, isTrue);
        expect(dist.points.length, greaterThanOrEqualTo(3));
        expect(dist.discountFactor, isNotNull);
        expect(dist.medianStrike, isNotNull);
        for (var i = 0; i < dist.points.length; i++) {
          final p = dist.points[i];
          expect(p.probabilityAbove, inInclusiveRange(0.0, 1.0));
          if (i > 0) {
            expect(p.strike, greaterThan(dist.points[i - 1].strike));
            expect(
              p.probabilityAbove,
              lessThanOrEqualTo(dist.points[i - 1].probabilityAbove + 1e-12),
            );
          }
        }
      }

      expect(ethSurface.asset, CryptoAsset.eth);
      expect(ethSurface.quoteCurrency, 'USDC');
      expect(ethSurface.settlementCurrency, 'USDC');
      expect(
        ethSurface.observedAtUtc,
        DateTime.fromMillisecondsSinceEpoch(1795875993025, isUtc: true),
      );
      expect(ethSurface.spotPrice, closeTo(1646.16, 1e-6));
      expect(ethSurface.distributions.length, 2);
      for (final dist in ethSurface.distributions) {
        expect(dist.points.length, greaterThanOrEqualTo(3));
        expect(dist.medianStrike, isNotNull);
      }
    });
  });

  group('DeribitProvider filtering and validation', () {
    test('strictly excludes inverse and non-USDC instruments without mixing',
        () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final expMs = expiry.millisecondsSinceEpoch;
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );

      // Inject inverse BTC options at identical strikes with BTC-denominated
      // prices (e.g. 0.05 BTC) that would corrupt probabilities if mixed.
      chain.instruments.addAll([
        _makeInstrument(
          name: 'BTC-5DEC26-60000-C',
          baseCurrency: 'BTC',
          quoteCurrency: 'USD',
          settlementCurrency: 'BTC',
          counterCurrency: 'USD',
          instrumentType: 'reversed',
          optionType: 'call',
          strike: 60000.0,
          expirationTimestampMs: expMs,
        ),
        _makeInstrument(
          name: 'BTC-5DEC26-62000-C',
          baseCurrency: 'BTC',
          quoteCurrency: 'USDC',
          settlementCurrency: 'BTC',
          instrumentType: 'linear',
          optionType: 'call',
          strike: 62000.0,
          expirationTimestampMs: expMs,
        ),
        _makeInstrument(
          name: 'BTC_USDC-5DEC26-64000-C-INACTIVE',
          baseCurrency: 'BTC',
          isActive: false,
          optionType: 'call',
          strike: 64000.0,
          expirationTimestampMs: expMs,
        ),
        _makeInstrument(
          name: 'BTC_USDC-5DEC26-64000-P-CLOSED',
          baseCurrency: 'BTC',
          state: 'closed',
          optionType: 'put',
          strike: 64000.0,
          expirationTimestampMs: expMs,
        ),
        _makeInstrument(
          name: 'BTC_USDC-5DEC26-FUTURE',
          baseCurrency: 'BTC',
          kind: 'future',
          optionType: 'call',
          strike: 60000.0,
          expirationTimestampMs: expMs,
        ),
      ]);
      chain.books.addAll([
        _makeBookEntry(
          name: 'BTC-5DEC26-60000-C',
          baseCurrency: 'BTC',
          quoteCurrency: 'USD',
          bidPrice: 0.04,
          askPrice: 0.05,
        ),
        _makeBookEntry(
          name: 'BTC-5DEC26-62000-C',
          baseCurrency: 'BTC',
          quoteCurrency: 'USDC',
          bidPrice: 0.01,
          askPrice: 0.02,
        ),
        _makeBookEntry(
          name: 'BTC_USDC-5DEC26-64000-C-INACTIVE',
          baseCurrency: 'BTC',
          bidPrice: 10.0,
          askPrice: 12.0,
        ),
        _makeBookEntry(
          name: 'BTC_USDC-5DEC26-64000-P-CLOSED',
          baseCurrency: 'BTC',
          bidPrice: 10.0,
          askPrice: 12.0,
        ),
        _makeBookEntry(
          name: 'BTC_USDC-5DEC26-FUTURE',
          baseCurrency: 'BTC',
          bidPrice: 60000.0,
          askPrice: 60010.0,
        ),
      ]);

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.distributions.length, 1);
      final dist = surface.distributions.single;
      // Midpoint 61000 = (60000+62000)/2 should come purely from linear USDC
      // prices (2400 - 1500) / 2000 = 0.45, unaffected by the inverse options.
      final p61k = dist.points.firstWhere((p) => p.strike == 61000.0);
      expect(p61k.probabilityAbove, closeTo(0.45, 1e-6));
    });

    test('rejects crossed quotes without swapping and rejects invalid quotes',
        () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );

      // Corrupt 62000 with crossed quotes (bid > ask), and 64000 with
      // zero/negative quotes; add invalid contract_size <= 0 and strike <= 0.
      for (final book in chain.books) {
        if (book['instrument_name'] == 'BTC_USDC-5DEC26-62000-C') {
          book['bid_price'] = 1700.0;
          book['ask_price'] = 1300.0; // Crossed! Never swap.
        }
        if (book['instrument_name'] == 'BTC_USDC-5DEC26-62000-P') {
          book['bid_price'] = 3600.0;
          book['ask_price'] = 3400.0; // Crossed! Never swap.
        }
        if (book['instrument_name'] == 'BTC_USDC-5DEC26-64000-C') {
          book['bid_price'] = 0.0;
          book['ask_price'] = 10.0;
        }
        if (book['instrument_name'] == 'BTC_USDC-5DEC26-64000-P') {
          book['bid_price'] = -5.0;
          book['ask_price'] = 5000.0;
        }
      }

      // Add strikes with invalid contract_size <= 0 and negative strike.
      chain.instruments.addAll([
        _makeInstrument(
          name: 'BTC_USDC-5DEC26-66000-C',
          optionType: 'call',
          strike: 66000.0,
          contractSize: 0.0,
          expirationTimestampMs: expiry.millisecondsSinceEpoch,
        ),
        _makeInstrument(
          name: 'BTC_USDC-5DEC26-BADSTRIKE-C',
          optionType: 'call',
          strike: -100.0,
          contractSize: 1.0,
          expirationTimestampMs: expiry.millisecondsSinceEpoch,
        ),
      ]);
      chain.books.addAll([
        _makeBookEntry(
          name: 'BTC_USDC-5DEC26-66000-C',
          bidPrice: 400.0,
          askPrice: 420.0,
        ),
        _makeBookEntry(
          name: 'BTC_USDC-5DEC26-BADSTRIKE-C',
          bidPrice: 400.0,
          askPrice: 420.0,
        ),
      ]);

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.distributions.length, 1);
      final strikes =
          surface.distributions.single.points.map((p) => p.strike).toList();
      // Only 54000, 56000, 58000, 60000 remain valid -> midpoints 55k, 57k, 59k.
      expect(strikes, [55000.0, 57000.0, 59000.0]);
    });

    test('uses expiration_timestamp UTC rather than instrument_name date',
        () async {
      // Deliberately mismatched date in instrument_name vs authoritative epoch ms.
      final authoritativeExpiry = DateTime.utc(2026, 12, 6, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '1JAN27',
        expiryUtc: authoritativeExpiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.distributions.single.expiryUtc, authoritativeExpiry);
    });

    test('scales option quotes properly when contract_size != 1.0', () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'ETH',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 2000.0,
        contractSize: 10.0,
        rows: const [
          (strike: 1700.0, callMid: 320.0, putMid: 20.0),
          (strike: 1800.0, callMid: 240.0, putMid: 40.0),
          (strike: 1900.0, callMid: 170.0, putMid: 70.0),
          (strike: 2000.0, callMid: 110.0, putMid: 110.0),
          (strike: 2100.0, callMid: 65.0, putMid: 165.0),
          (strike: 2200.0, callMid: 35.0, putMid: 235.0),
        ],
      );

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.eth,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.distributions.length, 1);
      final p2050 = surface.distributions.single.points
          .firstWhere((p) => p.strike == 2050.0);
      // (110 - 65) / 100 = 0.45 regardless of contract_size = 10.0.
      expect(p2050.probabilityAbove, closeTo(0.45, 1e-6));
    });

    test('falls back to estimated_delivery_price when underlying_price absent',
        () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      for (final book in chain.books) {
        book.remove('underlying_price');
        book['estimated_delivery_price'] = 60123.45;
      }

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.spotPrice, 60123.45);
    });
  });

  group('DeribitProvider horizon, minimum points, and caching', () {
    test(
        'excludes expired expiries, includes bracketing expiries up to '
        'maxHorizon + 72h, and excludes expiries with < 3 points', () async {
      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      const maxHorizon = Duration(days: 5); // 2026-12-06T08:00Z
      // Bracketing grace: +72h -> 2026-12-09T08:00Z

      final expiredChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '1DEC26',
        expiryUtc: asOf, // exp == asOfUtc -> excluded
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final inHorizonChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '4DEC26',
        expiryUtc: DateTime.utc(2026, 12, 4, 8, 0, 0),
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final bracketingChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '8DEC26', // maxHorizon + 48h (within +72h grace) -> included
        expiryUtc: DateTime.utc(2026, 12, 8, 8, 0, 0),
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final beyondGraceChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '10DEC26', // maxHorizon + 96h (beyond +72h) -> excluded
        expiryUtc: DateTime.utc(2026, 12, 10, 8, 0, 0),
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final sparseChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag:
            '3DEC26', // Only 3 strikes -> 2 midpoints (< 3 points) -> excluded
        expiryUtc: DateTime.utc(2026, 12, 3, 8, 0, 0),
        spot: 60000.0,
        rows: const [
          (strike: 58000.0, callMid: 3500.0, putMid: 1500.0),
          (strike: 60000.0, callMid: 2400.0, putMid: 2400.0),
          (strike: 62000.0, callMid: 1500.0, putMid: 3500.0),
        ],
      );

      final allInstruments = [
        ...expiredChain.instruments,
        ...inHorizonChain.instruments,
        ...bracketingChain.instruments,
        ...beyondGraceChain.instruments,
        ...sparseChain.instruments,
      ];
      final allBooks = [
        ...expiredChain.books,
        ...inHorizonChain.books,
        ...bracketingChain.books,
        ...beyondGraceChain.books,
        ...sparseChain.books,
      ];

      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result':
              uri.path.contains('get_instruments') ? allInstruments : allBooks,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        maxHorizon,
      );
      expect(
        surface.distributions.map((d) => d.expiryUtc).toList(),
        [
          DateTime.utc(2026, 12, 4, 8, 0, 0),
          DateTime.utc(2026, 12, 8, 8, 0, 0),
        ],
      );
    });

    test('preserves source observedAtUtc in cache and refreshes after cacheTtl',
        () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final clock = _MutableClock(DateTime.utc(2026, 12, 1, 8, 0, 0));
      var fetchCount = 0;

      final provider = DeribitProvider(
        clock: clock,
        cacheTtl: const Duration(seconds: 30),
        httpGet: (uri) async {
          if (uri.path.contains('get_instruments')) {
            fetchCount++;
          }
          final creationTs = fetchCount == 1
              ? DateTime.utc(2026, 12, 1, 7, 59, 50).millisecondsSinceEpoch
              : DateTime.utc(2026, 12, 1, 8, 0, 35).millisecondsSinceEpoch;
          final chain = _buildSyntheticChain(
            baseCurrency: 'BTC',
            dateTag: '5DEC26',
            expiryUtc: expiry,
            spot: fetchCount == 1 ? 60000.0 : 61000.0,
            rows: _sampleBtcRows(),
            creationTimestampMs: creationTs,
          );
          return jsonEncode({
            'result': uri.path.contains('get_instruments')
                ? chain.instruments
                : chain.books,
          });
        },
      );

      final first = await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(fetchCount, 1);
      expect(first.observedAtUtc, DateTime.utc(2026, 12, 1, 7, 59, 50));
      expect(first.spotPrice, 60000.0);

      // Within cacheTtl: no new HTTP fetch, original observedAtUtc preserved.
      clock.advance(const Duration(seconds: 20));
      final cached = await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(fetchCount, 1);
      expect(cached.observedAtUtc, DateTime.utc(2026, 12, 1, 7, 59, 50));
      expect(cached.spotPrice, 60000.0);

      // Past cacheTtl (total +35s >= 30s): refreshes feed and updates observedAtUtc.
      clock.advance(const Duration(seconds: 15));
      final refreshed = await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(fetchCount, 2);
      expect(refreshed.observedAtUtc, DateTime.utc(2026, 12, 1, 8, 0, 35));
      expect(refreshed.spotPrice, 61000.0);
    });

    test(
        'falls back to fetch-time clock.nowUtc() when creation_timestamp is '
        'absent and preserves it on cache hit', () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final clock = _MutableClock(DateTime.utc(2026, 12, 1, 10, 0, 0));
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      for (final book in chain.books) {
        book.remove('creation_timestamp');
      }

      var fetchCount = 0;
      final provider = DeribitProvider(
        clock: clock,
        cacheTtl: const Duration(seconds: 30),
        httpGet: (uri) async {
          if (uri.path.contains('get_instruments')) {
            fetchCount++;
          }
          return jsonEncode({
            'result': uri.path.contains('get_instruments')
                ? chain.instruments
                : chain.books,
          });
        },
      );

      final first = await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(first.observedAtUtc, DateTime.utc(2026, 12, 1, 10, 0, 0));

      clock.advance(const Duration(seconds: 15));
      final second = await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(fetchCount, 1);
      expect(second.observedAtUtc, DateTime.utc(2026, 12, 1, 10, 0, 0));

      provider.clearCache();
      await provider.getSurface(
        CryptoAsset.btc,
        clock.nowUtc(),
        const Duration(days: 7),
      );
      expect(fetchCount, 2);
    });
  });

  group('DeribitProvider http.Client injection & fail-closed errors', () {
    test('works with injected http.Client and custom baseUrl', () async {
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final seenUrls = <String>[];
      final fakeClient = _FakeHttpClient((request) async {
        seenUrls.add(request.url.toString());
        final payload = request.url.path.endsWith('/get_instruments')
            ? chain.instruments
            : chain.books;
        return http.Response(jsonEncode({'result': payload}), 200);
      });

      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final provider = DeribitProvider(
        httpClient: fakeClient,
        clock: FixedClock(asOf),
        baseUrl: 'https://proxy.example.com/deribit/',
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.distributions.length, 1);
      expect(seenUrls, [
        'https://proxy.example.com/deribit/api/v2/public/get_instruments?currency=USDC&kind=option&expired=false',
        'https://proxy.example.com/deribit/api/v2/public/get_book_summary_by_currency?currency=USDC&kind=option',
      ]);
    });

    test('fails closed on HTTP errors, malformed JSON, and missing USDC data',
        () async {
      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);

      final httpErrorProvider = DeribitProvider(
        httpClient: _FakeHttpClient(
          (_) async => http.Response('Service Unavailable', 503),
        ),
        clock: FixedClock(asOf),
      );
      await expectLater(
        () => httpErrorProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );

      final badJsonProvider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (_) async => '{not-json',
      );
      await expectLater(
        () => badJsonProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );

      final apiErrorProvider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (_) async => jsonEncode({
          'error': {'code': 10028, 'message': 'too_many_requests'},
        }),
      );
      await expectLater(
        () => apiErrorProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );

      final onlyInverseProvider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? [
                  _makeInstrument(
                    name: 'BTC-5DEC26-60000-C',
                    quoteCurrency: 'USD',
                    settlementCurrency: 'BTC',
                    instrumentType: 'reversed',
                    optionType: 'call',
                    strike: 60000.0,
                    expirationTimestampMs:
                        DateTime.utc(2026, 12, 5, 8, 0).millisecondsSinceEpoch,
                  ),
                ]
              : [
                  _makeBookEntry(
                    name: 'BTC-5DEC26-60000-C',
                    quoteCurrency: 'USD',
                    bidPrice: 0.04,
                    askPrice: 0.05,
                  ),
                ],
        }),
      );
      await expectLater(
        () => onlyInverseProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );

      // Missing both underlying_price and estimated_delivery_price fails closed.
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final missingSpotChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      for (final book in missingSpotChain.books) {
        book.remove('underlying_price');
        book.remove('estimated_delivery_price');
      }
      final missingSpotProvider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? missingSpotChain.instruments
              : missingSpotChain.books,
        }),
      );
      await expectLater(
        () => missingSpotProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );
    });

    test(
        'coalesces concurrent fetches, respects Duration.zero, and does not cache failures',
        () async {
      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final btcChain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      final ethChain = _buildSyntheticChain(
        baseCurrency: 'ETH',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 2000.0,
        rows: const [
          (strike: 1700.0, callMid: 320.0, putMid: 20.0),
          (strike: 1800.0, callMid: 240.0, putMid: 40.0),
          (strike: 1900.0, callMid: 170.0, putMid: 70.0),
          (strike: 2000.0, callMid: 110.0, putMid: 110.0),
          (strike: 2100.0, callMid: 65.0, putMid: 165.0),
        ],
      );
      final combinedInstruments = [
        ...btcChain.instruments,
        ...ethChain.instruments,
      ];
      final combinedBooks = [...btcChain.books, ...ethChain.books];

      // 1. Concurrent BTC + ETH shares a single in-flight fetch.
      var concurrentInstCalls = 0;
      final concurrentProvider = DeribitProvider(
        clock: FixedClock(asOf),
        cacheTtl: const Duration(seconds: 30),
        httpGet: (uri) async {
          if (uri.path.contains('get_instruments')) {
            concurrentInstCalls++;
            return jsonEncode({'result': combinedInstruments});
          }
          return jsonEncode({'result': combinedBooks});
        },
      );
      final results = await Future.wait([
        concurrentProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        concurrentProvider.getSurface(
          CryptoAsset.eth,
          asOf,
          const Duration(days: 7),
        ),
      ]);
      expect(concurrentInstCalls, 1);
      expect(results[0].asset, CryptoAsset.btc);
      expect(results[1].asset, CryptoAsset.eth);

      // 2. Duration.zero disables caching.
      var uncachedCalls = 0;
      final uncachedProvider = DeribitProvider(
        clock: FixedClock(asOf),
        cacheTtl: Duration.zero,
        httpGet: (uri) async {
          if (uri.path.contains('get_instruments')) {
            uncachedCalls++;
            return jsonEncode({'result': combinedInstruments});
          }
          return jsonEncode({'result': combinedBooks});
        },
      );
      await uncachedProvider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      await uncachedProvider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(uncachedCalls, 2);

      // 3. Transient failure is not cached; subsequent call succeeds.
      var attempt = 0;
      final recoveringProvider = DeribitProvider(
        clock: FixedClock(asOf),
        cacheTtl: const Duration(seconds: 30),
        httpGet: (uri) async {
          if (uri.path.contains('get_instruments')) {
            attempt++;
            if (attempt == 1) {
              throw DeribitProviderException('temporary outage');
            }
            return jsonEncode({'result': combinedInstruments});
          }
          return jsonEncode({'result': combinedBooks});
        },
      );
      await expectLater(
        () => recoveringProvider.getSurface(
          CryptoAsset.btc,
          asOf,
          const Duration(days: 7),
        ),
        throwsA(isA<DeribitProviderException>()),
      );
      final recovered = await recoveringProvider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(recovered.distributions.length, 1);
      expect(attempt, 2);
    });

    test('all crossed quotes produce empty distributions without swapping',
        () async {
      final asOf = DateTime.utc(2026, 12, 1, 8, 0, 0);
      final expiry = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final chain = _buildSyntheticChain(
        baseCurrency: 'BTC',
        dateTag: '5DEC26',
        expiryUtc: expiry,
        spot: 60000.0,
        rows: _sampleBtcRows(),
      );
      for (final book in chain.books) {
        final oldBid = book['bid_price'] as double;
        final oldAsk = book['ask_price'] as double;
        book['bid_price'] = oldAsk + 100.0;
        book['ask_price'] = oldBid;
      }

      final provider = DeribitProvider(
        clock: FixedClock(asOf),
        httpGet: (uri) async => jsonEncode({
          'result': uri.path.contains('get_instruments')
              ? chain.instruments
              : chain.books,
        }),
      );

      final surface = await provider.getSurface(
        CryptoAsset.btc,
        asOf,
        const Duration(days: 7),
      );
      expect(surface.spotPrice, 60000.0);
      expect(surface.distributions, isEmpty);
    });
  });
}
