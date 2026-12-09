# Tavern Escrow — Reference Gno Realm: Build Log + Go/No-Go

> **Role:** Project Manager — final review step. **Date:** 2026-12-09 (WIB).
> **Scope:** local validation only. Nothing was deployed, registered,
> submitted, or sent to anyone. No live network was used for this realm.
> **Toolchain:** gno v1.8.1 (`GNOROOT=$HOME/.gno/src`), `gno = "0.9"`,
> chain id `dev` (gnodev), Node v24.22.1.

## 1. Scope

Validation build proving the web3 knowledge base works: a small Gno
escrow realm (Tavern Escrow) built by the 6-role team (PM, System
Analyst, Data Analyst, QA, Frontend, Backend) with TDD, all tests green,
plus a minimal dApp frontend. The Solidity escrow design
(`../reference-escrow/DESIGN.md`) was kept as reference; its state
machine and invariants were translated to Gno.

## 2. What each role delivered

| Role | Deliverable | Status |
|---|---|---|
| System Analyst | `DESIGN.md` (1,078 lines) — spec, state machine, 6 invariants, §5.1 test plan, §5.4 E2E, §6 frontend contract | Done |
| Backend | `escrow.gno` (247 lines) + `escrow_test.gno` (1,357 lines, 28 tests) + `gnomod.toml` | Done |
| QA | Final gate: 28/28 `gno test` green, `gno fmt -diff` clean, `gno lint` clean; all §5.4 E2E claims verified vs logs/code; all 6 invariants covered (unit + E2E backstop) | **PASS** |
| Data Analyst | `ANALYSIS.md` (438 lines) — gas table, economics reconciled exactly on both chains, retention-criteria measurement recipe | Done (8 items unverifiable — §4) |
| Frontend | `frontend/` — vanilla TS + Vite 6, `@gnolang/gno-js-client` 4.1.0 + `@adena-wallet/sdk` 0.1.3; gnoweb fallback PASS; Node e2e driver 12/12 PASS twice on fresh chains; build + serve PASS | Done (Adena-in-browser untested; Onyx unwired) |
| PM | This build log + README updates | Done |

## 3. Verification status (PM re-checks, 2026-12-09)

The PM did **not** take role claims on trust. Independent re-runs:

| Claim | PM check | Result |
|---|---|---|
| `gno test` 28/28 green | Ran `gno test -v .` twice myself (gno v1.8.1) | **Confirmed: 28 `--- PASS`, 0 FAIL/SKIP, 17.61s** |
| `gno fmt -diff` clean | Ran `gno fmt -diff .` | **Confirmed: no diff, exit 0** |
| `gno lint` clean | Ran `gno lint .` | **Confirmed: no output** |
| State-before-role fix (QA gate FAIL 26/28 → fix) | Read `escrow.gno` `Deposit`: state check (`state != Created` → `escrow: invalid state`) precedes the buyer-role check, with a fix comment citing DESIGN §5.1 #12 | **Confirmed in code** |
| Frontend typecheck clean | Ran `npx tsc -b --noEmit` | **Confirmed: exit 0** |
| Frontend build succeeds | Ran `npx vite build` | **Confirmed: ✓ built in 19.55s; JS 1,415.34 kB / 417.76 kB gzip — matches role claim (19.9s, ~1.4 MB / ~418 KB)** |
| SDK versions installed | Read `node_modules` package.json | **Confirmed: `@gnolang/gno-js-client` 4.1.0, `@adena-wallet/sdk` 0.1.3** |
| Gas table (ANALYSIS.md §1.2) | Read ANALYSIS.md §1.2 + §2; values match the brief (Initialize 2,542,004; Deposit 2,507,270; Release 3,075,310; Refund 3,075,076) | **Confirmed as documented; underlying E2E logs are in README.md "Fix 2026-12-09" section (not re-run by PM)** |
| Frontend Node e2e driver 12/12 | Read `frontend/README.md` §2 (full abridged log) + `scripts/test-e2e.ts` (161 lines); driver code matches the described flow | **Not re-run by PM** — requires a fresh gnodev chain + e2e keys; accepted on the documented log + code read |
| gnoweb fallback PASS | Read `frontend/README.md` §1 | **Not re-run by PM** — requires a running gnodev; accepted on the documented result |
| E2E chains A/B (§5.4) | Read README.md E2E logs (Chains A + B, incl. rejected-call errors and balance re-reads) | **Not re-run by PM** — accepted on the logs; QA verified them vs code |

## 4. Open items

Non-blocking for the reference build as validated; fix before the
hackathon entry reuses this code.

1. **Dead panic string — DESIGN amendment needed.** `DESIGN.md` §2.6
   still lists `escrow: not initialized yet`, but no code path in
   `escrow.gno` emits it (confirmed by grep; the test file itself
   documents it as a DEAD STRING, item (e)). Either drop it from the
   DESIGN list or make `Uninitialized` calls emit it. Until then,
   DESIGN §5.4's "every panic string has a triggering test" cannot be
   satisfied for it as written.
