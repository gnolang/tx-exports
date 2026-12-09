# Tavern Tab — Gnome Tavern Hackathon: Build Log

> **Role:** Project Manager. **Date:** 2026-12-09 (WIB).
> **Event:** Gnome Tavern Hackathon, Gno.land (DoraHacks). **Deadline:
> Fri 18 Dec 2026, 01:00 UTC = 08:00 WIB.** Pool: $40,000 in GNOT
> ($10,000 upfront: 1st $2,000, 2nd $1,000, 14× $500 Builder Awards;
> up to $30,000 retention, not guaranteed). Judging: technical 40%,
> user appeal 20%, creativity 20%, docs + demo 20%.
> **Submission requires:** live Onyx testnet deployment + link, public
> repo, genuine Gno realm, README, demo video (MANDATORY), short
> description. Name must NOT use a "Gno" prefix.
> **Workspace:** `~/workspace/bounty-hunters/gnome-tavern/` (a copy of
> the validated reference; the reference itself is NOT modified).
> **Reference:** `~/workspace/bounty-hunters/web3-knowledge/reference-gno-realm/`
> (BUILD-LOG.md there is the validation record — do not confuse the two logs).
>
> **Hard constraints (PM-enforced):** Do NOT submit to DoraHacks. Do NOT
> register on DoraHacks. Do NOT create the public repo. Do NOT spend
> money, do NOT use mainnet, do NOT contact anyone externally. Do NOT
> re-crawl skills — the knowledge base is the source. QA gates the final
> build — nothing ships without QA PASS.

## 1. Scope decision — EXTEND Tavern Tab (default plan, confirmed)

**Decision (9 Dec 2026): extend the validated Tavern Escrow reference
into the full hackathon entry.** No alternative idea was adopted.

### Why extend, in concrete terms

- **The reference is already proven, and proof is the scarce resource.**
  28/28 `gno test` PASS, `gno fmt`/`gno lint` clean, frontend `tsc` +
  `vite build` clean, gnodev E2E green on two fresh chains, MsgRun
  attack rejected live (reference BUILD-LOG.md §3, PM re-verified).
  A new idea throws away ~3,800 lines of validated work and restarts
  the risk clock with 9 days left. The remaining work is wiring +
  polish, not invention.
- **Judging fit, criterion by criterion:**
  - Technical 40%: the realm has a nameable hard part — the Gno-native
    `IsUserCall()` payment guard against the MsgRun/OriginSend trap
    (DESIGN §2.7.2), a 5-state machine with 6 stated invariants,
    CEI ordering, exact-envelope checks. That is real Gno-specific
    depth, not a CRUD app with a wallet button.
  - User appeal 20%: escrow is a real primitive (marketplace /
    freelance settlement). One happy path — deposit → release/refund —
    ends in a visible GNOT balance change a judge can see in seconds.
  - Creativity 20%: the weakest axis (escrow is a known primitive;
    see risk R3). Mitigated by the tavern framing, the MsgRun story
    told out loud in the demo, and the full-lifecycle frontend —
    not by adding features.
  - Docs + demo 20%: the reference already ships a 1,078-line design
    doc, a gas/economics analysis, and a working demo script. The
    video + submission README are budgeted as a feature (§4), not an
    afterthought.
- **Playbook fit:** one realm + one frontend + one demo flow; something
  running by hour 6 of the build (the reference already runs locally —
  day 1). Freeze features early; the demo video is the product.

### Alternatives considered and rejected (with concrete reasons)

| Alternative | Why rejected |
|---|---|
| Prediction market (LMSR, tavern odds) | A realm named **TavernOdds** (LMSR prediction market) is already live on Onyx (pm.md §5.2 G6) — direct duplicate risk on creativity. LMSR math is a new, unvalidated surface; no test suite exists for it. |
| GRC20 token | Less security surface per line (no native-coin handling, no arbiter, no dispute path), drags in a third-party `gno.land/p/` dependency, and the GRC20 constructor changed Jul 2026 — older tutorials are stale. Weaker on technical 40%. |
| Tavern game / board | No money movement, so the hardest lessons (access control, state ordering, payment envelope) are absent. Weaker on technical 40%; playability in 9 days is unvalidated. |
| Multi-milestone / multi-deal escrow | The growth path the reference deliberately did NOT attempt (DESIGN §7). New state machine, new invariants, new test suite — scope creep that risks the QA gate. Cut. |

### Entry delta — what the entry adds over the reference (and nothing else)

1. **Onyx testnet deployment** — live realm + gnoweb link (the
   reference was local-only; Onyx deliberately unwired).
2. **Frontend, full lifecycle** — Onyx config wired (reference:
   unwired placeholder); `Release()` + `Refund()` buttons added
   (reference: `Deposit()` only); role-aware UI (show which role the
   connected wallet is); Onyx wrong-network handling in Adena.
