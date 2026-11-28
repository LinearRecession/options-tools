# V1 — Deribit × Polymarket Screener
## Software Architecture & Agent Implementation Specification

**Base repository:** https://github.com/DimitrisAndreou/options-tools  
**Scope:** Read-only BTC/ETH quantitative screener. No trade execution.

> **Important:** Numerical market examples are illustrative, not live opportunities. Fail closed if facts are ambiguous.

## 1. Product requirements
Extend options-tools with a screener that discovers Polymarket cryptocurrency markets, normalizes contract semantics, calculates comparable Deribit option-implied probabilities, and displays discrepancies after costs and data-quality checks.

### 1.1 Supported contracts
- `EXPIRY_ABOVE` (V1: Yes)
- `EXPIRY_BELOW` (V1: Yes)
- `TOUCH_UP` (V1: Yes)
- `TOUCH_DOWN` (V1: Yes)
- `RANGE` (Future)
- `UP_DOWN` (No)
- `MULTI_ASSET` (No)

Only BTC and ETH initially. Individual resolution rules override assumptions about the market family.

### 1.2 Required user experience
Read-only dashboard and CLI exposing discovered/matched contracts, assets, type, strike, expiration, Deribit implied probability, independent YES/NO book quotes, costs, buffered discrepancies, liquidity, timestamps, quality flags, model, and links to original rules. Filter by asset/type/expiry/gap; inspect diagnostics; refresh manually and periodically; export JSON/CSV.

### 1.3 Out of scope
No trading or wallet operations; no authentication; no persistent database, Kubernetes, Redis or queues; no ML/LLM runtime parsing; no WebSockets; no historical backtester; no rewrite of pricing engine; no order placement.

## 2. Architectural decisions
- ADR-001: Fork and reuse upstream repository.
- ADR-002: Keep calculations in Dart.
- ADR-003: Reuse existing vanilla JavaScript frontend and Dart interop.
- ADR-004: Separate screener page (`web/polymarket.html`).
- ADR-005: REST polling for V1.
- ADR-006: Deploy static site on GitHub Pages.
- ADR-007: Optional endpoint-restricted Cloudflare Worker only if CORS requires it.
- ADR-008: Deterministic parsing, no LLM inference.
- ADR-009: Dependency injection for HTTP and time.
- ADR-010: Fail closed on ambiguous data.
- ADR-011: Store timestamps in UTC.
- ADR-012: Replaceable pricing model architecture.

**Dependency direction:** UI/CLI → orchestrator → domain services → abstract providers, with concrete HTTP adapters implementing those interfaces.
Rules: domain classes must not import HTTP packages; pricing is pure; API clients never price; JS only presents/filters; orchestrator coordinates without owning mathematical rules; no frontend import from domain.

## 6. Domain models and interfaces
### 6.1 Enums
- `CryptoAsset { btc, eth }`
- `ContractType { expiryAbove, expiryBelow, touchUp, touchDown }`
- `OutcomeSide { yes, no }`
- `ComparisonOperator { greaterThan, greaterThanOrEqual, lessThan, lessThanOrEqual }`
- `BarrierState { notApplicable, untouched, alreadyHit, unknown }`
- `MatchType { exact, interpolated, unavailable }`
- `PricingModel { terminalDistribution, directionalReflectionHeuristic }`
- `SignalStatus { researchSignal, noSignal, insufficientData, unsupported, stale, alreadyResolved }`
- `QualityFlag { ambiguousRules, unsupportedResolutionSource, missingExpiry, missingObservationStart, missingOptionChain, strikeOutsideDistribution, expiryOutsideDistribution, excessiveExpiryGap, settlementMismatch, currencyBasisRisk, staleDeribitQuotes, stalePolymarketQuotes, excessiveTimestampSkew, insufficientLiquidity, missingFeeSchedule, incompletePriceHistory, invalidOrderBook, heuristicTouchModel, interpolatedExpiry, unsupportedTouchDirection }`