2. **Stale test-header comment.** `escrow_test.gno` §[VERIFY] item (b)
   still says "OPEN" and that `TestDepositRejectsBeforeInitialize` /
   `TestCallsRejectBeforeInitialize` are "LEFT FAILING as written until
   the parent decides". The decision was made and the fix landed
   (state-before-role, 2026-12-09) — all 28 tests pass. The comment
   must be updated to RESOLVED; as written it contradicts the green
   suite and will confuse the next reader.
3. **Adena in a real browser — NOT tested.** No live browser session
   was available to a subagent. The browser path (`connectWallet`,
   `DoContract`, `addNetwork`/`switchNetwork`, rejection copy,
   wrong-network UI) is written against the SDK's published types and
   the `window.adena.DoContract` pattern, but no human has clicked
   through it. Before any demo: run the 3-step browser flow in
   `frontend/README.md` with Adena installed and the buyer key
   imported.
4. **Onyx testnet deliberately unwired.** The frontend's Onyx entry is
   a placeholder; everything targets local devnet only. Re-measure gas
   on `onyx-1` at deploy time before quoting the ANALYSIS.md numbers
   for the real entry.
5. **ANALYSIS.md §4 — 8 items that could NOT be verified** (carried
   forward, not re-litigated here): failed-tx fees; the 10-gas
   Initialize discrepancy (brief 2,542,014 vs logged 2,542,004);
   Release-vs-Refund 234-gas delta; `totalPaid`'s isolated storage
   cost; filetest `// Gas:`/`// Storage:` goldens (filetest never ran);
   testnet/mainnet gas; GNOT fiat value of fees; unit-test GAS lines
   as call costs (deliberately not used — ~3.6× overstatement).

## 5. Verdict

# ✅ GO — reference build VALIDATED

The reference build is validated as a local proof that the knowledge
base works. The PM independently re-ran the full Gno test suite
(28/28 PASS, fmt/lint clean) and the frontend typecheck + production
build (both clean, matching the roles' numbers). The state-before-role
fix that unblocked the QA gate is present in the code. The gas table
and economics are documented with their sources and limits, and the
8 unverifiable items are explicitly listed rather than hidden.

**Conditions of this GO:** it covers the local validation build only.
It does **not** cover: Adena-in-browser behaviour (untested), Onyx /
mainnet behaviour or gas (unwired / unmeasured), or the hackathon
entry itself (no registration/submission — sequencing rule: per-role
skill crawl must be reported first). Open items 1–2 are doc hygiene
to fix in the next pass; items 3–5 must be closed before any demo or
deploy that relies on them.

## 6. File inventory (2026-12-09, excl. `node_modules/` and `dist/`)

Knowledge base (`~/workspace/bounty-hunters/web3-knowledge/`):

| File | Lines |
|---|---|
| `README.md` | 152 |
| `roles.md` | 86 |
| `dapp-frontend.md` | 403 |
| `defi.md` | 627 |
| `hackathon-playbook.md` | 357 |
| `security.md` | 511 |
| `solana.md` | 544 |
| `solidity.md` | 576 |
| `testing.md` | 729 |
| `reference-escrow/DESIGN.md` | 574 |
| `roles/backend.md` | 370 |
| `roles/data-analyst.md` | 250 |
| `roles/frontend.md` | 168 |
| `roles/pm.md` | 107 |
| `roles/qa.md` | 224 |
| `roles/system-analyst.md` | 128 |

Reference realm (`reference-gno-realm/`):

| File | Lines |
|---|---|
| `DESIGN.md` | 1,078 |
| `escrow.gno` | 247 |
| `escrow_test.gno` | 1,357 |
| `ANALYSIS.md` | 438 |
| `README.md` | 517 (+ test-report appendix, this review) |
| `TOOLCHAIN.md` | 198 |
| `gnomod.toml` | 2 |
| `BUILD-LOG.md` | this file |

Frontend (`reference-gno-realm/frontend/`, excl. `node_modules/`/`dist/`):

| File | Lines |
|---|---|
| `src/main.ts` | 240 |
| `src/lib/wallet.ts` | 222 |
| `src/lib/gno.ts` | 133 |
| `src/lib/config.ts` | 60 |
| `src/lib/format.ts` | 23 |
| `scripts/test-e2e.ts` | 161 |
| `frontend/README.md` | 205 |
| `index.html`, `vite.config.ts`, `tsconfig.json`, `package.json`, `package-lock.json`, `.gitignore` | config |

Totals: knowledge base 4,559 lines (domain + roles + reference-escrow
DESIGN, excl. reference realm); reference realm 3,837 lines of docs +
code; frontend 839 lines of TS.
