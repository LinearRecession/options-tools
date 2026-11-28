# TASK-00 — Repository Audit & Baseline

## Upstream Repository
- **Base repo:** `https://github.com/DimitrisAndreou/options-tools`
- **Upstream HEAD SHA:** `f658493bf12fef6ffd86ee663b087abd2ec0d143`
- **Feature branch:** `feature/polymarket-screener`
- **Dart SDK constraint:** `^3.4.4`
- **Existing dependencies:** `web`, `html`, `http`, `memory_cache`, `collection`, `xml`
- **Preapproved addition:** `timezone` (IANA timezone support for `America/New_York` in TASK-04)

## Prerequisite Findings Verified

1. **Deribit expiration timestamp bug (`lib/data/deribit.dart`):**
   - Confirmed: `_parseDate` (lines 206-213) parses the date from `instrument_name` and hardcodes `DateTime.utc(2000 + yy, month, dd, 9).toLocal()`.
   - Live Deribit `get_instruments?currency=USDC&kind=option&expired=false` confirms standard options expire at **08:00 UTC** (e.g., `BTC_USDC-29NOV26-51000-C` has `expiration_timestamp: 1795939200000` = `2026-11-29T08:00:00.000Z`).
   - Also confirmed: `toMarket` (lines 92-98) silently swaps `bid` and `ask` when `bid > ask`. The screener provider (`DeribitProvider`) must reject crossed quotes rather than swapping them.

2. **Caching (`lib/data/url_fetcher.dart` & `lib/strategies_gateway.dart`):**
   - Confirmed: `strategies_gateway.dart` uses a single `UrlFetcher(Duration(minutes: 5))` which does not expose source observation timestamps.
   - Screener will use its own `HttpTransport` and short-lived cache preserving actual source observation timestamps.

3. **Upstream `Probabilities` & `VerticalSpread` (`lib/strategies.dart`):**
   - `VerticalSpread.generateAll(Iterable<Market> markets, {required Commodity underlying, required Commodity money, double slippage = 0.5})` generates vertical spreads.
   - `Probabilities(Iterable<VerticalSpread> spreads, {required Commodity underlying, required Commodity money})` computes Breeden-Litzenberger survival probabilities `P(S_T > K)` at adjacent-strike midpoints, applies PAVA isotonic regression for non-increasing monotonicity, and exposes `distributions`, `discountFactors`, `atmStrikes`, `getMedianStrike(expiration)`, and `getProbabilityExpiringAbove(expiration, strike)`.
   - `getProbabilityOfTouch` uses `2.0 * min(pAbove, pBelow)` (heuristic, not direction-aware). Screener will implement `TouchPricer` respecting contract direction and flagging `heuristicTouchModel`.

4. **Live Deribit USDC Linear Options Schema Verified:**
   - Endpoint: `GET https://www.deribit.com/api/v2/public/get_instruments?currency=USDC&kind=option&expired=false`
     - Returns 632 BTC linear USDC-settled options and 514 ETH linear USDC-settled options (`instrument_type: "linear"`, `quote_currency: "USDC"`, `settlement_currency: "USDC"`, `contract_size: 1.0`, `price_index: "btc_usdc"` / `"eth_usdc"`).
   - Endpoint: `GET https://www.deribit.com/api/v2/public/get_book_summary_by_currency?currency=USDC&kind=option`
     - Returns 608 BTC options with non-null bid/ask in USDC, plus `creation_timestamp` (epoch ms), `underlying_price`, `estimated_delivery_price`.
   - Linear USDC-settled BTC and ETH option families have adequate coverage and consistent USDC denomination (`money = Commodity('USDC')`). Inverse BTC/ETH chains (`instrument_type: "reversed"`) are excluded to avoid mixing chains.

5. **Live Polymarket Gamma & CLOB Schemas Verified:**
   - Gamma events/markets return `id`, `conditionId`, `slug`, `question`, `description`, `resolutionSource`, `startDate`, `endDate`, `active`, `closed`, `acceptingOrders`, `enableOrderBook`, `feesEnabled`, `feeType`, `feeSchedule`, `outcomes`, `clobTokenIds`, `events`.
   - `outcomes` and `clobTokenIds` arrive as JSON-encoded strings (e.g. `"[\"Yes\", \"No\"]"`).
   - Observed `feeSchedule` on crypto markets: `{"exponent": 1, "rate": 0.01, "takerOnly": true, "rebateRate": 0.2}`, `feeType: "crypto_fees_v2"`, `feesEnabled: true`.
   - CLOB `/book?token_id=...` returns `bids`, `asks` (arrays of `{"price": "...", "size": "..."}`), `tick_size` (string), `min_order_size` (string), `timestamp` (epoch ms string).

6. **Live Binance Vision Schema Verified:**
   - `GET https://data-api.binance.vision/api/v3/ticker/price?symbol=BTCUSDT` returns `{"symbol": "BTCUSDT", "price": "..."}`.
   - `GET https://data-api.binance.vision/api/v3/klines?symbol=BTCUSDT&interval=1m&limit=...` returns array of `[openTime, open, high, low, close, volume, closeTime, ...]`.

7. **Sanitized Fixtures Captured:**
   - `test/screener/fixtures/deribit/instruments_usdc_sample.json`
   - `test/screener/fixtures/deribit/book_summary_usdc_sample.json`
   - `test/screener/fixtures/polymarket/gamma_markets_sample.json`
   - `test/screener/fixtures/polymarket/clob_books_sample.json`
   - `test/screener/fixtures/binance/spot_BTCUSDT.json`, `spot_ETHUSDT.json`
   - `test/screener/fixtures/binance/klines_BTCUSDT_1m.json`, `klines_ETHUSDT_1m.json`

8. **Release Build Command:**
   - `dart run build_runner build --release -o web:docs --delete-conflicting-outputs`
   - `docs/` is generated output and must never be edited manually.
