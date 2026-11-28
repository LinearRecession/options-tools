'use strict';

/**
 * Deribit x Polymarket Screener (V1 — Read-Only) Frontend Controller.
 *
 * Strictly presentation, filtering, sorting, and export only.
 * Zero financial or pricing calculations are performed in JavaScript;
 * all probability, order-book, fee, and discrepancy math stays in Dart.
 */

const PROXY_STORAGE_KEY = 'pm_screener_proxy_base_url';
const AUTO_REFRESH_INTERVAL_MS = 30000;

const state = {
  dartReady: false,
  latestScanId: 0,
  isScanning: false,
  autoRefreshTimerId: null,
  activeTab: 'signals',
  sortField: 'bestBufferedGap',
  sortDir: 'desc',
  lastScanResult: null,
  selectedConditionId: null,
};

const dom = {};

function cacheDom() {
  dom.statusPill = document.getElementById('scan-status-pill');
  dom.assetBtc = document.getElementById('asset-btc');
  dom.assetEth = document.getElementById('asset-eth');
  dom.contractTypeFilter = document.getElementById('contract-type-filter');
  dom.maxDteInput = document.getElementById('max-dte-input');
  dom.minGapInput = document.getElementById('min-gap-input');
  dom.targetSharesInput = document.getElementById('target-shares-input');
  dom.proxyUrlInput = document.getElementById('proxy-url-input');
  dom.refreshBtn = document.getElementById('refresh-btn');
  dom.autoRefreshToggle = document.getElementById('auto-refresh-toggle');
  dom.autoRefreshHint = document.getElementById('auto-refresh-hint');
  dom.searchFilterInput = document.getElementById('search-filter-input');
  dom.exportJsonBtn = document.getElementById('export-json-btn');
  dom.exportCsvBtn = document.getElementById('export-csv-btn');

  dom.errorBanner = document.getElementById('error-banner');
  dom.diagnosticsBanner = document.getElementById('diagnostics-banner');

  dom.kpiTotal = document.getElementById('kpi-total-contracts');
  dom.kpiSignals = document.getElementById('kpi-research-signals');
  dom.kpiStale = document.getElementById('kpi-stale-insufficient');
  dom.kpiRejected = document.getElementById('kpi-rejected-unsupported');
  dom.kpiLastScan = document.getElementById('kpi-last-scan');

  dom.tabSignals = document.getElementById('tab-signals');
  dom.tabAll = document.getElementById('tab-all');
  dom.tabSignalsCount = document.getElementById('tab-signals-count');
  dom.tabAllCount = document.getElementById('tab-all-count');

  dom.signalsSection = document.getElementById('signals-section');
  dom.allContractsSection = document.getElementById('all-contracts-section');
  dom.signalsTbody = document.getElementById('signals-tbody');
  dom.allContractsTbody = document.getElementById('all-contracts-tbody');

  dom.rejectedCountBadge = document.getElementById('rejected-count-badge');
  dom.rejectedTbody = document.getElementById('rejected-tbody');

  dom.drawerBackdrop = document.getElementById('detail-backdrop');
  dom.drawer = document.getElementById('detail-drawer');
  dom.drawerTitle = document.getElementById('drawer-title');
  dom.drawerSubtitle = document.getElementById('drawer-subtitle');
  dom.drawerBody = document.getElementById('drawer-body');
  dom.drawerCloseBtn = document.getElementById('drawer-close-btn');
}

function loadSavedProxyUrl() {
  try {
    const saved = window.localStorage.getItem(PROXY_STORAGE_KEY);
    if (saved) {
      dom.proxyUrlInput.value = saved;
      return;
    }
  } catch (_) {
    // Ignore localStorage access errors in restricted environments.
  }
  const host = window.location.hostname;
  if (
    (host === 'localhost' || host === '127.0.0.1') &&
    window.location.origin.startsWith('http')
  ) {
    dom.proxyUrlInput.value = window.location.origin;
  }
}

function saveProxyUrl(url) {
  try {
    const trimmed = (url || '').trim();
    if (trimmed) {
      window.localStorage.setItem(PROXY_STORAGE_KEY, trimmed);
    } else {
      window.localStorage.removeItem(PROXY_STORAGE_KEY);
    }
  } catch (_) {
    // Ignore localStorage access errors in restricted environments.
  }
}

function setStatusPill(text, variant) {
  dom.statusPill.textContent = text;
  dom.statusPill.className = `pm-status-pill pm-status-${variant}`;
}

function showError(message) {
  if (!message) {
    dom.errorBanner.classList.add('pm-hidden');
    dom.errorBanner.textContent = '';
    return;
  }
  dom.errorBanner.textContent = message;
  dom.errorBanner.classList.remove('pm-hidden');
}

