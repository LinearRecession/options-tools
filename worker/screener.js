/**
 * Endpoint-restricted, strictly read-only Cloudflare Worker for the
 * Deribit x Polymarket Screener (V1_SPEC TASK-13).
 *
 * Security properties:
 * - Read-only: only GET and OPTIONS are accepted (all other methods -> 405).
 * - Explicit CORS origin allowlist via env.ALLOWED_ORIGINS with safe defaults
 *   (http://localhost:*, http://127.0.0.1:*, https://*.github.io).
 * - Never sends Access-Control-Allow-Credentials, never forwards cookies or
 *   Authorization headers, and strips Set-Cookie from upstream responses.
 * - Strictly allowlisted routes and validated query parameters only; arbitrary
 *   URLs, unknown routes, and path traversal attempts are rejected with 404.
 * - Enforces upstream fetch timeout (12s via AbortController), disables
 *   upstream redirects, and caps response body size at 10 MiB.
 */

const UPSTREAM_TIMEOUT_MS = 12_000;
const MAX_RESPONSE_BYTES = 10 * 1024 * 1024; // 10 MiB

const DEFAULT_ALLOWED_ORIGINS = [
  'http://localhost:*',
  'http://127.0.0.1:*',
  'https://*.github.io',
];

const ALLOWED_METHODS = 'GET, OPTIONS';
const ALLOWED_REQUEST_HEADERS = 'Accept, Content-Type';

const BOOLEAN_VALUES = new Set(['true', 'false']);
const BINANCE_SYMBOLS = new Set(['BTCUSDT', 'ETHUSDT']);
const TOKEN_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const CONDITION_ID_PATTERN = /^(?:0x)?[A-Za-z0-9_-]{1,128}$/;
const INTEGER_PATTERN = /^\d+$/;
const PATH_TRAVERSAL_PATTERN = /(?:^|\/)\.\.(?:\/|$)|%2e%2e|%2f|%5c|\\|\/\//i;

function parseBoundedInt(raw, min, max, paramName) {
  if (!INTEGER_PATTERN.test(raw)) {
    return { error: `Invalid integer for "${paramName}"` };
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    return { error: `Parameter "${paramName}" must be between ${min} and ${max}` };
  }
  return { value: String(value) };
}

function rejectUnknownParams(searchParams, allowedKeys) {
  for (const key of searchParams.keys()) {
    if (!allowedKeys.has(key)) {
      return `Unsupported query parameter "${key}"`;
    }
  }
  return null;
}

function getSingleParam(searchParams, key) {
  const values = searchParams.getAll(key);
  if (values.length === 0) {
    return { present: false, value: null };
  }
  if (values.length > 1) {
    return { error: `Duplicate query parameter "${key}" is not allowed` };
  }
  return { present: true, value: values[0] };
}

/**
 * Strictly allowlisted route definitions.
 * Each validator inspects incoming URLSearchParams and returns either:
 *   { params: URLSearchParams } on success
 *   { error: string }           on validation failure (HTTP 400)
 */