3. **Render polish** — tavern flavour + clearer how-to-use on the
   gnoweb page (the zero-frontend demo path).
4. **Submission README** — rewritten as a hackathon README: one-line
   pitch, problem, how it works, deployed addresses, demo video link,
   how to run locally, AI-usage disclosure.
5. **Demo video (mandatory)** + submission package, ready by 16 Dec.
6. **Reference open items 1–2 fixed in the entry copy** (dead panic
   string `escrow: not initialized yet` in DESIGN §2.6; stale
   "LEFT FAILING" test-header comment) — doc hygiene, done at design
   freeze so the entry's docs match its code.

### Non-goals (scope-cut contract — PM enforces)

No multi-deal / multi-milestone escrow, no GRC20, no dispute state,
no second chain, no admin panel, no token, no indexer, no sweep
function, no auth/accounts beyond wallet connect, no landing page.
Anything not in the delta above needs a one-page proposal + PM
sign-off (OpenSpec rule) — no new features after the 14 Dec freeze.

## 2. Entry name

**Entry name: "Tavern Tab"** (coordinator decision D1, 9 Dec 2026 07:53 WIB).
No "Gno" prefix — complies with the naming rule. Package name
`taverntab`; local path `gno.land/r/dev/taverntab`; Onyx path
`gno.land/r/<deployer-g1>/taverntab`. (Was "Tavern Escrow" until D1:
a live Onyx realm named TavernEscrow already exists — see the flag
below, now resolved.)

**~~FLAG — decision needed from the coordinator (see §7, D1):~~
RESOLVED D1 (9 Dec 2026 07:53 WIB):** rename to **"Tavern Tab"** — a
tavern tab is a running bill settled at the end, which is exactly what
the escrow does; distinct from TavernEscrow / TavernLedger /
TavernOdds / GnoTab. Rename applied in Phase 1 (Backend): package,
panic prefix (`escrow: ` → `tavern: `, DESIGN v2 §1.6), Render title,
README, TOOLCHAIN, frontend config. The v1 realm files were renamed
(`escrow.gno` → `taverntab.gno`) with no logic change; the v2 logic
rewrite follows (TDD, DESIGN v2 §5).

## 3. Nine-day plan — dated milestones (WIB)

Deadline Fri 18 Dec 08:00 WIB. Package-ready target: **Wed 16 Dec**
(2 days of buffer). Plan backwards from the deadline; freeze early.

| Day | Date | Milestone | Owner | Done-check |
|---|---|---|---|---|
| 1 | Wed 9 Dec | **Kickoff + scope** (this log). Name decision requested. Deploy key funded (faucet, day 1 — not day 8). RPC/`gnokey query` reachability verified from the build VM. | PM | This log written; faucet balance confirmed; §7 D1 raised |
| 2 | Thu 10 Dec | **DESIGN FREEZE.** System Analyst delivers entry design amendment (delta spec vs reference DESIGN.md: frontend contract for Release/Refund, Onyx runbook, name, non-goals). Reference open items 1–2 fixed in entry copy. | System Analyst | Amendment file exists; no design changes after this date without PM sign-off |
| 3 | Fri 11 Dec | **Realm done + local QA gate #1.** Backend: entry realm changes landed. QA: full suite green in the entry copy (`gno test`, fmt, lint). **First Onyx deploy** (ugly is fine): `addpkg` → `Initialize` → `Deposit` smoke test via `gnokey`. Frontend pointed at Onyx. | Backend + QA | 28/28 (or more) green; Onyx gnoweb link loads; state flips on-chain |
| 4 | Sat 12 Dec | **Frontend done on Onyx.** Full-lifecycle UI (Deposit/Release/Refund, role-aware) working against the live realm. **Adena browser verification** — the 3-step flow in `frontend/README.md`, run in a real browser with Adena (needs a browser session; subagents cannot do this — see §7 D3). | Frontend | Deposit → Funded in-browser on Onyx; Release/Refund paths clicked through |
| 5 | Sun 13 Dec | **Hardening.** Redeploy slot if fixes needed (v2 = new realm path; update links everywhere). Data Analyst: gas re-measured on Onyx (reference numbers are local-only — do not quote them for the real entry). README draft. | Backend + Data Analyst | Onyx gas table in ANALYSIS/entry notes; README draft complete |
| 6 | Mon 14 Dec | **QA GATE (final) + FEATURE FREEZE (end of day).** Full suite + E2E + browser checklist + submission checklist dry-run. No new code after this point except bug fixes. | QA (gate) | QA PASS recorded in §5; freeze declared in §6 |
| 7 | Tue 15 Dec | **Demo video recorded** (scripted, from the frozen deploy; see §4) + README final. Submission package assembled. | PM + Frontend | Video file exists, ≥720p, plays logged-out; README final |
| 8 | Wed 16 Dec | **PACKAGE READY.** Full submission checklist (§5) green. Dry-run of the DoraHacks form fields (no submit). Buffer begins. | PM | Package-ready declared in §6 |
| 9 | Thu 17 Dec → Fri 18 Dec 08:00 | **Buffer + submit window.** Final deploy verification; coordinator/Fajar submits early (target Thu 17 Dec evening). Stop touching code. | Coordinator / Fajar | Submission confirmed (by coordinator — PM does not submit) |