function showDiagnostics(diagnostics) {
  if (!diagnostics || diagnostics.length === 0) {
    dom.diagnosticsBanner.classList.add('pm-hidden');
    dom.diagnosticsBanner.innerHTML = '';
    return;
  }
  const items = diagnostics
    .map((msg) => `<li>${escapeHtml(String(msg))}</li>`)
    .join('');
  dom.diagnosticsBanner.innerHTML =
    `<strong>Scan Diagnostics (${diagnostics.length}):</strong><ul>${items}</ul>`;
  dom.diagnosticsBanner.classList.remove('pm-hidden');
}

function escapeHtml(value) {
  if (value === null || value === undefined) return '';
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function readScanConfigFromControls(scanId, forceRefreshMarkets) {
  const assets = [];
  if (dom.assetBtc.checked) assets.push('btc');
  if (dom.assetEth.checked) assets.push('eth');
  if (assets.length === 0) {
    throw new Error('Select at least one asset (BTC or ETH).');
  }

  const maxDteDays = Number.parseFloat(dom.maxDteInput.value);
  if (!Number.isFinite(maxDteDays) || maxDteDays <= 0) {
    throw new Error('Max DTE (days) must be a positive number.');
  }

  const minGapPct = Number.parseFloat(dom.minGapInput.value);
  if (!Number.isFinite(minGapPct) || minGapPct < 0 || minGapPct > 100) {
    throw new Error('Min buffered gap (%) must be between 0 and 100.');
  }

  const targetShares = Number.parseFloat(dom.targetSharesInput.value);
  if (!Number.isFinite(targetShares) || targetShares <= 0) {
    throw new Error('Target shares must be a positive number.');
  }

  const proxyBaseUrl = dom.proxyUrlInput.value.trim();
  saveProxyUrl(proxyBaseUrl);

  return {
    scanId,
    assets,
    maxContractDteSeconds: Math.round(maxDteDays * 86400),
    minBufferedGap: minGapPct / 100.0,
    targetEvaluationShares: targetShares,
    proxyBaseUrl,
    forceRefreshMarkets: Boolean(forceRefreshMarkets),
  };
}

async function runScan({ forceRefreshMarkets = false } = {}) {
  if (!state.dartReady || typeof window.scanPolymarketDart !== 'function') {
    showError('Dart screening engine is not ready yet.');
    return;
  }

  let config;
  const scanId = ++state.latestScanId;
  try {
    config = readScanConfigFromControls(scanId, forceRefreshMarkets);
  } catch (err) {
    showError(err.message || String(err));
    return;
  }

  showError('');
  state.isScanning = true;
  dom.refreshBtn.disabled = true;
  setStatusPill('Scanning…', 'loading');

  try {
    const rawJson = await window.scanPolymarketDart(JSON.stringify(config));

    // Discard obsolete responses if a newer scan was triggered while awaiting.
    if (scanId !== state.latestScanId) {
      return;
    }

    const result = JSON.parse(rawJson);
    if (result.superseded === true || result.scanId !== state.latestScanId) {
      return;
    }

    state.lastScanResult = result;
    dom.exportJsonBtn.disabled = false;
    dom.exportCsvBtn.disabled = false;

    showDiagnostics(result.diagnostics || []);
    renderAll();
    setStatusPill('Up to date', 'ok');
  } catch (err) {
    if (scanId !== state.latestScanId) {
      return;
    }
    const message = err && err.message ? err.message : String(err);
    showError(`Scan failed: ${message}`);
    setStatusPill('Scan error', 'error');
  } finally {
    if (scanId === state.latestScanId) {
      state.isScanning = false;
      dom.refreshBtn.disabled = false;
    }
  }
}

function toggleAutoRefresh() {
  if (state.autoRefreshTimerId !== null) {
    window.clearInterval(state.autoRefreshTimerId);
    state.autoRefreshTimerId = null;
  }

  if (dom.autoRefreshToggle.checked) {
    dom.autoRefreshHint.textContent = 'Polling every 30s';
    state.autoRefreshTimerId = window.setInterval(() => {
      runScan({ forceRefreshMarkets: false });
    }, AUTO_REFRESH_INTERVAL_MS);
  } else {
    dom.autoRefreshHint.textContent = '';
  }
}

function switchTab(tabName) {
  state.activeTab = tabName;
  const isSignals = tabName === 'signals';

  dom.tabSignals.classList.toggle('pm-tab-active', isSignals);
  dom.tabSignals.setAttribute('aria-selected', String(isSignals));
  dom.tabAll.classList.toggle('pm-tab-active', !isSignals);
  dom.tabAll.setAttribute('aria-selected', String(!isSignals));

  dom.signalsSection.classList.toggle('pm-hidden', !isSignals);
  dom.allContractsSection.classList.toggle('pm-hidden', isSignals);
}

// --- Display Extraction Helpers (No Financial Math) ---

function getBestOutcomeForDisplay(row) {
  const yes = row.yes;
  const no = row.no;
  const yesGap = yes && typeof yes.bufferedGap === 'number' ? yes.bufferedGap : null;
  const noGap = no && typeof no.bufferedGap === 'number' ? no.bufferedGap : null;

  if (yesGap === null && noGap === null) return null;
  if (yesGap === null) return { side: 'NO', evalObj: no, gap: noGap };
  if (noGap === null) return { side: 'YES', evalObj: yes, gap: yesGap };
  return yesGap >= noGap
    ? { side: 'YES', evalObj: yes, gap: yesGap }
    : { side: 'NO', evalObj: no, gap: noGap };
}

function getRemainingHoursForDisplay(row, scannedAtUtc) {
  if (!row.contract || !row.contract.expiryUtc || !scannedAtUtc) return null;
  const expMs = Date.parse(row.contract.expiryUtc);
  const scanMs = Date.parse(scannedAtUtc);
  if (!Number.isFinite(expMs) || !Number.isFinite(scanMs)) return null;
  return (expMs - scanMs) / 3600000;
}

function getDataAgeSecondsForDisplay(row, scannedAtUtc) {
  if (!scannedAtUtc) return null;
  const scanMs = Date.parse(scannedAtUtc);
  if (!Number.isFinite(scanMs)) return null;

  const timestamps = [
    row.deribitObservedAtUtc,
    row.yesOrderBook && (row.yesOrderBook.exchangeTimestampUtc || row.yesOrderBook.receivedAtUtc),
    row.noOrderBook && (row.noOrderBook.exchangeTimestampUtc || row.noOrderBook.receivedAtUtc),
  ]
    .filter(Boolean)
    .map((ts) => Date.parse(ts))
    .filter((ms) => Number.isFinite(ms));

  if (timestamps.length === 0) return null;
  const oldestMs = Math.min(...timestamps);
  return Math.max(0, Math.round((scanMs - oldestMs) / 1000));
}

function getEvaluatedLiquidityShares(row) {
  const best = getBestOutcomeForDisplay(row);
  if (best && best.evalObj && typeof best.evalObj.evaluatedShares === 'number') {
    return best.evalObj.evaluatedShares;
  }
  const yesShares = row.yes && typeof row.yes.evaluatedShares === 'number' ? row.yes.evaluatedShares : null;
  const noShares = row.no && typeof row.no.evaluatedShares === 'number' ? row.no.evaluatedShares : null;
  if (yesShares !== null && noShares !== null) return Math.max(yesShares, noShares);
  return yesShares !== null ? yesShares : noShares;
}

// --- Formatting Helpers ---

function formatStrike(strike) {
  if (typeof strike !== 'number' || !Number.isFinite(strike)) return '—';
  const decimals = strike >= 1000 ? 0 : 2;
  return '$' + strike.toLocaleString('en-US', {
    minimumFractionDigits: decimals,
    maximumFractionDigits: decimals,
  });
}

function formatUtcShort(isoString) {
  if (!isoString) return '—';
  const d = new Date(isoString);
  if (Number.isNaN(d.getTime())) return escapeHtml(isoString);
  return d.toISOString().replace('T', ' ').slice(0, 16) + ' UTC';
}

function formatUtcFull(isoString) {
  if (!isoString) return '—';
  const d = new Date(isoString);
  if (Number.isNaN(d.getTime())) return escapeHtml(isoString);
  return d.toISOString().replace('T', ' ').slice(0, 19) + 'Z';
}

function formatProbPct(prob) {
  if (typeof prob !== 'number' || !Number.isFinite(prob)) return '—';
  return (prob * 100).toFixed(1) + '%';
}

function formatPriceCents(price) {
  if (typeof price !== 'number' || !Number.isFinite(price)) return '—';
  return price.toFixed(3);
}

function formatSignedPp(val) {
  if (typeof val !== 'number' || !Number.isFinite(val)) return '—';
  const pp = val * 100;
  const sign = pp > 0 ? '+' : '';
  return `${sign}${pp.toFixed(1)} pp`;
}

function formatReturnPct(val) {
  if (typeof val !== 'number' || !Number.isFinite(val)) return '—';
  const pct = val * 100;
  const sign = pct > 0 ? '+' : '';
  return `${sign}${pct.toFixed(1)}%`;
}

function formatRemainingHours(hours) {
  if (typeof hours !== 'number' || !Number.isFinite(hours)) return '—';
  if (hours < 0) return 'Expired';
  if (hours >= 48) {
    return `${(hours / 24).toFixed(1)}d`;
  }
  return `${hours.toFixed(1)}h`;
}

function formatDataAge(seconds) {
  if (typeof seconds !== 'number' || !Number.isFinite(seconds)) return '—';
  if (seconds < 60) return `${seconds}s`;
  const mins = Math.floor(seconds / 60);
  const rem = seconds % 60;
  return `${mins}m ${rem}s`;
}

function formatModelLabel(pricing) {
  if (!pricing || !pricing.model) return '—';
  if (pricing.model === 'terminalDistribution') return 'Terminal';
  if (pricing.model === 'directionalReflectionHeuristic') return 'Touch (Heuristic)';
  return pricing.model;
}

function formatStatusBadge(status) {
  const map = {
    researchSignal: ['Signal', 'pm-pill-signal'],
    noSignal: ['No Signal', 'pm-pill-neutral'],
    insufficientData: ['Insufficient', 'pm-pill-warn'],
    stale: ['Stale', 'pm-pill-warn'],
    unsupported: ['Unsupported', 'pm-pill-danger'],
    alreadyResolved: ['Resolved', 'pm-pill-muted'],
  };
  const entry = map[status] || [status || 'Unknown', 'pm-pill-neutral'];
  return `<span class="pm-pill ${entry[1]}">${escapeHtml(entry[0])}</span>`;
}

function formatTypeBadge(type) {
  const labels = {
    expiryAbove: 'Expiry >',
    expiryBelow: 'Expiry <',
    touchUp: 'Touch ↑',
    touchDown: 'Touch ↓',
  };
  const isTouch = type === 'touchUp' || type === 'touchDown';
  const cls = isTouch ? 'pm-type-touch' : 'pm-type-expiry';
  return `<span class="pm-type-badge ${cls}">${escapeHtml(labels[type] || type || '—')}</span>`;
}

// --- Filtering & Sorting ---

function filterRows(rows) {
  const typeFilter = dom.contractTypeFilter.value;
  const query = dom.searchFilterInput.value.trim().toLowerCase();

  return rows.filter((row) => {
    const c = row.contract || {};
    if (typeFilter !== 'ALL' && c.type !== typeFilter) {
      return false;
    }
    if (query) {
      const haystack = [
        c.asset,
        c.type,
        c.strike,
        c.question,
        c.marketSlug,
        row.status,
        ...(row.qualityFlags || []),
      ]
        .filter((v) => v !== null && v !== undefined)
        .join(' ')
        .toLowerCase();
      if (!haystack.includes(query)) {
        return false;
      }
    }
    return true;
  });
}

function getSortValue(row, field, scannedAtUtc) {
  const c = row.contract || {};
  switch (field) {
    case 'asset':
      return c.asset || '';
    case 'type':
      return c.type || '';
    case 'strike':
      return typeof c.strike === 'number' ? c.strike : null;
    case 'expiryUtc':
      return c.expiryUtc ? Date.parse(c.expiryUtc) : null;
    case 'remainingHours':
      return getRemainingHoursForDisplay(row, scannedAtUtc);
    case 'probYes':
      return row.pricing && typeof row.pricing.probabilityYes === 'number'
        ? row.pricing.probabilityYes
        : null;
    case 'bestBufferedGap': {
      const best = getBestOutcomeForDisplay(row);
      return best ? best.gap : null;
    }
    case 'liquidity':
      return getEvaluatedLiquidityShares(row);
    case 'model':
      return (row.pricing && row.pricing.model) || '';
    case 'dataAge':
      return getDataAgeSecondsForDisplay(row, scannedAtUtc);
    case 'status':
      return row.status || '';
    default:
      return null;
  }
}

function sortRows(rows, scannedAtUtc) {
  const field = state.sortField;
  const dir = state.sortDir === 'asc' ? 1 : -1;

  return [...rows].sort((a, b) => {
    const va = getSortValue(a, field, scannedAtUtc);
    const vb = getSortValue(b, field, scannedAtUtc);

    if (va === null && vb === null) return 0;
    if (va === null) return 1;
    if (vb === null) return -1;

    if (typeof va === 'number' && typeof vb === 'number') {
      return (va - vb) * dir;
    }
    return String(va).localeCompare(String(vb)) * dir;
  });
}

// --- Rendering ---

function renderAll() {
  const result = state.lastScanResult;
  if (!result) return;

  const allRows = result.rows || [];
  const rejected = result.rejectedMarkets || [];
  const scannedAtUtc = result.scannedAtUtc;

  // KPI cards (over full scan result)
  const signalCount = allRows.filter((r) => r.status === 'researchSignal').length;
  const staleOrInsufficientCount = allRows.filter(
    (r) => r.status === 'stale' || r.status === 'insufficientData',
  ).length;
  const unsupportedRowCount = allRows.filter((r) => r.status === 'unsupported').length;

  dom.kpiTotal.textContent = String(allRows.length);
  dom.kpiSignals.textContent = String(signalCount);
  dom.kpiStale.textContent = String(staleOrInsufficientCount);
  dom.kpiRejected.textContent = String(rejected.length + unsupportedRowCount);
  dom.kpiLastScan.textContent = formatUtcFull(scannedAtUtc);

  // Filtered + sorted rows
  const filteredAll = sortRows(filterRows(allRows), scannedAtUtc);
  const filteredSignals = filteredAll.filter((r) => r.status === 'researchSignal');

  dom.tabSignalsCount.textContent = String(filteredSignals.length);
  dom.tabAllCount.textContent = String(filteredAll.length);
  dom.rejectedCountBadge.textContent = String(rejected.length);

  renderTableRows(dom.signalsTbody, filteredSignals, scannedAtUtc, 'No research signals match current filters.');
  renderTableRows(dom.allContractsTbody, filteredAll, scannedAtUtc, 'No matched contracts match current filters.');
  renderRejectedRows(rejected);
  updateSortIndicators();

  // Keep drawer synced if open
  if (state.selectedConditionId) {
    const updated = allRows.find(
      (r) => r.contract && r.contract.conditionId === state.selectedConditionId,
    );
    if (updated) {
      renderDrawerContent(updated, scannedAtUtc);
    }
  }
}

function renderTableRows(tbody, rows, scannedAtUtc, emptyMessage) {
  if (!rows || rows.length === 0) {
    tbody.innerHTML = `<tr class="pm-empty-row"><td colspan="13">${escapeHtml(emptyMessage)}</td></tr>`;
    return;
  }

  const html = rows
    .map((row) => {
      const c = row.contract || {};
      const yesBook = row.yesOrderBook || {};
      const noBook = row.noOrderBook || {};
      const best = getBestOutcomeForDisplay(row);
      const remHours = getRemainingHoursForDisplay(row, scannedAtUtc);
      const dataAge = getDataAgeSecondsForDisplay(row, scannedAtUtc);
      const liquidity = getEvaluatedLiquidityShares(row);

      const gapClass =
        best && best.gap > 0
          ? 'pm-gap-pos'
          : best && best.gap < 0
            ? 'pm-gap-neg'
            : 'pm-muted-text';

      const bestGapHtml = best
        ? `<span class="${gapClass}">${escapeHtml(formatSignedPp(best.gap))}</span> <span class="pm-side-tag pm-side-${best.side.toLowerCase()}">${best.side}</span>`
        : '<span class="pm-muted-text">—</span>';

      const selectedClass =
        state.selectedConditionId && c.conditionId === state.selectedConditionId
          ? ' pm-row-selected'
          : '';

      const matchTag =
        row.pricing && row.pricing.matchType === 'interpolated'
          ? ' <span class="pm-mini-tag" title="Interpolated expiry">interp</span>'
          : '';

      return `
        <tr class="pm-data-row${selectedClass}" data-condition-id="${escapeHtml(c.conditionId || '')}" tabindex="0">
          <td><span class="pm-asset-badge pm-asset-${escapeHtml(c.asset || '')}">${escapeHtml((c.asset || '').toUpperCase())}</span></td>
          <td>${formatTypeBadge(c.type)}</td>
          <td class="pm-num pm-mono">${escapeHtml(formatStrike(c.strike))}</td>
          <td class="pm-mono pm-nowrap">${escapeHtml(formatUtcShort(c.expiryUtc))}</td>
          <td class="pm-num pm-mono">${escapeHtml(formatRemainingHours(remHours))}</td>
          <td class="pm-num pm-mono">${escapeHtml(formatProbPct(row.pricing && row.pricing.probabilityYes))}</td>
          <td class="pm-num pm-mono pm-nowrap">${escapeHtml(formatPriceCents(yesBook.bestBid))} / ${escapeHtml(formatPriceCents(yesBook.bestAsk))}</td>
          <td class="pm-num pm-mono pm-nowrap">${escapeHtml(formatPriceCents(noBook.bestBid))} / ${escapeHtml(formatPriceCents(noBook.bestAsk))}</td>
          <td class="pm-num pm-mono pm-nowrap">${bestGapHtml}</td>
          <td class="pm-num pm-mono">${liquidity !== null ? escapeHtml(liquidity.toFixed(0)) : '—'}</td>
          <td class="pm-nowrap">${escapeHtml(formatModelLabel(row.pricing))}${matchTag}</td>
          <td class="pm-num pm-mono">${escapeHtml(formatDataAge(dataAge))}</td>
          <td>${formatStatusBadge(row.status)}</td>
        </tr>
      `;
    })
    .join('');

  tbody.innerHTML = html;
}

function renderRejectedRows(rejected) {
  if (!rejected || rejected.length === 0) {
    dom.rejectedTbody.innerHTML =
      '<tr class="pm-empty-row"><td colspan="4">No rejected markets recorded.</td></tr>';
    return;
  }

  dom.rejectedTbody.innerHTML = rejected
    .map((m) => {
      const flags = (m.qualityFlags || [])
        .map((f) => `<span class="pm-flag-badge">${escapeHtml(f)}</span>`)
        .join(' ');
      const title = m.question || m.slug || '—';
      return `
        <tr>
          <td class="pm-mono pm-nowrap">${escapeHtml(m.marketId || '—')}</td>
          <td>
            <div class="pm-rejected-q">${escapeHtml(title)}</div>
            ${m.slug ? `<div class="pm-muted-text pm-mono pm-small">${escapeHtml(m.slug)}</div>` : ''}
          </td>
          <td>${escapeHtml(m.reason || '—')}</td>
          <td>${flags || '<span class="pm-muted-text">—</span>'}</td>
        </tr>
      `;
    })
    .join('');
}

function updateSortIndicators() {
  const headers = document.querySelectorAll('.pm-table th[data-sort]');
  headers.forEach((th) => {
    const isCurrent = th.dataset.sort === state.sortField;
    th.classList.toggle('pm-sort-asc', isCurrent && state.sortDir === 'asc');
    th.classList.toggle('pm-sort-desc', isCurrent && state.sortDir === 'desc');
  });
}

// --- Detail Drawer ---

function openDrawerForCondition(conditionId) {
  if (!state.lastScanResult || !conditionId) return;
  const row = (state.lastScanResult.rows || []).find(
    (r) => r.contract && r.contract.conditionId === conditionId,
  );
  if (!row) return;

  state.selectedConditionId = conditionId;
  renderDrawerContent(row, state.lastScanResult.scannedAtUtc);
  dom.drawerBackdrop.classList.remove('pm-hidden');
  dom.drawer.classList.remove('pm-hidden');
  dom.drawerBackdrop.setAttribute('aria-hidden', 'false');
  renderAll();
}

function closeDrawer() {
  state.selectedConditionId = null;
  dom.drawerBackdrop.classList.add('pm-hidden');
  dom.drawer.classList.add('pm-hidden');
  dom.drawerBackdrop.setAttribute('aria-hidden', 'true');
  renderAll();
}

function buildPolymarketUrl(contract) {
  if (contract && contract.eventSlug) {
    return `https://polymarket.com/event/${encodeURIComponent(contract.eventSlug)}`;
  }
  if (contract && contract.marketSlug) {
    return `https://polymarket.com/event/${encodeURIComponent(contract.marketSlug)}`;
  }
  return null;
}

function renderEvalRow(label, yesVal, noVal) {
  return `
    <tr>
      <td>${escapeHtml(label)}</td>
      <td class="pm-num pm-mono">${escapeHtml(yesVal)}</td>
      <td class="pm-num pm-mono">${escapeHtml(noVal)}</td>
    </tr>
  `;
}

function renderDrawerContent(row, scannedAtUtc) {
  const c = row.contract || {};
  const p = row.pricing || {};
  const y = row.yes || {};
  const n = row.no || {};
  const pmUrl = buildPolymarketUrl(c);

  dom.drawerSubtitle.textContent =
    `${(c.asset || '').toUpperCase()} • ${c.type || ''} • Strike ${formatStrike(c.strike)}`;
  dom.drawerTitle.textContent = c.question || c.marketSlug || 'Contract Details';

  const flagsHtml = (row.qualityFlags && row.qualityFlags.length > 0)
    ? row.qualityFlags.map((f) => `<span class="pm-flag-badge">${escapeHtml(f)}</span>`).join('')
    : '<span class="pm-muted-text">None</span>';

  const diagHtml = (row.diagnostics && row.diagnostics.length > 0)
    ? `<ul class="pm-diag-list">${row.diagnostics.map((d) => `<li>${escapeHtml(d)}</li>`).join('')}</ul>`
    : '<p class="pm-muted-text">No diagnostics reported.</p>';

  const matchingHtml = `
    <dl class="pm-kv-grid">
      <dt>Match Type</dt><dd class="pm-mono">${escapeHtml(p.matchType || 'unavailable')}</dd>
      <dt>Model</dt><dd class="pm-mono">${escapeHtml(p.modelId || p.model || '—')}</dd>
      <dt>Deribit Prob (Yes)</dt><dd class="pm-mono">${escapeHtml(formatProbPct(p.probabilityYes))}</dd>
      <dt>Terminal P(S_T &gt; K)</dt><dd class="pm-mono">${escapeHtml(formatProbPct(p.terminalProbabilityAbove))}</dd>
      <dt>Lower Expiry Bracket</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(p.lowerExpiryUtc))} (${escapeHtml(formatProbPct(p.lowerExpiryEstimate))})</dd>
      <dt>Upper Expiry Bracket</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(p.upperExpiryUtc))} (${escapeHtml(formatProbPct(p.upperExpiryEstimate))})</dd>
      <dt>Deribit Observed UTC</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(row.deribitObservedAtUtc))}</dd>
      <dt>Spot Price</dt><dd class="pm-mono">${escapeHtml(formatStrike(row.spotPrice))}</dd>
      <dt>Barrier State</dt><dd class="pm-mono">${escapeHtml(row.barrierState || '—')}</dd>
      <dt>Scanned At UTC</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(scannedAtUtc))}</dd>
    </dl>
  `;

  dom.drawerBody.innerHTML = `
    <div class="pm-drawer-meta-row">
      ${formatStatusBadge(row.status)}
      ${formatTypeBadge(c.type)}
      <span class="pm-pill pm-pill-neutral pm-mono">${escapeHtml(c.comparison || '—')}</span>
      ${pmUrl
        ? `<a href="${escapeHtml(pmUrl)}" target="_blank" rel="noopener noreferrer" class="pm-external-link">Open on Polymarket ↗</a>`
        : ''}
    </div>

    <section class="pm-drawer-section">
      <h3>Contract &amp; Resolution Rules</h3>
      <dl class="pm-kv-grid">
        <dt>Market ID</dt><dd class="pm-mono">${escapeHtml(c.marketId || '—')}</dd>
        <dt>Condition ID</dt><dd class="pm-mono pm-break-all">${escapeHtml(c.conditionId || '—')}</dd>
        <dt>Expiry UTC</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(c.expiryUtc))}</dd>
        <dt>Observation Start</dt><dd class="pm-mono">${escapeHtml(formatUtcFull(c.observationStartUtc))}</dd>
        <dt>Resolution Source</dt><dd>${escapeHtml(c.resolutionSource || '—')}</dd>
        <dt>Resolution Symbol</dt><dd class="pm-mono">${escapeHtml(c.resolutionSymbol || '—')}</dd>
      </dl>
      <div class="pm-rules-box">
        <div class="pm-rules-label">Verbatim Resolution Rules</div>
        <pre class="pm-rules-text">${escapeHtml(c.resolutionRules || 'No rules text available.')}</pre>
      </div>
    </section>

    <section class="pm-drawer-section">
      <h3>Deribit Surface Matching</h3>
      ${matchingHtml}
    </section>

    <section class="pm-drawer-section">
      <h3>YES &amp; NO Evaluation Breakdown</h3>
      <table class="pm-table pm-table-compact">
        <thead>
          <tr>
            <th>Metric</th>
            <th class="pm-num">YES</th>
            <th class="pm-num">NO</th>
          </tr>
        </thead>
        <tbody>
          ${renderEvalRow('Model Probability', formatProbPct(y.modelProbability), formatProbPct(n.modelProbability))}
          ${renderEvalRow('Best Ask', formatPriceCents(y.bestAsk), formatPriceCents(n.bestAsk))}
          ${renderEvalRow('Executable VWAP', formatPriceCents(y.executableAveragePrice), formatPriceCents(n.executableAveragePrice))}
          ${renderEvalRow('Evaluated Shares', typeof y.evaluatedShares === 'number' ? y.evaluatedShares.toFixed(2) : '—', typeof n.evaluatedShares === 'number' ? n.evaluatedShares.toFixed(2) : '—')}
          ${renderEvalRow('Fee / Share', formatPriceCents(y.feePerShare), formatPriceCents(n.feePerShare))}
          ${renderEvalRow('Total Cost / Share', formatPriceCents(y.totalCostPerShare), formatPriceCents(n.totalCostPerShare))}
          ${renderEvalRow('Gross Gap', formatSignedPp(y.grossGap), formatSignedPp(n.grossGap))}
          ${renderEvalRow('Net Gap', formatSignedPp(y.netGap), formatSignedPp(n.netGap))}
          ${renderEvalRow('Uncertainty Buffer', formatProbPct(y.uncertaintyBuffer), formatProbPct(n.uncertaintyBuffer))}
          ${renderEvalRow('Buffered Gap', formatSignedPp(y.bufferedGap), formatSignedPp(n.bufferedGap))}
          ${renderEvalRow('Model Implied Return', formatReturnPct(y.modelImpliedReturn), formatReturnPct(n.modelImpliedReturn))}
        </tbody>
      </table>
    </section>

    <section class="pm-drawer-section">
      <h3>Quality Flags</h3>
      <div class="pm-flags-wrap">${flagsHtml}</div>
    </section>

    <section class="pm-drawer-section">
      <h3>Diagnostics</h3>
      ${diagHtml}
    </section>
  `;
}

// --- Export (JSON & CSV) ---

function triggerDownload(filename, content, mimeType) {
  const blob = new Blob([content], { type: mimeType });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  URL.revokeObjectURL(url);
}

function fileTimestamp(isoString) {
  return (isoString || new Date().toISOString())
    .replace(/[:.]/g, '-')
    .replace('T', '_')
    .slice(0, 19);
}

function exportJson() {
  if (!state.lastScanResult) return;
  const filename = `polymarket-scan-${fileTimestamp(state.lastScanResult.scannedAtUtc)}.json`;
  triggerDownload(
    filename,
    JSON.stringify(state.lastScanResult, null, 2),
    'application/json;charset=utf-8',
  );
}

function csvEscape(value) {
  if (value === null || value === undefined) return '';
  const str = String(value);
  if (/[",\n\r]/.test(str)) {
    return '"' + str.replace(/"/g, '""') + '"';
  }
  return str;
}

function exportCsv() {
  if (!state.lastScanResult) return;
  const scannedAtUtc = state.lastScanResult.scannedAtUtc;
  const rows = state.lastScanResult.rows || [];

  const headers = [
    'scannedAtUtc',
    'asset',
    'type',
    'strike',
    'expiryUtc',
    'remainingHours',
    'deribitProbYes',
    'matchType',
    'model',
    'yesBestBid',
    'yesBestAsk',
    'yesVwap',
    'yesFeePerShare',
    'yesBufferedGap',
    'noBestBid',
    'noBestAsk',
    'noVwap',
    'noFeePerShare',
    'noBufferedGap',
    'bestSide',
    'bestBufferedGap',
    'evaluatedShares',
    'status',
    'qualityFlags',
    'question',
    'polymarketUrl',
  ];

  const lines = [headers.join(',')];
  for (const row of rows) {
    const c = row.contract || {};
    const p = row.pricing || {};
    const y = row.yes || {};
    const n = row.no || {};
    const yb = row.yesOrderBook || {};
    const nb = row.noOrderBook || {};
    const best = getBestOutcomeForDisplay(row);
    const remHours = getRemainingHoursForDisplay(row, scannedAtUtc);

    const values = [
      scannedAtUtc,
      c.asset,
      c.type,
      c.strike,
      c.expiryUtc,
      remHours !== null ? remHours.toFixed(2) : '',
      p.probabilityYes,
      p.matchType,
      p.modelId || p.model,
      yb.bestBid,
      yb.bestAsk,
      y.executableAveragePrice,
      y.feePerShare,
      y.bufferedGap,
      nb.bestBid,
      nb.bestAsk,
      n.executableAveragePrice,
      n.feePerShare,
      n.bufferedGap,
      best ? best.side : '',
      best ? best.gap : '',
      getEvaluatedLiquidityShares(row),
      row.status,
      (row.qualityFlags || []).join(';'),
      c.question,
      buildPolymarketUrl(c),
    ];
    lines.push(values.map(csvEscape).join(','));
  }

  const filename = `polymarket-scan-${fileTimestamp(scannedAtUtc)}.csv`;
  triggerDownload(filename, lines.join('\n'), 'text/csv;charset=utf-8');
}

// --- Event Wiring ---

function bindEvents() {
  dom.refreshBtn.addEventListener('click', () => {
    runScan({ forceRefreshMarkets: true });
  });

  dom.autoRefreshToggle.addEventListener('change', toggleAutoRefresh);

  dom.contractTypeFilter.addEventListener('change', renderAll);
  dom.searchFilterInput.addEventListener('input', renderAll);

  dom.proxyUrlInput.addEventListener('change', () => {
    saveProxyUrl(dom.proxyUrlInput.value);
  });

  dom.exportJsonBtn.addEventListener('click', exportJson);
  dom.exportCsvBtn.addEventListener('click', exportCsv);

  dom.tabSignals.addEventListener('click', () => switchTab('signals'));
  dom.tabAll.addEventListener('click', () => switchTab('all'));

  // Sortable table headers
  document.querySelectorAll('.pm-table th[data-sort]').forEach((th) => {
    th.addEventListener('click', () => {
      const field = th.dataset.sort;
      if (state.sortField === field) {
        state.sortDir = state.sortDir === 'asc' ? 'desc' : 'asc';
      } else {
        state.sortField = field;
        state.sortDir = field === 'asset' || field === 'type' || field === 'expiryUtc' ? 'asc' : 'desc';
      }
      renderAll();
    });
  });

  // Row click / keyboard open detail drawer
  const handleRowActivate = (event) => {
    const tr = event.target.closest('tr.pm-data-row');
    if (!tr || !tr.dataset.conditionId) return;
    openDrawerForCondition(tr.dataset.conditionId);
  };

  dom.signalsTbody.addEventListener('click', handleRowActivate);
  dom.allContractsTbody.addEventListener('click', handleRowActivate);

  const handleRowKeydown = (event) => {
    if (event.key !== 'Enter' && event.key !== ' ') return;
    const tr = event.target.closest('tr.pm-data-row');
    if (!tr || !tr.dataset.conditionId) return;
    event.preventDefault();
    openDrawerForCondition(tr.dataset.conditionId);
  };

  dom.signalsTbody.addEventListener('keydown', handleRowKeydown);
  dom.allContractsTbody.addEventListener('keydown', handleRowKeydown);

  dom.drawerCloseBtn.addEventListener('click', closeDrawer);
  dom.drawerBackdrop.addEventListener('click', closeDrawer);
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !dom.drawer.classList.contains('pm-hidden')) {
      closeDrawer();
    }
  });
}

function jsPolymarketMain() {
  cacheDom();
  loadSavedProxyUrl();
  bindEvents();
  state.dartReady = true;
  setStatusPill('Ready', 'idle');
  runScan({ forceRefreshMarkets: false });
}

window.jsPolymarketMain = jsPolymarketMain;
