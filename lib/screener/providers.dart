import 'models.dart';

/// Abstract data source for Polymarket discovery, order books, and fees.
abstract interface class PolymarketProvider {
  Future<List<RawPolymarketMarket>> discoverMarkets(
    DateTime fromUtc,
    DateTime toUtc,
  );

  Future<OrderBookSnapshot> getOrderBook(String tokenId);

  Future<FeeSchedule?> getFeeSchedule(String conditionId);
}

/// Abstract data source for Deribit option-implied probability surfaces.
abstract interface class DeribitProbabilityProvider {
  Future<ProbabilitySurface> getSurface(
    CryptoAsset asset,
    DateTime asOfUtc,
    Duration maxHorizon,
  );
}

/// Abstract data source for spot prices and historical resolution candles.
abstract interface class ResolutionPriceProvider {
  Future<double> getSpotPrice(CryptoAsset asset);

  Future<List<PriceCandle>> getCandles(
    CryptoAsset asset,
    DateTime startUtc,
    DateTime endUtc,
  );
}

/// Injectable UTC clock for deterministic evaluation and testing.
abstract interface class Clock {
  DateTime nowUtc();
}

/// Production clock returning the current system UTC time.
class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();
}

/// Deterministic clock returning a fixed UTC timestamp.
class FixedClock implements Clock {
  final DateTime _nowUtc;

  FixedClock(DateTime nowUtc) : _nowUtc = nowUtc.toUtc();

  @override
  DateTime nowUtc() => _nowUtc;
}