**Time budget (shape, per hackathon-playbook §4 + pm.md §5.2 G3):**
design/scope ~10%, realm+tests ~30%, frontend+Onyx ~25%, QA gate +
hardening ~15%, demo video + README + package ~20%. The video/package
is a scheduled feature, not leftover time.

## 4. Demo video plan (mandatory — 20% of score via docs+demo)

- **Script before recording** (write it 14 Dec, record 15 Dec, from
  the frozen deploy — never record against a moving target).
- **Structure (2–4 min, ≥720p, human narration, no AI voiceover/TTS,
  no speed-up, no phone recording):** 0:00–0:15 problem + who feels it
  (paying a stranger for work/goods with no trust) + app on screen
  within 10s; 0:15–1:00 the core loop live (connect → Deposit →
  Funded); 1:00–2:15 the wow moment — a real Onyx transaction,
  confirmed, seller balance visibly +1 GNOT; name the hard part out
  loud (the MsgRun/`IsUserCall` guard); 2:15–2:45 how it was built +
  honest limits (one deal per realm, testnet only); 2:45–3:00 close on
  live gnoweb URL + repo link.
- **Rules:** pre-fund the demo wallets; never type live, never wait on
  a slow confirmation on camera (edit out waiting); realistic demo
  data (1 GNOT deal, named roles); public/unlisted link, verified
  playable in a logged-out private window. Keep a fallback recording +
  screenshots. **[VERIFY before recording:** exact DoraHacks video
  rules — the DoraHacks page was not opened in the crawl; see §7 D4.]
- **Record a rough one-take as soon as the Onyx flow works (12 Dec)**
  so a submittable video always exists; polish on 15 Dec if time remains.

## 5. Per-role delivery checklist

| Role | Deliverable | Due | Status |
|---|---|---|---|
| **System Analyst** | Entry design amendment (delta spec vs reference DESIGN.md: name, Release/Refund frontend contract, Onyx deploy runbook, Render polish, non-goals list) | Thu 10 Dec (design freeze) | ⏳ Not started |
| **Backend** | Entry realm changes (name/path rename if D1 says so; dead-panic-string fix); Onyx deploy (`addpkg`, `Initialize`, smoke `Deposit`); redeploy slot if fixes needed | Realm done Fri 11 Dec; first Onyx deploy Fri 11 Dec; redeploy Sun 13 Dec if needed | ⏳ Not started |
| **QA** | Test-plan update for the entry delta; local gate #1 (suite + fmt + lint green in entry copy); **final QA gate** Mon 14 Dec (suite + gnodev E2E + Onyx E2E + browser checklist); owns the go/no-go checklist | Gate #1 Fri 11 Dec; final gate Mon 14 Dec | ⏳ Not started |
| **Frontend** | Onyx wiring (`config.ts`); full-lifecycle UI (Deposit + Release + Refund, role-aware, Onyx network handling); Adena browser verification in a real browser; demo-ready UI frozen 14 Dec | Done Sat 12 Dec; browser verify Sat 12–Sun 13 Dec | ⏳ Not started |
| **Data Analyst** | Onyx gas re-measurement (do NOT quote reference local gas numbers for the live entry); economics note; retention-shape note for the README "what's next" section (optional) | Gas Sun 13 Dec; note Tue 15 Dec | ⏳ Not started |
| **PM (me)** | This build log; milestone tracking; demo-video script; submission package check Wed 16 Dec; final go/no-go | Log Wed 9 Dec; package Wed 16 Dec | 🔄 In progress |

**Submission checklist (PM verifies Wed 16 Dec — adapted from
hackathon-playbook §9):**

- [ ] Public repo (created by Fajar/coordinator — PM does not create
      repos); real commit history from during the build, no single
      giant final commit
- [ ] README: one-line pitch, problem, how it works, exact local-run
      commands, deployed Onyx addresses, demo video link, AI-usage
      disclosure, LICENSE
- [ ] Realm deployed on Onyx, live gnoweb link works; realm address in
      README and submission form; demo wallets funded
- [ ] Frontend deployed to a public URL (no `localhost` in the
      submission, README, or video); works fresh-browser: connect →
      one flow → visible result
- [ ] `gno test` green; happy path covered; demo video within limits,
      ≥720p, human narration, real tx with visible hash, public/unlisted