const ROUTES = Object.freeze({
  '/polymarket/markets': {
    upstream: 'https://gamma-api.polymarket.com/markets',
    validate(searchParams) {
      const allowed = new Set([
        'closed',
        'active',
        'end_date_min',
        'end_date_max',
        'order',
        'ascending',
        'limit',
        'offset',
      ]);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const out = new URLSearchParams();

      for (const boolKey of ['closed', 'active', 'ascending']) {
        const res = getSingleParam(searchParams, boolKey);
        if (res.error) return res;
        if (res.present) {
          if (!BOOLEAN_VALUES.has(res.value)) {
            return { error: `Parameter "${boolKey}" must be "true" or "false"` };
          }
          out.set(boolKey, res.value);
        }
      }

      const isoUtcPattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/;
      for (const dateKey of ['end_date_min', 'end_date_max']) {
        const res = getSingleParam(searchParams, dateKey);
        if (res.error) return res;
        if (res.present) {
          if (!isoUtcPattern.test(res.value)) {
            return { error: `Parameter "${dateKey}" must be an ISO-8601 UTC timestamp` };
          }
          out.set(dateKey, res.value);
        }
      }

      const orderRes = getSingleParam(searchParams, 'order');
      if (orderRes.error) return orderRes;
      if (orderRes.present) {
        const allowedOrders = new Set(['volume24hr', 'volume', 'liquidity', 'endDate']);
        if (!allowedOrders.has(orderRes.value)) {
          return { error: 'Parameter "order" is not in the allowlist' };
        }
        out.set('order', orderRes.value);
      }

      const limitRes = getSingleParam(searchParams, 'limit');
      if (limitRes.error) return limitRes;
      if (limitRes.present) {
        const parsed = parseBoundedInt(limitRes.value, 1, 500, 'limit');
        if (parsed.error) return parsed;
        out.set('limit', parsed.value);
      }

      const offsetRes = getSingleParam(searchParams, 'offset');
      if (offsetRes.error) return offsetRes;
      if (offsetRes.present) {
        const parsed = parseBoundedInt(offsetRes.value, 0, 100_000, 'offset');
        if (parsed.error) return parsed;
        out.set('offset', parsed.value);
      }

      return { params: out };
    },
  },

  '/polymarket/book': {
    upstream: 'https://clob.polymarket.com/book',
    validate(searchParams) {
      const allowed = new Set(['token_id']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const tokenRes = getSingleParam(searchParams, 'token_id');
      if (tokenRes.error) return tokenRes;
      if (!tokenRes.present || !TOKEN_ID_PATTERN.test(tokenRes.value)) {
        return { error: 'Parameter "token_id" is required and must be a valid alphanumeric token ID' };
      }

      const out = new URLSearchParams();
      out.set('token_id', tokenRes.value);
      return { params: out };
    },
  },

  '/polymarket/fees': {
    upstream: 'https://clob.polymarket.com/fee-rate',
    validate(searchParams) {
      const allowed = new Set(['token_id', 'condition_id']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const tokenRes = getSingleParam(searchParams, 'token_id');
      if (tokenRes.error) return tokenRes;
      const conditionRes = getSingleParam(searchParams, 'condition_id');
      if (conditionRes.error) return conditionRes;

      if (!tokenRes.present && !conditionRes.present) {
        return { error: 'At least one of "token_id" or "condition_id" is required' };
      }

      const out = new URLSearchParams();
      if (tokenRes.present) {
        if (!TOKEN_ID_PATTERN.test(tokenRes.value)) {
          return { error: 'Parameter "token_id" must be a valid alphanumeric token ID' };
        }
        out.set('token_id', tokenRes.value);
      }
      if (conditionRes.present) {
        if (!CONDITION_ID_PATTERN.test(conditionRes.value)) {
          return { error: 'Parameter "condition_id" must be a valid condition ID' };
        }
        out.set('condition_id', conditionRes.value);
      }

      return { params: out };
    },
  },

  '/binance/klines': {
    upstream: 'https://data-api.binance.vision/api/v3/klines',
    validate(searchParams) {
      const allowed = new Set(['symbol', 'interval', 'startTime', 'endTime', 'limit']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const symbolRes = getSingleParam(searchParams, 'symbol');
      if (symbolRes.error) return symbolRes;
      if (!symbolRes.present || !BINANCE_SYMBOLS.has(symbolRes.value)) {
        return { error: 'Parameter "symbol" must be "BTCUSDT" or "ETHUSDT"' };
      }

      const intervalRes = getSingleParam(searchParams, 'interval');
      if (intervalRes.error) return intervalRes;
      if (!intervalRes.present || intervalRes.value !== '1m') {
        return { error: 'Parameter "interval" must be "1m"' };
      }

      const out = new URLSearchParams();
      out.set('symbol', symbolRes.value);
      out.set('interval', '1m');

      let startMs = null;
      let endMs = null;

      const startRes = getSingleParam(searchParams, 'startTime');
      if (startRes.error) return startRes;
      if (startRes.present) {
        const parsed = parseBoundedInt(startRes.value, 1, Number.MAX_SAFE_INTEGER, 'startTime');
        if (parsed.error) return parsed;
        startMs = Number(parsed.value);
        out.set('startTime', parsed.value);
      }

      const endRes = getSingleParam(searchParams, 'endTime');
      if (endRes.error) return endRes;
      if (endRes.present) {
        const parsed = parseBoundedInt(endRes.value, 1, Number.MAX_SAFE_INTEGER, 'endTime');
        if (parsed.error) return parsed;
        endMs = Number(parsed.value);
        out.set('endTime', parsed.value);
      }

      if (startMs !== null && endMs !== null && endMs < startMs) {
        return { error: 'Parameter "endTime" must be greater than or equal to "startTime"' };
      }

      const limitRes = getSingleParam(searchParams, 'limit');
      if (limitRes.error) return limitRes;
      if (limitRes.present) {
        const parsed = parseBoundedInt(limitRes.value, 1, 1000, 'limit');
        if (parsed.error) return parsed;
        out.set('limit', parsed.value);
      }

      return { params: out };
    },
  },

  '/binance/spot': {
    upstream: 'https://data-api.binance.vision/api/v3/ticker/price',
    validate(searchParams) {
      const allowed = new Set(['symbol']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const symbolRes = getSingleParam(searchParams, 'symbol');
      if (symbolRes.error) return symbolRes;
      if (!symbolRes.present || !BINANCE_SYMBOLS.has(symbolRes.value)) {
        return { error: 'Parameter "symbol" must be "BTCUSDT" or "ETHUSDT"' };
      }

      const out = new URLSearchParams();
      out.set('symbol', symbolRes.value);
      return { params: out };
    },
  },

  '/deribit/options': {
    upstream: 'https://www.deribit.com/api/v2/public/get_book_summary_by_currency',
    validate(searchParams) {
      const allowed = new Set(['currency', 'kind']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const currencyRes = getSingleParam(searchParams, 'currency');
      if (currencyRes.error) return currencyRes;
      if (currencyRes.present && currencyRes.value !== 'USDC') {
        return { error: 'Parameter "currency" must be "USDC"' };
      }

      const kindRes = getSingleParam(searchParams, 'kind');
      if (kindRes.error) return kindRes;
      if (kindRes.present && kindRes.value !== 'option') {
        return { error: 'Parameter "kind" must be "option"' };
      }

      const out = new URLSearchParams();
      out.set('currency', 'USDC');
      out.set('kind', 'option');
      return { params: out };
    },
  },

  '/deribit/instruments': {
    upstream: 'https://www.deribit.com/api/v2/public/get_instruments',
    validate(searchParams) {
      const allowed = new Set(['currency', 'kind', 'expired']);
      const unknownErr = rejectUnknownParams(searchParams, allowed);
      if (unknownErr) return { error: unknownErr };

      const currencyRes = getSingleParam(searchParams, 'currency');
      if (currencyRes.error) return currencyRes;
      if (currencyRes.present && currencyRes.value !== 'USDC') {
        return { error: 'Parameter "currency" must be "USDC"' };
      }

      const kindRes = getSingleParam(searchParams, 'kind');
      if (kindRes.error) return kindRes;
      if (kindRes.present && kindRes.value !== 'option') {
        return { error: 'Parameter "kind" must be "option"' };
      }

      const expiredRes = getSingleParam(searchParams, 'expired');
      if (expiredRes.error) return expiredRes;
      if (expiredRes.present && expiredRes.value !== 'false') {
        return { error: 'Parameter "expired" must be "false"' };
      }

      const out = new URLSearchParams();
      out.set('currency', 'USDC');
      out.set('kind', 'option');
      out.set('expired', 'false');
      return { params: out };
    },
  },
});

function parseAllowedOrigins(env) {
  const raw = env && typeof env.ALLOWED_ORIGINS === 'string' ? env.ALLOWED_ORIGINS.trim() : '';
  if (!raw) {
    return DEFAULT_ALLOWED_ORIGINS;
  }
  return raw
    .split(',')
    .map((entry) => entry.trim())
    .filter((entry) => entry.length > 0 && entry !== '*');
}

function escapeRegExp(str) {
  return str.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function originMatchesPattern(origin, pattern) {
  if (pattern === origin) {
    return true;
  }

  // Support port wildcard: e.g. http://localhost:* or http://127.0.0.1:*
  if (pattern.endsWith(':*')) {
    const prefix = pattern.slice(0, -2);
    const regex = new RegExp(`^${escapeRegExp(prefix)}(?::\\d{1,5})?$`);
    return regex.test(origin);
  }

  // Support single-label subdomain wildcard: e.g. https://*.github.io
  const wildcardSubdomainMatch = /^(https?):\/\/\*\.([a-z0-9.-]+)(?::(\d{1,5}))?$/i.exec(pattern);
  if (wildcardSubdomainMatch) {
    const [, scheme, hostSuffix, port] = wildcardSubdomainMatch;
    const portPart = port ? `:${escapeRegExp(port)}` : '';
    const regex = new RegExp(
      `^${escapeRegExp(scheme.toLowerCase())}://[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.${escapeRegExp(hostSuffix.toLowerCase())}${portPart}$`,
      'i'
    );
    return regex.test(origin);
  }

  return false;
}

function isOriginAllowed(origin, env) {
  if (!origin) {
    return false;
  }
  let parsed;
  try {
    parsed = new URL(origin);
  } catch {
    return false;
  }
  // Origin header must be strictly scheme + host (+ optional port) with no path/query/userinfo.
  if (parsed.origin !== origin) {
    return false;
  }
  const patterns = parseAllowedOrigins(env);
  return patterns.some((pattern) => originMatchesPattern(origin, pattern));
}

function buildSecurityAndCorsHeaders(allowedOrigin, extraHeaders = {}) {
  const headers = new Headers(extraHeaders);
  headers.set('Vary', 'Origin');
  headers.set('X-Content-Type-Options', 'nosniff');
  headers.set('Cache-Control', 'no-store');
  if (allowedOrigin) {
    headers.set('Access-Control-Allow-Origin', allowedOrigin);
    headers.set('Access-Control-Allow-Methods', ALLOWED_METHODS);
    headers.set('Access-Control-Allow-Headers', ALLOWED_REQUEST_HEADERS);
    headers.set('Access-Control-Max-Age', '86400');
  }
  // Explicitly never set Access-Control-Allow-Credentials.
  headers.delete('Access-Control-Allow-Credentials');
  headers.delete('Set-Cookie');
  return headers;
}

function jsonError(status, message, allowedOrigin, extraHeaders = {}) {
  const headers = buildSecurityAndCorsHeaders(allowedOrigin, {
    'Content-Type': 'application/json; charset=utf-8',
    ...extraHeaders,
  });
  return new Response(JSON.stringify({ error: message }), { status, headers });
}

function extractRawPathname(requestUrl) {
  const schemeEnd = requestUrl.indexOf('://');
  if (schemeEnd === -1) {
    return '';
  }
  const pathStart = requestUrl.indexOf('/', schemeEnd + 3);
  if (pathStart === -1) {
    return '/';
  }
  const queryStart = requestUrl.indexOf('?', pathStart);
  const hashStart = requestUrl.indexOf('#', pathStart);
  let end = requestUrl.length;
  if (queryStart !== -1 && queryStart < end) end = queryStart;
  if (hashStart !== -1 && hashStart < end) end = hashStart;
  return requestUrl.slice(pathStart, end);
}

async function readBoundedBody(upstreamResponse, maxBytes) {
  const contentLengthHeader = upstreamResponse.headers.get('Content-Length');
  if (contentLengthHeader !== null) {
    const declaredLength = Number(contentLengthHeader);
    if (Number.isFinite(declaredLength) && declaredLength > maxBytes) {
      if (upstreamResponse.body && typeof upstreamResponse.body.cancel === 'function') {
        await upstreamResponse.body.cancel();
      }
      return { tooLarge: true };
    }
  }

  if (upstreamResponse.body && typeof upstreamResponse.body.getReader === 'function') {
    const reader = upstreamResponse.body.getReader();
    const chunks = [];
    let totalBytes = 0;

    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        const chunk = value instanceof Uint8Array ? value : new Uint8Array(value);
        totalBytes += chunk.byteLength;
        if (totalBytes > maxBytes) {
          await reader.cancel();
          return { tooLarge: true };
        }
        chunks.push(chunk);
      }
    } finally {
      reader.releaseLock();
    }

    const merged = new Uint8Array(totalBytes);
    let offset = 0;
    for (const chunk of chunks) {
      merged.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return { tooLarge: false, body: merged };
  }

  const buf = await upstreamResponse.arrayBuffer();
  if (buf.byteLength > maxBytes) {
    return { tooLarge: true };
  }
  return { tooLarge: false, body: new Uint8Array(buf) };
}

export default {
  async fetch(request, env, _ctx) {
    const origin = request.headers.get('Origin');
    let allowedOrigin = null;

    if (origin !== null) {
      if (!isOriginAllowed(origin, env)) {
        return jsonError(403, 'Origin not allowed', null);
      }
      allowedOrigin = origin;
    }

    if (request.method === 'OPTIONS') {
      const headers = buildSecurityAndCorsHeaders(allowedOrigin, {
        Allow: ALLOWED_METHODS,
      });
      return new Response(null, { status: 204, headers });
    }

    if (request.method !== 'GET') {
      return jsonError(405, 'Method not allowed; this worker is strictly read-only', allowedOrigin, {
        Allow: ALLOWED_METHODS,
      });
    }

    const rawPathname = extractRawPathname(request.url);
    if (PATH_TRAVERSAL_PATTERN.test(rawPathname)) {
      return jsonError(404, 'Route not found', allowedOrigin);
    }

    let url;
    try {
      url = new URL(request.url);
    } catch {
      return jsonError(400, 'Malformed request URL', allowedOrigin);
    }

    const route = Object.prototype.hasOwnProperty.call(ROUTES, url.pathname)
      ? ROUTES[url.pathname]
      : null;

    if (!route) {
      return jsonError(404, 'Route not found', allowedOrigin);
    }

    const validation = route.validate(url.searchParams);
    if (validation.error) {
      return jsonError(400, validation.error, allowedOrigin);
    }

    const upstreamUrl = new URL(route.upstream);
    upstreamUrl.search = validation.params.toString();

    const upstreamHeaders = new Headers({
      Accept: 'application/json',
      'User-Agent': 'options-tools-screener-worker/1.0',
    });

    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), UPSTREAM_TIMEOUT_MS);

    let upstreamResponse;
    try {
      upstreamResponse = await fetch(upstreamUrl.toString(), {
        method: 'GET',
        headers: upstreamHeaders,
        redirect: 'manual',
        signal: controller.signal,
      });
    } catch (err) {
      clearTimeout(timeoutId);
      if (err && err.name === 'AbortError') {
        return jsonError(504, 'Upstream request timed out', allowedOrigin);
      }
      return jsonError(502, 'Upstream fetch failed', allowedOrigin);
    }

    if (upstreamResponse.status >= 300 && upstreamResponse.status < 400) {
      clearTimeout(timeoutId);
      if (upstreamResponse.body && typeof upstreamResponse.body.cancel === 'function') {
        await upstreamResponse.body.cancel();
      }
      return jsonError(502, 'Upstream redirects are not permitted', allowedOrigin);
    }

    let readResult;
    try {
      readResult = await readBoundedBody(upstreamResponse, MAX_RESPONSE_BYTES);
    } catch (err) {
      if (err && err.name === 'AbortError') {
        return jsonError(504, 'Upstream response timed out', allowedOrigin);
      }
      return jsonError(502, 'Failed to read upstream response', allowedOrigin);
    } finally {
      clearTimeout(timeoutId);
    }

    if (readResult.tooLarge) {
      return jsonError(502, 'Upstream response exceeds maximum allowed size', allowedOrigin);
    }

    const upstreamContentType = upstreamResponse.headers.get('Content-Type') || '';
    const safeContentType = upstreamContentType.toLowerCase().includes('json')
      ? upstreamContentType
      : 'application/json; charset=utf-8';

    const responseHeaders = buildSecurityAndCorsHeaders(allowedOrigin, {
      'Content-Type': safeContentType,
    });

    return new Response(readResult.body, {
      status: upstreamResponse.status,
      headers: responseHeaders,
    });
  },
};
