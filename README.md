# Deribit × Polymarket Quantitative Screener (V1 — Read-Only)

> **Upstream attribution:** Built as an extension of [DimitrisAndreou/options-tools](https://github.com/DimitrisAndreou/options-tools) (Optionakias's price-realistic Dart options framework, upstream commit `f658493b`), preserving full upstream commit history and all existing strategy tools (`web/index.html`, `web/ibkr.html`).
>
> **Scope & Disclaimer:** Strictly **read-only** BTC/ETH quantitative research screener. No trade execution, no wallet integration, no authentication. Option-implied probabilities are **risk-neutral**, touch probabilities use a **reflection heuristic**, and cross-venue pricing gaps are **research signals**, not risk-free arbitrage.

---

## Part I — Trading & Quantitative Logic

### 1. Core Thesis: Cross-Venue Relative Value

Crypto prediction markets on **Polymarket** trade binary payoffs on future BTC and ETH prices (e.g., *"Will BTC be above \$58,000 on November 30 at 12:00 ET?"* or *"Will BTC reach \$70,000 in November?"*). Simultaneously, **Deribit** trades deep, liquid European option chains on the same underlying assets.

From a quantitative trading perspective, a Polymarket binary contract is structurally equivalent to either:
- A **digital (binary) European option** (`EXPIRY_ABOVE`, `EXPIRY_BELOW`), or
- A **one-touch barrier option** (`TOUCH_UP`, `TOUCH_DOWN`).

This screener extracts a model-free, market-implied probability surface directly from Deribit's linear USDC-settled option chain, maps it onto each Polymarket contract's exact strike, observation window, and resolution rules, simulates realistic order-book execution with fees on **both YES and NO sides independently**, and flags statistically meaningful dislocations only after conservative uncertainty buffers and strict data-quality gates pass.

---

### 2. Supported Contract Payoffs

| Contract Type | Resolution Semantics | Valuation Model |
|---|---|---|
| `EXPIRY_ABOVE` | Resolves YES if Binance 1m close at observation deadline $> K$ (or $\ge K$) | Terminal survival probability $q_T(K)$ |
| `EXPIRY_BELOW` | Resolves YES if Binance 1m close at observation deadline $< K$ (or $\le K$) | Terminal complement $1 - q_T(K)$ |
| `TOUCH_UP` | Resolves YES if any Binance 1m candle **High** in observation window $\ge K$ (or $> K$) | Directional reflection heuristic $2 \cdot q_T(K)$ |
| `TOUCH_DOWN` | Resolves YES if any Binance 1m candle **Low** in observation window $\le K$ (or $< K$) | Directional reflection heuristic $2 \cdot (1 - q_T(K))$ |

Unsupported contract families (5m/15m Up/Down markets, range markets, multi-asset markets, non-Binance resolution sources, or ambiguous rules) **fail closed** and are surfaced in diagnostics rather than guessed.

---

### 3. Option-Implied Probability Surface (Breeden–Litzenberger)

Consistent with `options-tools`'s realistic, non-parametric philosophy, **no Black–Scholes, parametric IV surface, or Monte Carlo assumptions** are imposed on Deribit quotes.

1. **Coherent Linear Chain Selection:**
   Only Deribit **linear USDC-settled** BTC and ETH options (`instrument_type == "linear"`, `quote_currency == "USDC"`, `settlement_currency == "USDC"`) are used. Inverse BTC/ETH-settled chains are never mixed with linear chains. Crossed or missing option quotes are rejected (never swapped or fabricated).

2. **Box-Spread Discounting:**
   For each expiry, put–call parity across common call/put strike pairs $(K_1, K_2)$ yields the market-implied discount factor $D = e^{-rT}$:
   $$D = \frac{(c(K_1) - p(K_1)) - (c(K_2) - p(K_2))}{K_2 - K_1}$$

3. **Vertical-Spread Digital Replication:**
   Reusing upstream `VerticalSpread.generateAll` and `Probabilities`, each adjacent-strike vertical spread across $[K_1, K_2]$ estimates the risk-neutral cumulative survival probability at the interval midpoint $M = \frac{K_1 + K_2}{2}$:
   $$P(S_T > M) = \frac{c(K_1) - c(K_2)}{D \cdot (K_2 - K_1)} \quad (\text{OTM calls}), \qquad P(S_T \le M) = \frac{p(K_2) - p(K_1)}{D \cdot (K_2 - K_1)} \quad (\text{OTM puts})$$
   Spreads are weighted inversely by bid–ask noise (dollar spread per unit width plus relative leg spread).

4. **Isotonic Monotonicity (PAVA):**
   Weighted **Pool Adjacent Violators Algorithm (PAVA)** isotonic regression enforces a non-increasing survival curve $q(K) = P(S_T > K) \in [0, 1]$ without discarding liquid quotes. Expiries with fewer than 3 valid points are rejected.

---

### 4. Strike & Expiry Matching (No Extrapolation)

Polymarket strikes and observation deadlines (typically 12:00 ET or 23:59 ET, converted via IANA `America/New_York` DST rules) rarely align exactly with Deribit's 08:00 UTC expiries or strike midpoints.

- **Strike interpolation:** Exact match within $10^{-9}$, otherwise linear interpolation between tightest bracketing strikes $K_1 < K < K_2$:
  $$w_K = \frac{K - K_1}{K_2 - K_1}, \qquad q(K) = q(K_1) + w_K \cdot (q(K_2) - q(K_1))$$
  *Guardrails:* Never extrapolates outside $[K_{\min}, K_{\max}]$; rejects if relative span $\frac{K_2 - K_1}{K} > 10\%$.

- **Expiry interpolation:** Exact match within 1 second, otherwise linear interpolation in UTC time between tightest bracketing expiries $T_1 < T < T_2$:
  $$w_T = \frac{T - T_1}{T_2 - T_1}, \qquad q_T(K) = (1 - w_T) \cdot q_{T_1}(K) + w_T \cdot q_{T_2}(K)$$
  *Guardrails:* No silent nearest-date fallback; rejects unbracketed expiries, bracket width $T_2 - T_1 > 72\text{h}$, or distance to either bracket $> 48\text{h}$. Interpolated matches carry `QualityFlag.interpolatedExpiry` and an extra **+2.0 pp** uncertainty buffer.

---

### 5. Touch Barrier Verification & Reflection Heuristic

For `TOUCH_UP` and `TOUCH_DOWN` contracts:
1. **Historical Barrier Check:** Complete, contiguous 1-minute Binance candles over `[observationStartUtc, min(nowUtc, expiryUtc)]` are checked against the contract's exact comparison operator (`max(High)` for `TOUCH_UP`, `min(Low)` for `TOUCH_DOWN`).
   - Verified hit → `BarrierState.alreadyHit`, `SignalStatus.alreadyResolved` (no statistical signal).
   - Any missing minute gap, incomplete boundary, or conflicting candle → `BarrierState.unknown`, `SignalStatus.insufficientData` (fails closed).
2. **Directional Reflection Heuristic (`directional_reflection_heuristic_v1`):**
   Only evaluated when the barrier is verified `untouched`, current Binance spot is on the untouched side, and the directional terminal tail satisfies $\text{directionalTail} \le 0.5$:
   $$q_{\text{touch}} = 2 \times \text{directionalTail}$$
   where $\text{directionalTail} = q_T(K)$ for `TOUCH_UP` and $1 - q_T(K)$ for `TOUCH_DOWN`. If $\text{directionalTail} > 0.5$, the pricer fails closed (`unsupportedTouchDirection`) rather than clamping to $100\%$. Every touch estimate carries `QualityFlag.heuristicTouchModel` and an **8.0 pp** uncertainty buffer.

---

### 6. Execution Cost Modeling, Discrepancy & Signal Gating

YES and NO outcomes are evaluated **independently** from their own CLOB order books (never assuming $\text{NO ask} = 1 - \text{YES ask}$, and never using midpoint prices).

1. **Order-Book Walk (Target $N = 100$ shares):**
   Crosses ascending ask levels $(p_i, n_i)$:
   $$\text{VWAP} = \frac{\sum_i n_i p_i}{\sum_i n_i}$$
   Crossed books, invalid levels, or insufficient ask depth suppress the affected side.

2. **Verified Fee Model (`crypto_fees_v2`):**
   $$f(p_i) = r \cdot (p_i(1 - p_i))^e, \qquad \text{feePerShare} = \frac{\sum_i n_i f(p_i)}{\sum_i n_i}$$
   Zero fees are only applied when explicitly verified (`feesEnabled == false`); missing fee schedules fail closed (`missingFeeSchedule`).

3. **Edge & Buffer Math (per side):**
   $$\text{grossGap} = q_{\text{side}} - \text{VWAP}$$
   $$\text{netGap} = q_{\text{side}} - (\text{VWAP} + \text{feePerShare})$$
   $$\text{bufferedGap} = \text{netGap} - \text{uncertaintyBuffer}$$
   $$\text{modelImpliedReturn} = \frac{q_{\text{side}} - (\text{VWAP} + \text{feePerShare})}{\text{VWAP} + \text{feePerShare}}$$

4. **Default Signal Hurdles (`lib/screener/config.dart`):**
   - Terminal exact expiry: `3.0 pp` buffer + `5.0 pp` min buffered gap = **8.0 pp net gap**
   - Terminal interpolated expiry: `5.0 pp` buffer + `5.0 pp` min buffered gap = **10.0 pp net gap**
   - Touch interpolated expiry: `10.0 pp` buffer + `5.0 pp` min buffered gap = **15.0 pp net gap**

5. **Mandatory Risk & Quality Gates:**
   A `researchSignal` is **suppressed** if any of the following trigger:
   - Stale Deribit or Polymarket quotes (`> 60s`), or cross-source timestamp skew (`> 30s`)
   - Missing Binance spot price, or Binance USDT vs. Deribit USDC spot basis divergence `> 0.5%` (`currencyBasisRisk`)
   - Missing fee schedule, crossed/invalid order book, insufficient depth, incomplete candle history, or contract not accepting orders

   *Note:* `settlementMismatch` (Deribit USDC index TWAP vs. Binance USDT 1m candle) is always flagged as a research-only reminder of residual settlement basis risk.

---

## Part II — System Analysis & Architecture

### 1. High-Level Data Flow

```mermaid
flowchart TD
  D["Deribit Public REST\n(USDC linear options + instruments)"] --> DA[Data Access Layer\nHttpTransport, DTOs, TTL Caches]
  P["Polymarket Gamma + CLOB\n(Discovery, Fees, YES/NO Books)"] --> DA
  B["Binance Vision REST\n(Spot + 1m Klines)"] --> DA

  DA --> CP["Deterministic Contract & Expiry Parser\n(Regex + IANA America/New_York DST)"]
  DA --> BS["Barrier State Service\n(Shared 1m Continuity + Verified Hits)"]
  DA --> UP["Upstream Dart Probabilities Engine\n(VerticalSpread + Box Discount + PAVA)"]

  CP --> PM["Pricing Layer\nStrikeMatcher, ExpirationMatcher,\nTerminalPricer, TouchPricer"]
  BS --> PM
  UP --> PM

  PM --> EV["Evaluation Layer\nOrderBookEvaluator, FeeCalculator,\nQualityValidator, DiscrepancyCalculator"]
  DA --> EV

  EV --> SC["PolymarketScanner Orchestrator\n(Bounded Concurrency, Error Isolation)"]
  SC --> CLI["CLI + Exporter\n(bin/polymarket_scan.dart)"]
  SC --> GW["Dart JS Interop Gateway\n(lib/screener/gateway.dart)"]
  GW --> UI["Static Web UI\n(web/polymarket.{html,js,css})"]
  UI -. "Same-origin / Worker CORS Proxy" .-> WK["Read-Only Allowlisted Proxy\n(worker/screener.js + docker/server.mjs)"]
```

### 2. Architectural Principles & Module Boundaries

| Layer | Directory | Responsibility | Strict Boundary Rules |
|---|---|---|---|
| **Domain & Config** | `lib/screener/{models,providers,config}.dart` | Immutable UTC models, enums, provider interfaces, validated `ScanConfig` | Pure Dart only; zero `http`, `dart:io`, or `dart:js_interop` imports |
| **Data Access** | `lib/screener/data/` | `HttpTransport` (semaphore-bounded GET, timeout, 429 `Retry-After`), `DeribitProvider`, `PolymarketClient`, `BinanceClient` | Never computes pricing or signals; preserves truthful source timestamps |
| **Contracts** | `lib/screener/contracts/` | `ContractParser`, `ExpirationParser` (`package:timezone`), `BarrierStateService` | Deterministic, offline, fail-closed on DST gaps/folds and rule conflicts |
| **Pricing** | `lib/screener/pricing/` | `StrikeMatcher`, `ExpirationMatcher`, `TerminalPricer`, `TouchPricer` | Pure mathematical functions; no network or system clock access |
| **Evaluation** | `lib/screener/evaluation/` | `OrderBookEvaluator`, `FeeCalculator`, `QualityValidator`, `DiscrepancyCalculator` | Pure business logic; independent YES/NO books; fail-closed suppression |
| **Orchestration** | `lib/screener/scanner.dart` | `PolymarketScanner`: discovery cache, per-asset surface/spot/candle grouping, bounded concurrency (max 4), per-market fault isolation | Coordinates providers & services without owning math rules |
| **Delivery** | `bin/polymarket_scan.dart`, `lib/screener/{export,gateway}.dart`, `web/polymarket.*` | CLI (JSON/CSV, exit codes `0/1/2/3`), Dart-to-JS gateway, vanilla HTML/CSS/JS dashboard | Zero financial math in JavaScript; presentation/filtering/export only |
| **CORS / Runtime** | `worker/screener.js`, `docker/server.mjs`, `Dockerfile`, `docker-compose.yml` | Strictly allowlisted 7-route read-only proxy (`GET`/`OPTIONS` only, origin allowlist, 12s timeout, 10 MiB cap, no credentials) + static server | No arbitrary URL proxying, no cookies/auth forwarding, no write methods |

### 3. Upstream Modifications & Isolation

- **Targeted upstream fix (`lib/data/deribit.dart`):** Updated legacy `_parseDate` from `09:00 UTC .toLocal()` to `08:00 UTC` (standard Deribit option expiry). The screener itself uses authoritative epoch-ms `expiration_timestamp` from Deribit `get_instruments`.
- **Zero regressions:** All **111** original upstream `options-tools` tests continue to pass alongside **162** new deterministic screener unit, fixture, and CLI tests (**273/273** total).
- **Preapproved dependency:** Added `timezone: ^0.9.4` in `pubspec.yaml` for IANA `America/New_York` DST resolution.

### 4. Security & Operational Safeguards

- **Read-only by construction:** No trading, order placement, wallet, private key, or authentication endpoints exist anywhere in Dart, JS, or Worker code.
- **Hardened CORS Proxy (`worker/screener.js`):** Allows only `GET`/`OPTIONS` across 7 exact public market-data routes (`/polymarket/markets`, `/polymarket/book`, `/polymarket/fees`, `/binance/klines`, `/binance/spot`, `/deribit/options`, `/deribit/instruments`) with strict query-parameter allowlists, origin allowlisting, redirect blocking (`redirect: 'manual'`), 12-second `AbortController` timeout, and 10 MiB response cap.
- **Fault Isolation:** Single market parsing, order-book, or asset-level failures are captured in structured row/scan diagnostics without invalidating unrelated contracts.

---

## Part III — Running Locally (Docker, Web UI & CLI)

### 1. Run the Live Web Application in Docker (Recommended)

Runs the compiled static Web UI **and** the same-origin read-only proxy on `http://localhost:8080` (zero browser CORS issues):

```bash
docker compose up -d --build
```

Then open **http://localhost:8080/polymarket.html** in your browser.
- `Proxy Base URL` auto-defaults to `http://localhost:8080` on localhost and runs an immediate live scan of active BTC & ETH markets.
- Use **Research Signals** and **All Matched Contracts** tabs, click any row for full resolution rules and YES/NO execution breakdowns, toggle **Auto-Refresh (30s)**, or export JSON/CSV.

```bash
docker compose logs -f screener-web   # inspect container logs
docker compose down                   # stop container
```

### 2. Run the CLI Scanner (Docker or Local Dart)

```bash
# Live scan inside Docker CLI container
docker compose --profile cli run --rm screener-cli \
  --assets BTC,ETH --max-dte 7 --min-gap 0.05 --shares 100 --format json --verbose

# Offline deterministic fixture scan (local Dart)
dart run bin/polymarket_scan.dart --fixtures test/screener/fixtures --format json

# Full test suite (273 tests: 111 upstream + 162 screener)
dart test
```

### 3. Production Static Build (GitHub Pages)

```bash
dart run build_runner build --release -o web:docs
```

---

## Part IV — Upstream `options-tools`

This repository builds directly on [DimitrisAndreou/options-tools](https://github.com/DimitrisAndreou/options-tools) (Optionakias). The original strategy visualizer (`web/index.html`) and IBKR PnL aggregator (`web/ibkr.html`) remain intact and unmodified in behavior. See [architecture/V1_SPEC.md](architecture/V1_SPEC.md) and [architecture/BASELINE.md](architecture/BASELINE.md) for the full V1 engineering specification and upstream audit.