- [ ] Name checked (no "Gno" prefix); pre-existing work (the reference
      build) clearly distinguished from hackathon entry work
- [ ] Submitted ≥30 min before the deadline (by coordinator/Fajar)

## 6. Verification table (PM re-checks — mirror of reference BUILD-LOG §3)

The PM does **not** take role claims on trust. Rows are filled as
deliveries land; "Pending" until re-run by the PM.

| Claim | PM check | Result |
|---|---|---|
| Entry copy matches the validated reference (no silent drift) | Diff entry vs reference at kickoff | **Pending** |
| `gno test` green in the entry copy | Run `gno test -v .` in `gnome-tavern/` | **Pending** |
| `gno fmt -diff` / `gno lint` clean in the entry copy | Run in `gnome-tavern/` | **Pending** |
| Reference open items 1–2 fixed in entry copy | Read DESIGN + test header | **Pending** |
| Deploy key funded on Onyx (day 1) | `gnokey query bank/balances/<g1> -remote <onyx-rpc>` | **Pending** |
| First Onyx deploy live | gnoweb link loads; `Initialize` → `Deposit` smoke test | **Pending** |
| Frontend typecheck + build clean (Onyx config) | `npx tsc -b --noEmit`, `npx vite build` | **Pending** |
| Adena-in-browser flow on Onyx | 3-step browser flow (needs browser session) | **Pending — blocked on D3** |
| Onyx gas re-measured | Read Data Analyst's Onyx gas table vs live txs | **Pending** |
| Demo video meets rules | Watch final video; check length/quality/link logged-out | **Pending** |
| Submission package complete | §5 checklist, all boxes ticked Wed 16 Dec | **Pending** |

## 7. Risks (RAID-lite) + decisions needed from the coordinator

### Risks

| # | Risk | Likelihood × impact | Mitigation (owner) |
|---|---|---|---|
| R1 | Faucet blocked / rate-limited (observed in a live entry: "needs faucet funds — currently blocked") | Med × High | Fund the deploy key **day 1**; keep a second key funded. (Backend, 9 Dec) |
| R2 | RPC / `gno mod download` TLS failure from the build VM (observed before; CONNECT shim workaround exists) | Med × High | Verify `gnokey query` + `addpkg` reachability day 1; record the demo from a machine where it works. (Backend, 9 Dec) |
| R3 | **Name collision: live Onyx realm "TavernEscrow"** (pm.md §5.2 G6) — creativity hit / judge confusion | Med × Med | Rename to "Tavern Tab" (PM recommendation) — see D1. Decide by 10 Dec. |
| R4 | Realm immutability — a bug found after deploy = new realm path + updated links everywhere (README, video, form) | Med × Med | Freeze 14 Dec; redeploy slot 13 Dec; deploy ≥24h before deadline, never in the final hour. |
| R5 | Adena-in-browser untested (reference open item 3) — the browser path is written against SDK types, never clicked through | High × High | Browser verification 12–13 Dec (needs a real browser session — D3). gnoweb Actions tab is the fallback demo path (no custom frontend needed). |
| R6 | Package approval (gpas) delay after `addpkg` | Low × Med | Deploy 11 Dec, ≥24h before deadline; retry after a few seconds per observed practice. |
| R7 | Onyx gas differs from local numbers | High × Low | Re-measure on Onyx 13 Dec (Data Analyst); never quote local numbers for the live entry. |
| R8 | Demo-video rules on DoraHacks unverified (page not opened in crawl) | Low × High | Verify exact video rules before recording (D4). |

### Decisions needed (coordinator — PM cannot make these)

- **D1 — Entry name: DECIDED 9 Dec 2026 07:53 WIB — "Tavern Tab"**
  (coordinator decision, §2). Rename applied in Phase 1; no longer open.
- **D2 — Public repo:** the repo must be created by Fajar (connector
  cannot create repos). Needed by 15 Dec at the latest for the README
  + video links; earlier is better for real commit history. PM will
  NOT create it.
- **D3 — Adena browser verification (12–13 Dec):** subagents cannot
  drive a live browser. Needs a browser session (Fajar's iPhone
  in-app browser or a delegated browser agent) with Adena installed
  and the buyer key imported. Without this, the demo rests on the
  gnoweb fallback path only.
- **D4 — DoraHacks page verification:** exact demo-video rules and
  the $40k pool split need a check on the official DoraHacks page
  before recording (15 Dec) and before submitting. PM flags it; the
  check needs a browser-capable agent or Fajar.
- **D5 — Submission itself:** PM does not submit or register. The
  coordinator/Fajar submits from the package-ready bundle, target
  Thu 17 Dec evening.

## 8. Status log (append-only)

- **Wed 9 Dec 2026 (PM):** Scope decided — extend Tavern Escrow.
  Name flagged (D1). Plan + per-role checklist issued. Awaiting
  System Analyst amendment (due 10 Dec) and Backend day-1 checks
  (faucet funding + RPC reachability).