### 6.2-6.7 Models
- `CryptoContract`: marketId, conditionId, yesTokenId, noTokenId, eventSlug, marketSlug, question, resolutionRules, resolutionSource, asset, type, comparison, strike, observationStartUtc, expiryUtc, resolutionSymbol, observationInterval, acceptingOrders.
- `OrderBookLevel`: price, size.
- `OrderBookSnapshot`: tokenId, exchangeTimestampUtc, receivedAtUtc, bids, asks, tickSize, minimumOrderSize, bestBid, bestAsk.
- `ProbabilityPoint`: strike, probabilityAbove.
- `ExpiryDistribution`: expiryUtc, discountFactor, medianStrike, points.
- `ProbabilitySurface`: asset, observedAtUtc, spotPrice, quoteCurrency, settlementCurrency, distributions.
- `PricingEstimate`: model, matchType, probabilityYes, terminalProbabilityAbove, lowerExpiryEstimate, upperExpiryEstimate, lowerExpiryUtc, upperExpiryUtc, calculatedAtUtc, qualityFlags.
- `OutcomeEvaluation`: side, modelProbability, bestAsk, executableAveragePrice, evaluatedShares, feePerShare, totalCostPerShare, grossGap, netGap, bufferedGap, modelImpliedReturn.
- `ScreenerRow`: contract, barrierState, pricing, yes, no, status, qualityFlags, diagnostics.

## 7. Data providers
- `PolymarketProvider`: `discoverMarkets(fromUtc, toUtc)`, `getOrderBook(tokenId)`, `getFeeSchedule(conditionId)`.
- `DeribitProbabilityProvider`: `getSurface(asset, asOfUtc, maxHorizon)`.
- `ResolutionPriceProvider`: `getSpotPrice(asset)`, `getCandles(asset, startUtc, endUtc)`.
- `Clock`: `nowUtc()`.

## 8. Configuration defaults
- Assets: BTC, ETH
- Max contract DTE: 21 days
- Min remaining duration: 30 minutes
- Market discovery refresh: 300s; Price refresh: 30s
- Max Deribit quote age: 60s; Max Polymarket quote age: 60s; Max cross-source skew: 30s
- Max expiry interpolation bracket width: 72h; Max distance to either bracketing expiry: 48h
- Max relative strike interpolation span: 10%
- Max spot basis difference for signal: 0.5%
- Min buffered pricing gap: 0.05 (5 pp)
- Terminal uncertainty buffer: 0.03 (3 pp); Touch uncertainty buffer: 0.08 (8 pp); Interpolated expiry extra buffer: 0.02 (2 pp)
- Target evaluation purchase: 100 shares
- Max concurrent HTTP calls: 4; Request timeout: 15s; Max retries: 2

## 9-19. Pricing, Polymarket, Fees, Quality Policy
- Deribit: reuse `VerticalSpread.generateAll` and `Probabilities`. Linear USDC-settled BTC/ETH options if verified; never mix inverse and linear chains. Use instrument metadata for authoritative expiration times (08:00 UTC), contract size, quote/settlement currency. Reject crossed/bad quotes. Valid surface: >=3 distinct points per expiry, finite [0,1], strictly ascending strikes, non-increasing survival function.
- Strike matching: linear interpolation `w=(K-K1)/(K2-K1)`, `q(K)=q1+w*(q2-q1)`; reject gap >10% of target strike; never extrapolate.
- Expiration matching: exact or linear interpolation `w=(T-T1)/(T2-T1)`, `q_T(K)=(1-w)*q_T1(K)+w*q_T2(K)`; bracket width <=72h, distance <=48h; mark `interpolatedExpiry`.
- Terminal pricing: `EXPIRY_ABOVE` => `qYes = q(S_T > K)`; `EXPIRY_BELOW` => `qYes = 1 - q(S_T > K)`.
- Touch pricing (`directional_reflection_heuristic_v1`): `TOUCH_UP` => `2 * q(S_T > K)`, `TOUCH_DOWN` => `2 * (1 - q(S_T > K))`. Only if barrier untouched, spot on correct side, directional tail <= 0.5, valid match, complete history. Always flag `heuristicTouchModel`.
- Barrier state: upward `max(H_t)` meets operator vs K; downward `min(L_t)` meets operator vs K. Already hit => `barrierState=alreadyHit`, `status=alreadyResolved`. Incomplete => `barrierState=unknown`, `status=insufficientData`.
- Polymarket discovery: Gamma API pagination, handle JSON-encoded array strings, associate token IDs by outcome label ("Yes"/"No"), deduplicate by `conditionId`.
- Contract parsing: deterministic regex + IANA timezone (`America/New_York`), reject ambiguous/5-min/unsupported.
- CLOB books: independent YES/NO books; simulate crossing asks for target shares; VWAP = `sum(n_i*p_i)/sum(n_i)`.
- Fees: `f(p) = r * p * (1 - p)` per share; missing schedule suppresses signal; zero only when verified.
- Discrepancy: `grossGap = qSide - VWAP`, `netGap = qSide - VWAP - feePerShare`, `bufferedGap = netGap - buffer`, `modelImpliedReturn = (qSide - (VWAP + feePerShare)) / (VWAP + feePerShare)`. Signal requires `bufferedGap >= 0.05` and all mandatory quality checks pass.
