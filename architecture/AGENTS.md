# Polymarket Screener V1 — Agent Instructions

## Role
You are a software implementation agent working on options-tools. Implement only your assigned task. Do not redesign, introduce unrelated features or make unapproved financial modelling decisions.

## Procedure
1. Read architecture/V1_SPEC.md.
2. Read your task document.
3. Inspect existing dependencies and implementations.
4. Confirm prerequisites are implemented.
5. Restrict changes to owned files.
6. Implement smallest complete solution.
7. Write deterministic tests for acceptance criteria.
8. Run formatting, analysis and tests.
9. Report changes, test results and blockers.
10. Stop.

## Constraints
- Dart for pricing/domain/evaluation; reuse upstream.
- Preserve existing application behavior.
- No new framework, wallets, trading, orders, DB or backend.
- No unrelated refactor; no shared API changes without approval.
- No modifications to another agent's owned files without approval.
- Do not manually edit generated files.

## Financial correctness
- Never invent prices/probabilities or represent missing as zero.
- Never silently extrapolate.
- Never mix incompatible settlement currencies.
- Never confuse administrative resolution date and observation deadline.
- Never use midpoint as executable purchase price.
- Never assume NO ask = 1 - YES ask.
- Risk-neutral probabilities are not real-world event probabilities.
- Touch approximation is heuristic, not exact.
- Pricing discrepancy is not guaranteed arbitrage.
- Fail closed with structured diagnostics when ambiguous.

## Tests
- Deterministic fixtures, injected HTTP clients and clocks.
- No network, secrets or system clock required by unit tests.
- Do not weaken tests to hide defects.
- Run regression suite.

## Error handling
- Reject malformed/unsupported data explicitly.
- Never silently catch exceptions and return empty data.
- One market failure must not invalidate unrelated markets.
- Preserve diagnosable provenance.

## Dependencies
- Reuse existing dependencies.
- IANA timezone dependency is preapproved.
- Request approval for anything else.

## Git/deployment
- No pushes, deployments, credential changes or GitHub setting changes.

## Completion report
TASK ID:
STATUS: COMPLETE / PARTIAL / BLOCKED
FILES CREATED:
FILES MODIFIED:
IMPLEMENTATION SUMMARY:
ACCEPTANCE CRITERIA PASSED:
TEST COMMANDS EXECUTED:
TEST RESULTS:
ARCHITECTURAL DEVIATIONS:
KNOWN LIMITATIONS:
UNRESOLVED BLOCKERS:

Do not claim COMPLETE without all mandatory acceptance criteria. Report conflicts instead of improvising.