## 6. Backend Phase 2 — COMPLETE (08:28 WIB, coordinator-verified)

**Realm green.** `taverntab.gno` (411 lines) implements DESIGN v2: `CreateEscrow` / `Deposit(id)` / `Release(id)` / `Refund(id)`, per-deal getters, `ListOpenIDs`, `Render` (board + `deal/<id>` detail). Store is the fallback `map[int64]Deal` + append-only `[]int64` (`dealIDs`); internal vars exactly as QA's suite assumes (`deals` / `dealIDs` / `nextID` / `openCount` / `deployer`); `nextID` starts at 1; title rule 1–80 **bytes**; imports stdlib only (zero `gno.land/p/...`).

**Coordinator verification (re-ran twice, independently):** `gno test -v .` → 49 `--- PASS`, 0 FAIL/SKIP (`ok`, ~40s); `gno fmt -diff` clean (exit 0); `gno lint` clean (exit 0); zero `escrow:` strings in `taverntab.gno`; no `Initialize` in the realm.

**gnodev E2E §5.4 (Backend, three fresh chains):** Chain A (Release) — seller +1,000,000 ugnot exactly; stray dust 12,345 retained; double-Release / Refund-after-Release rejected. Chain B (Refund) — buyer +1,000,000 exactly, realm empty, state `Refunded`. Dev realm address `g1tap3n0j9trlmc0ty67ws5azjtf72dr5eg36cvm` (confirmed on two chains); `Deployer()` = `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` on every fresh chain. gnoweb detail via colon form (`…/r/dev/taverntab:deal/1`) — the slash form 404s. Caveat: Chain B's grep filtered the two rejection message lines from the log (rejections evidenced by Error + empty TX HASH + unchanged state; exact strings pinned by the unit suite).

**Gas (local devnet, fixed realm):** CreateEscrow #1 3,110,916 (storage 1,321 B / 132,100 ugnot); CreateEscrow #2 3,268,460 (1,003 B / 100,300); Deposit 2,826,656; Release 2,995,224; Refund 2,994,990; ListOpenIDs free (qeval). **Creator pays storage, NOT deployer** (buyer balance reconciles exactly) — §9 storage-deposit [VERIFY] RESOLVED. Price fix cost ~7,770 gas/call (package load).

**Bugs found and fixed:** (1) QA test bug, not a realm bug — `TestListOpenIDsNewestFirst` deposited deal #2 but `forceTerminal`'d deal #1; deposit target now #1 (test-only, intent-preserving, commented). (2) E2E-found Render bug, fixed TDD — the board rendered the amount twice; new `priceStr` helper (`1 GNOT`, `0 GNOT + 500000 ugnot`); locked by a new probe test (43/43 probes), suite still 49/49.

**Docs updated:** DESIGN.md amendments A11–A15 (store fallback; nextID starts 1; init also inits the map; title = bytes; §5.1 #18/#19/#25/#30 are E2E-only — a successful payout cannot execute in `gno test` on v1.8.1; QA's D-QA1 concurs). README.md — v2 commands, new address, gas table, Chain A/B results (v1 kept as dated history). TOOLCHAIN.md — Phase 1 item 3 closed: full Onyx deploy procedure (faucet → path rewrite → `--simulate only` → addpkg → gpas/gnoweb/qeval verify → seed 3 tabs → record + re-measure). Note: addpkg gas is the one number the local dry-run does NOT verify — the procedure says to size it with `--simulate only` first. `frontend/src/lib/config.ts` — dev entry now `gno.land/r/dev/taverntab` / `g1tap3n0j9trlmc0ty67ws5azjtf72dr5eg36cvm`. QA test header [VERIFY] (i)/(k) marked RESOLVED.

**Store [VERIFY] resolved independently twice** (Backend + QA audit): no `avl` in the v1.8.1 stdlib; the only AVL in the tree (`gno.land/p/nt/avl/v0`) is forbidden by DESIGN §3.1.

**Not done:** NO Onyx deploy made (gated, as ordered). Onyx deploy is now unblocked on Backend + QA — it needs the PM gate (coordinator) after QA PASS.

**Flags carried forward:**
- Frontend Phase 2: `frontend/src/lib/wallet.ts:153` still matches `/escrow: [^"\\,]*/` — the Backend's earlier record claiming it was updated to `/tavern: /` was wrong; the file still has the old regex, so panic parsing breaks against v2 `tavern: ...` messages. Plus `frontend/README.md` still cites `gno.land/r/dev/escrow`. Both are Frontend-owned; dispatched to Frontend Phase 2 (08:28 WIB).
- Data Analyst: gas + storage numbers are in README.md (v2 section); Onyx re-measurement still needed after the gated deploy.

## 7. Gate + Phase 2 stage (08:28 WIB)

All 6 roles complete. Two follow-on agents dispatched by the coordinator:
1. **QA GATE** — independently re-run the suite + fmt/lint + grep gate, run the §8.3 break-the-realm check, verify the gnodev E2E evidence, and issue QA PASS/FAIL. The Onyx deploy is gated on this.
2. **Frontend Phase 2** — fix the two flagged bugs (wallet.ts:153 regex, frontend/README.md realm path), build the extension screens (Board / Create / detail lifecycle) from the FigCraft design + DESIGN §6.3 against the local dev realm, verify tsc + vite build + preview, finalise BROWSER-VERIFICATION.md + the demo script. The Onyx config switch happens after the gated deploy.

Next: QA PASS → coordinator grants the PM gate → Onyx deploy (TOOLCHAIN procedure) → Data Analyst re-measures gas on Onyx → Frontend switches config to Onyx → Adena browser verification (parent) → demo video → submission package.

## 8. QA GATE — QA PASS ✅ (08:36 WIB) + PM GATE GRANTED

**Verdict: QA PASS.** The Onyx deploy is unblocked on QA. No production code was changed (sha256 of `taverntab.gno` byte-identical before/after: `d21a5286…` — coordinator re-verified the full hash `d21a52869091857ceb67e58cfd09c9a6846aa024fa555037733bbb128db6cad9`).

| # | Check | Result |
|---|---|---|
| 1 | `gno test -v .` (3×) | **49 PASS / 0 FAIL / 0 SKIP** every run (42.5s / 43.4s / 44.8s) |
| 2 | `gno fmt -diff .` | clean, exit 0 |
| 3 | `gno lint .` | clean, exit 0 |
| 4 | Grep gate (§5.4) | 0× `escrow:`, 0× `Initialize`, 0× `already initialized`, 0× `avl`; `tavern:` ×24 |
| 5 | §8.3(a) break-the-realm | IsUserCall flip → Test #16 RED; restored, sha256-verified |
| 6 | §8.3(b) break-the-realm | `price[1]` swap → Test #17 RED; restored, sha256-verified |
| 7 | Post-restore re-run | 49 PASS / 0 FAIL / 0 SKIP |
| 8 | gnodev E2E (QA re-ran) | Create → Deposit → Release green; seller +1,000,000 exactly; double-release rejected |
| 9 | Amendments A11–A15 | All present in DESIGN.md §11 and consistent with code |
| 10 | Rename D1 | 0× "Tavern Escrow" in realm; frontend only in 2 explanatory comments |

**E2E re-run (QA, fresh chain, ~08:35 WIB — not log-read):** seller 10,000,000,000,000 → 10,000,010,000,000 (+1,000,000 exactly); realm → empty; state `Released`; `TotalPaid` 1,000,000; `OpenCount` 0; `ListOpenIDs` `""`; double-Release rejected `tavern: invalid state (want Funded, have Released)`. Second deal #2 (500,000) + live Render: board shows `0 GNOT + 500000 ugnot` (amount once) — the priceStr fix confirmed live; gnoweb board HTTP 200, title "Tavern Tab". Gas tracks README Chain A within a few hundred gas. Dev realm address confirmed.

**Caveats:** (1) Frontend §8.5–§8.6 browser verification NOT covered by this gate (needs Onyx first; subagent cannot run a live browser). (2) Chain B refund payout: log-read, not re-run (negative cases pinned by unit tests #25–#29; refund payout shares the identical `SendCoins` CEI shape as the release payout QA re-ran). A Chain B re-run is ~5 min if belt-and-braces is wanted. (3) Two gnodev processes still running (PIDs 28664, 29003) — likely Backend/Frontend chains; left alone.

**PM GATE GRANTED (coordinator, 08:36 WIB):** both PM-gate conditions met — design review (08:01 WIB) + QA PASS (08:36 WIB). The Onyx deploy is authorised. **Onyx deploy agent dispatched (08:36 WIB, Backend role)** to run the TOOLCHAIN procedure (faucet → path rewrite → `--simulate only` → addpkg → gpas/gnoweb/qeval verify → seed 3 tabs → record + re-measure). If the faucet needs a browser/captcha it cannot complete, it must stop and report the blocker. Frontend Phase 2 still running in parallel; it switches `config.ts` to Onyx after the deploy.

## 9. Frontend Phase 2 — COMPLETE (08:41 WIB, coordinator-verified)

**Extension screens built and verified.** One page, hash-routed, vanilla TS, dark tavern palette — per FigCraft frames + DESIGN §6.3.

**Bug fixes (both verified):** (a) `wallet.ts` panic regex now matches `/tavern: [^"\\,]*/` (line 232, rewritten `extractPanic`); e2e driver 3/3 PASS on the mapping. (b) `frontend/README.md`: zero `r/dev/escrow` remaining, 6× `r/dev/taverntab`; README fully rewritten for v2.

**Screens:** Board (Frame 02 — header counts, open-tab rows newest-first, pager, page size 10; reads never prompt the wallet); Create tab (Frame 02 "+ Open a new tab" — seller/arbiter/price integer GNOT → `BigInt` ugnot/title, §6.1 client-side validation, no send, new id = `NextID() − 1` re-read); Detail + lifecycle (Frame 01 — role-contextual Deposit / Release / Refund, non-entitled buttons disabled with a §6.1 reason, terminal tabs "Settled"); Tx states (Frame 04 — all 7 states as distinct chips, never an infinite spinner; 60s commit timeout → "unknown, check the explorer"; confirm-by-re-read after every write).

**Lib rewrites:** `gno.ts` (board reads, `BOARD_PAGE_SIZE = 10`, `parseGnoBool`; v1 getters gone); `wallet.ts` (`sendWrite`, Adena `DoContract`, `MsgCall` only — both Adena gotchas honored; four MsgCall builders; `panicToUserCopy`); `config.ts` (gas constants; dev-only `TAVERN_TAB_RPC_URL` override); `format.ts` (`gnotToUgnot`); `index.html`/`styles.css` (board + detail views, responsive to 390px).

**One real bug found while building:** `gnowebUrl()` built deal links as `/r/dev/taverntab/deal/3` (404s); fixed to the colon form `/r/dev/taverntab:deal/3` and verified live (`:deal/3` renders detail, `:deal/99` renders "no such tab").

**Verification:** `npx tsc --noEmit` clean; `npx vite build` succeeds (~26s; largest chunk ~1.4 MB / ~421 KB gzip — SDKs dominate, noted not fixed); `vite preview --port 3000` GET / 200; **Node e2e driver 42/42 PASS** (log `/tmp/e2e-phase2.log`) against a fresh local gnodev chain — Create → wrong-amount Deposit rejected → exact Deposit → Funded, wrong-role Release rejected, Release → seller +1 GNOT exactly, tab #2 Create → Deposit → arbiter Refund → buyer +1 GNOT minus exactly 5,000ugnot deposit gas, pagination, unknown-deal read throws (driver written first, TDD). gnoweb fallback PASS (board renders, `:deal/3` detail, `:deal/99` "no such tab", `$help` lists exactly `form-CreateEscrow/Deposit/Release/Refund`, no `Initialize`).

**Coordinator verification (independent):** wallet.ts:232 regex is `/tavern: [^"\\,]*/` (the 2 remaining `escrow: ` hits are comments about the retired prefix); README 0× `r/dev/escrow`, 6× `r/dev/taverntab`; e2e log 43 PASS lines incl. `== ALL CHECKS PASSED ==`; preview GET / 200 with "Open tabs" + "Open a new tab"; `npx tsc --noEmit` clean (exit 0).

**Docs:** `frontend/BROWSER-VERIFICATION.md` — **FINAL** (preconditions incl. all three keys transacted once, demo values 1 GNOT / "Fix my landing page"; 6-step browser flow with exact expected copy; gnoweb fallback colon form; 60–90s demo video script — 8 shots, board as backdrop, never cut between click and state flip, tx hash on screen ≥3s; open-items checklist). `frontend/README.md` rewritten for v2; `package.json` description updated.

**D1 rename:** "Tavern Tab" on all shipped surfaces. "Tavern Escrow" only in two historical comments.

**NOT verified:** Adena in a real browser (no live browser for a subagent; the browser path is written against the SDK's published types + proven MsgCall shapes, but no human has clicked through — `BROWSER-VERIFICATION.md` FINAL is for the coordinator/parent).

**Environment note:** the default devnet ports were held by QA's gnodev (pid 28083, chain at height 9 with 2 deals — not fresh). Frontend did NOT kill it; it ran a second gnodev on 26658/8889 with a copied keybase home (`/tmp/gno-home-phase2`) via the `TAVERN_TAB_RPC_URL` override. That second chain is still running (:26658/:8889, contains the 4 e2e tabs). QA's gnodev was observed DOWN by the time the driver ran (port 26657 connection refused) — Frontend did not kill it; cause unknown. Preview is still running on :3000 with the final dist for the coordinator's browser check.

**Blocking / waiting on:** the **Onyx realm path + address** — `config.ts` `NETWORKS.onyx` still holds `gno.land/r/<deployer-g1>/taverntab` / `<realm-g1-address>` placeholders, and the app shows "realm not deployed yet" on the Onyx default. The switch is a two-line config change after the gated deploy, then re-run `tsc`/`vite build` and the browser flow once against Onyx before recording the demo video. Nothing else blocks.

**Onyx deploy agent (9/9) still running.** Next: deploy result → Frontend config switch → Adena browser verification (parent) → demo video → submission package.

## 10. Onyx deploy — BLOCKED at step 1 (faucet) (09:03 WIB)

**No deployment made, no funds spent, realm untouched.** All 9 children complete; the build is blocked on the faucet.

**What the deploy agent did:** read TOOLCHAIN.md + DESIGN §4.4 first; verified `taverntab.gno` is the gated file (sha256 `d21a5286…`, 411 lines, unmodified); created a fresh deployer key `onyx-deployer` (NOT any `e2e-*` dev key), address **`g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k`**, empty passphrase, stored unencrypted in the local keybase (testnet play funds only). `gnomod.toml` still `gno.land/r/dev/taverntab` (rewrite deliberately NOT done — happens only after funding).

**gnokey → Onyx connectivity FIXED and verified:** direct `gnokey` calls fail TLS because gnokey ignores the egress proxy env vars. Local shim `/tmp/onyx-shim.py` (PID 51254, log `/tmp/onyx-shim3.log`) listens on `127.0.0.1:26657`: CONNECTs through the egress proxy (creds from env only), TLS with ALPN `http/1.1` (a no-ALPN ClientHello stalls the handshake on this path), rewrites the Host header for Cloudflare. Use `-remote 127.0.0.1:26657` for all `gnokey` Onyx calls. Coordinator verified: shim PID 51254 running and listening; realm sha256 still `d21a52869091857ceb67e58cfd09c9a6846aa024fa555037733bbb128db6cad9` (untouched); TOOLCHAIN.md status block present (lines 54–74).

**Balance check via the shim:** `gnokey query bank/balances/g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k` → `height: 0, data: ""` — unfunded, as expected.

**The blocker (exact, from the faucet's own JS bundle):** the Onyx faucet (`https://faucet.onyx.testnets.gno.land` via `https://faucet.gno.land`, amounts 100/200/300 GNOT) requires BOTH an **hCaptcha solve** (sitekey `85609fa2-6ed6-4fe0-904c-2bae865ab6ec`) AND **GitHub OAuth login** (`read:user` scope → `verifyGithubCode` flow) — browser-only, no API path usable from this VM. The agent stopped at this step and did not improvise.

**Exact resume step (for the parent / live browser):** open `https://faucet.gno.land` → pick **Onyx** → paste deployer address **`g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k`** → request **300 GNOT** (max offered; addpkg + storage + seeding needs headroom) → solve hCaptcha + GitHub OAuth → then re-dispatch the Backend to resume from TOOLCHAIN step 1 (balance check). Everything else is ready: key exists, shim running, procedure unchanged (`--simulate only` → addpkg → verify → seed 3 tabs → re-measure gas).

**Durability gap (coordinator flag):** the shim script lives in `/tmp` (wiped on VM reboot) — "restart it after a VM reboot" assumes the script survives, which it won't. If the VM reboots before the faucet step, the shim must be rebuilt from its description (CONNECT through egress proxy with creds from env, TLS ALPN `http/1.1`, Host header rewrite for Cloudflare); re-dispatch the Backend to rebuild it.

**Not done:** no `addpkg`, no tx hash, no Onyx realm path/address — nothing for the Frontend to switch `config.ts` to; it keeps building against the local dev realm. No seed tabs, no Onyx gas re-measurement. README.md not updated (deploy section is for after a real deploy). DESIGN.md untouched.

## 11. Build status summary — all 9 children complete (09:03 WIB)

| Area | Status |
|---|---|
| Realm (Backend Phase 2) | ✅ 49/49 `gno test` PASS, fmt/lint clean, gnodev E2E green (3 fresh chains) |
| QA gate | ✅ QA PASS (49/49 ×3, break-the-realm both caught, E2E re-run green) |
| Frontend Phase 2 | ✅ 42/42 e2e PASS, tsc/build clean, preview 200, BROWSER-VERIFICATION.md FINAL |
| PM gate | ✅ Granted (design review + QA PASS) |
| **Onyx deploy** | ❌ **BLOCKED at step 1 — faucet (hCaptcha + GitHub OAuth, browser-only)** |
| Onyx gas re-measurement | ⏳ After deploy (local devnet numbers only so far) |
| Adena browser verification | ⏳ Needs Onyx deploy + a live browser (parent) |
| Demo video | ⏳ Needs Onyx + browser verification (script ready in BROWSER-VERIFICATION.md) |
| Public repo | ⏳ Fajar must create it (D2, needed by 15 Dec) |
| DoraHacks submission | ⏳ Parent/Fajar only, after the package is verified (D5) |

**Next:** the faucet step (live browser, ~2 min + hCaptcha + GitHub OAuth) → re-dispatch the Backend to resume from TOOLCHAIN step 1 → deploy → Frontend config switch → Adena browser verification (parent) → demo video → public repo → submission package. Deadline 18 Dec 08:00 WIB.
