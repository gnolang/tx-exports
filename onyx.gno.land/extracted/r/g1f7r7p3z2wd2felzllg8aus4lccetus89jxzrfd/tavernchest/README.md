# Tavern Chest

A judged prize competition run entirely in a Gno realm, on Gno.land.
Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land).

> **Unofficial project.** Tavern Chest is an independent entry in the
> Gnome Tavern Hackathon. It is not affiliated with, endorsed by, or
> connected to Gno.land, the Gno team, or DoraHacks. The name contains
> no "Gno" prefix, as the hackathon rules require.

**Deadline: Fri Dec 18, 2026, 02:00 WAT (01:00 UTC).** Submit
**Thu Dec 17, 20:00 Lagos** — six hours early. Testnet only (Onyx,
`onyx-1`). Mainnet is for the retention phase, after Dec 21 — do not
deploy there for the submission.

## The pitch in one line

An organiser locks the full prize pool on day one, in public; a named
judge panel scores every entry on a weighted rubric, with hidden scores,
public reasons, conflict recusal and judge normalisation; the realm
ranks the entries and pays a fixed prize table to winners who claim.
Nothing about this is a trust-me promise — the pool, the scores, the
normalisation and the payouts are all on-chain and checkable.

## The idea in plain English

1. An organiser creates a competition and locks the full prize pool in
   public, on-chain, on day one. The pool must equal the prize table
   exactly — not a coin more, not a coin less.
2. Builders submit entries (title, repo link, optional realm path).
   One submission per builder. Judges cannot submit entries.
3. Judges **commit** a hash of their scores, then **reveal** the scores
   with a one-line public reason each. Scores are hidden while judging
   is open, so no judge can copy another judge's scores.
4. A judge who has a conflict with an entry declares it and is recused:
   they cannot commit or reveal for that entry, and their scores for it
   do not count.
5. When the reveal deadline passes, anyone can finalise. The realm
   normalises the scores — a harsh judge and a lenient judge are pulled
   to the same mean — ranks the entries, and fixes the prizes. An entry
   with fewer than 2 revealing, non-recused judges is unranked, and its
   prize slot goes to the next eligible entry.
6. Winners claim. The upfront tranche (25%) is paid on claim; the two
   retention tranches (25% / 50%) are paid when a majority of judges
   approve each checkpoint.
7. After the claim deadline, whatever is left — unclaimed prizes, unused
   prize slots — returns to the organiser. The chest can never get stuck.

The rules set at creation — judges, weighted rubric, prize table,
deadlines — are frozen from the first submission. There is no function
that changes them.

## The Tavern Chest Cup (proof before judging)

One real competition, run on Onyx testnet with outside entrants and
judges, before submission:

- **Theme:** Best README among Gnome Tavern entries
- **Pool:** 30 testnet GNOT from the faucet — **15 / 10 / 5** for ranks 1–3
- **Rubric:** Clarity 40, Setup steps that work 30, Explains the Gno design 30
- **Judges:** 3 people from outside the team, recruited in the
  hackathon Discord channel and on X. Judges do not enter.
- **Entrants:** target 10+ Gnome Tavern builders, each submitting from
  their own wallet. No team wallets as entrants or judges.
- **Schedule:** opens Dec 13; submissions close Dec 15, 12:00 Lagos;
  commit/reveal Dec 15 / 16; finalise and claim Dec 16, claims filmed
  for the demo.
- **Fallback:** if fewer than 5 outside entrants join by Dec 15, the Cup
  runs anyway and the README says exactly who took part. Self-generated
  usage does not count and could get the entry disqualified.

## Judges' two-minute path

1. Open the Cup's competition page: `/c/1` on gnoweb.
2. Open one entry: `/c/1/e/1` — rubric, each judge's scores and public
   reason, recusals, final score and rank, raw and adjusted scores side
   by side, with the normalisation formula.
3. Open the audit page: `/c/1/audit` — pool locked, paid, owed and
   reclaimable, every payout with its block height.

## Architecture

Two deployed pieces, both on Onyx testnet (`onyx-1`):

| Piece | Path | What it is |
|---|---|---|
| Scoring package | `gno.land/p/<ns>/chest/v0` | Pure package, never touches coins: rubric validation, weighted totals, judge normalisation at ×100 fixed point, ranking and tie-breaks, prize-table split, commit-hash helper. |
| Competition realm | `gno.land/r/<ns>/tavernchest` | Competitions in an `avl.Tree`, escrowed GNOT, all transactions, gnoweb Render pages. Judge panel membership via `gno.land/p/moul/authz/v0` `MemberAuthority`. |

The package is also vendored under `p/chest/v0/` inside the realm
directory, so the two pieces travel together. `ReadMemPackage` reads
only the top-level directory when deploying, so the nested copy is
ignored on deploy and is safe to ship.

### Scoring rules (math in the package)

- Each judge scores each criterion 0–10. Raw score = weighted sum / 10
  (0–100). Weights must sum to 100.
- Normalisation removes harsh/lenient bias, all integer math at ×100
  fixed point: adjusted = min(100, max(0, raw − m_j + M)), where m_j is
  judge j's mean raw and M is the mean across all judges. An entry's
  score is the average adjusted score from judges who revealed and did
  not recuse. An entry with fewer than 2 such judges is unranked.
- A judge who commits but does not reveal has those scores dropped, and
  the miss shows on their scorecard.
- Ties go to the higher score on the first criterion, then to the
  earlier submission. Rank n wins the nth amount in the prize table;
  amounts with no eligible entry go back through `Reclaim`.
- Commit hash = sha256 of entry ID, scores, reason and salt, joined in
  a fixed order, hex-encoded.
- A prize splits into tranches, default **25% upfront, 25% at
  checkpoint 1, 50% at checkpoint 2** (the same 1:1:2 shape as the
  Gnome Tavern retention prize). Rounding remainder goes to the last
  tranche.

### Functions

| Function | Who | What it does |
|---|---|---|
| `CreateCompetition(title, criteriaNames, criteriaWeights, judges, prizeTable, submitBlocks, commitBlocks, revealBlocks, claimBlocks)` + pool sent with the call | organiser | Creates a competition, locks the pool. Coins sent must equal the prize table exactly. Deadlines are durations in blocks from now. |
| `Submit(compID, title, link, realmPath)` | builder (not a judge) | Adds one entry. One per builder, before the submission deadline. |
| `DeclareConflict(compID, entryID)` | judge | Recuses from an entry, before the commit deadline and before committing for it. |
| `CommitScores(compID, entryID, hash)` | judge | Commits the sha256 of (entry ID, scores, reason, salt), before the commit deadline. |
| `RevealScores(compID, entryID, scores, reason, salt)` | judge | Reveals after the commit deadline and before the reveal deadline. The hash must match the commit exactly. |
| `Finalize(compID)` | anyone | After the reveal deadline: normalises, ranks, fixes prizes. |
| `Claim(compID)` | winner | Pays the upfront tranche (25%), before the claim deadline. Once per winner. |
| `ApproveTranche(compID, entryID, tranche)` | judge | Approves a held-back tranche (1 or 2). A majority of judges must approve before the winner can claim it. Recused judges cannot approve. |
| `ClaimTranche(compID, tranche)` | winner | Pays tranche 1 or 2 once approved, before the claim deadline. Once per winner per tranche. |
| `Reclaim(compID)` | organiser | After the claim deadline, returns whatever is left (unclaimed prizes, unused slots, unclaimed tranches). |
| `GetCompetition(compID)` | anyone, read-only | A competition (copy). |
| `ListCompetitions()` | anyone, read-only | All competitions, in creation order. |
| `GetEntry(compID, entryID)` | anyone, read-only | One entry. |
| `GetLeaderboard(compID)` | anyone, read-only | Entries by final score, ties by first criterion then submission order; unranked entries last. |
| `GetScorecard(compID, judge)` | anyone, read-only | One judge's scores, mean, normalisation offset, misses. |
| `Solvency(compID)` | anyone, read-only | Pool locked, paid, owed, reclaimable, realm balance, solvent or not. |
| `Totals()` | anyone, read-only | Realm-wide locked / paid / refunded (ugnot). |
| `GetPhase(compID)` | anyone, read-only | Current phase: submissions / commit / reveal / finalised / reclaimed. |
| `Balance()` | anyone, read-only | Ugnot currently held by the realm. |
| `Render(path)` | gnoweb | `/`, `:c/<id>`, `:c/<id>/e/<n>`, `:c/<id>/j/<addr>`, `:c/<id>/audit`, `:guide`, with txlink action buttons. |

### Limits

- Max 10 judges, max 5 criteria, max 5 prize ranks, max 50 entries per
  competition. Lists are bounded so no call can run away.
- Prize table amounts must each be > 0 and sum to the locked pool.
- Reasons are at most 200 characters.
- Deadlines are block heights (about 5 seconds per block on Onyx: 1 day
  is ~17,280 heights). They are set at creation and frozen from the
  first submission.

## Security rules

- **The pool is the coins actually sent.** `CreateCompetition` reads
  `unsafe.OriginSend()` and rejects anything that is not exactly the
  prize-table total. There is no partial funding and no top-up.
- **Direct user calls only.** Every function that moves money requires
  `cur.Previous().IsUserCall()` and takes the caller from the previous
  realm's address. A call routed through another realm cannot spend or
  claim. (`IsUser()` is not used: it would let a user-run ephemeral
  realm consume the send envelope first. See `effective-gno.md`.)
- **After the lock, no function moves money** except `Claim`,
  `ClaimTranche` and `Reclaim`. No admin, no pause, no withdrawal.
- **Every payout records its state change before sending coins**, and
  one claim per winner per tranche — a second attempt fails.
- **At every height, the realm balance is at least what it still owes.**
  Checkable through `Solvency()`. After a reclaim, unclaimed prizes are
  forfeit and no longer counted as owed.
- **Terms are frozen from the first submission.** Judges, rubric, prize
  table and deadlines cannot change; there is no function that changes
  them, and no judge registration after creation.
- **Recused judges cannot commit, reveal, or approve tranches** for the
  entry they recused from. Judges cannot submit entries.
- **Render sanitises.** Titles, links, reasons and addresses are passed
  through `gno.land/p/nt/markdown/sanitize/v0` (`InlineText` / `URL`)
  before going into markdown, per the Gno security guide — the path and
  those values are attacker-controlled input.
- **No pointer to a package type stored in realm state is returned.**
  Getters return copies or narrow read-only views.

## How to run the tests

Prerequisites: Go 1.25+ and the `gno` binary built from
[gnolang/gno](https://github.com/gnolang/gno) v1.8.0.

```bash
# Build the gno CLI once (from the gno repo)
go build -o /tmp/gno ./gnovm/cmd/gno

# Copy the realm and the scoring package into the gno repo's examples/,
# so gno.land/p/... imports resolve locally without a network fetch.
# (A symlink does NOT work here: gno test resolves the symlink to the
# physical path outside the repo, finds no gnowork.toml, and tries to
# download the imports from rpc.gno.land.)
rsync -a --delete ~/workspace/tavern-chest/ <gno-repo>/examples/gno.land/r/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/tavernchest/
rsync -a --delete ~/workspace/tavern-chest/p/chest/v0/ <gno-repo>/examples/gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0/

# Scoring package: 9/9 pass
cd <gno-repo>/examples/gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0 && /tmp/gno test . -v
# Realm: 12/12 pass
cd <gno-repo>/examples/gno.land/r/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/tavernchest && /tmp/gno test . -v
```

**Test results (2026-12-09, Gno v1.8.0, `gno test`): 21/21 pass**,
0 fail — 9 in the scoring package, 12 in the realm:

- Scoring package: weighted totals, commit hash, normalisation against
  a hand-worked example (judge A raws 80/60/40, judge B 90/70/80 →
  adjusted A 90/70/50, B 80/60/70, entry scores 85/65/60), missing
  scores and clamping, empty entry score, ranking and tie-breaks,
  prize-table validation, tranche splits (15 GNOT → 3.75 / 3.75 / 7.5;
  rounding remainder to the last tranche).
- Realm: full competition lock → claim → reclaim with balances checked
  at each step (winner 1 paid in full 15 GNOT across three tranches,
  winner 2 upfront only, winner 3 never claims, 12.5 GNOT reclaimed,
  realm balance back to its starting value); lock rejected on wrong
  coins (29 GNOT, zero pool, bad rubric weights, duplicate judge,
  organiser as judge); reveal mismatch rejected (wrong salt, wrong
  score, reveal without commit, reveal before the commit window, second
  reveal); judge no-reveal drops scores and ranking holds (scorecard
  shows the misses); recusal leaves 1 judge = unranked, prize slot
  passes to the next eligible entry; tie-breaks by first criterion then
  submission order; double / early / late / non-winner claims fail;
  tranche claim without majority approval fails; cross-realm call
  cannot spend or claim; judge and non-judge guards; terms frozen;
  solvency, scorecards and all Render routes; second competition
  independent of the first.

A Dec 10 spike (`/tmp/spike`, `TestSpikeLockAndClaim`, passing)
confirmed the Gno v1.8 APIs on a minimal lock-and-claim realm before
this build: `chain/runtime.ChainHeight()`, `avl.Tree`, `authz`
`MemberAuthority`, `txlink`, `banker.NewBanker(BankerTypeRealmSend)`,
`sha256.Sum256` + `hex.EncodeToString`.

## Deploy to testnet (Onyx, `onyx-1`) — Dec 12

Prerequisites: `gno` / `gnokey` installed, an Adena wallet, testnet GNOT
from the faucet.

**1. Paths — already set (Dec 9).** The realm path is
`gno.land/r/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/tavernchest` and
the scoring package is
`gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0`
(in `gnomod.toml`, `chest.gno`, `render.gno`, `p/chest/v0/gnomod.toml`),
re-tested 21/21 under those paths. The realm path's last element must
match the package name (`tavernchest`), so do not use a hyphen.

**2. Deploy the scoring package first, then the realm — see
`deploy-commands.sh` and `DEPLOY.md` for the exact commands.**
Do NOT use the old `-simulate` form below in this section; gnokey
v1.8.0 needs `-simulate only` plus `-gas-wanted`, and the deploy must
run on a machine where gnokey can reach the Onyx RPC (it cannot from
the build machine) with the deployer key imported.

```bash
# Simulate the gas first, then deploy. Do not copy a flat gas fee
# from another project — the fee you offer is deducted in full and
# never refunded.
gnokey maketx addpkg \
  -pkgpath "gno.land/p/<your-address>/chest/v0" \
  -pkgdir p/chest/v0 \
  -simulate -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key-name>

gnokey maketx addpkg \
  -pkgpath "gno.land/p/<your-address>/chest/v0" \
  -pkgdir p/chest/v0 \
  -gas-fee <simulated> -gas-wanted <simulated> \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key-name>

# Then the realm, same pattern, -pkgdir .
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-address>/tavernchest" \
  -pkgdir . \
  -simulate -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key-name>
```

**3. Verify on gnoweb:**
`https://testnets.gno.land/r/<your-address>/tavernchest` — check the
Render, Source, and Actions tabs. Run RealmCheck on the deployed realm
and put the score here (not done yet — the realm is not deployed).

**4. Create the Cup and run it** (see the Cup section above): lock 30
test GNOT, 3 judges, rubric 40/30/30, prize table
`[15000000, 10000000, 5000000]` ugnot. Record the demo video against
this live deployment, not localhost.

**Do not deploy to mainnet (`gnoland-1`) for the hackathon submission.**
Mainnet is retention-phase only, after Dec 21.

## Submission checklist (all ticked by Dec 17, 20:00 Lagos)

- [ ] Package and realm deployed on Onyx (`onyx-1`), both gnoweb links
- [ ] Public repo with MIT license and tagged v1.0 release
- [ ] README: one-line pitch, live links, judges' two-minute path,
      three gnokey commands to try, architecture, security rules and
      tests, RealmCheck score, limits, unofficial-project notice
- [ ] Demo video under 3 minutes: problem in 15 seconds, then the Cup
      from locked pool to claimed prize, then the audit page
- [ ] Short description on DoraHacks with the Cup's numbers (entrants,
      judges, GNOT paid)
- [ ] `gno test` passing on both packages, command in the README
- [ ] No "Gno" prefix anywhere
- [ ] Final read-through matching every README claim to what is deployed
- [ ] KYC documents ready in case of a win (deadline Dec 22)

## What was cut (from the plan's cut list)

- Disputes / appeals / arbitration — a builder who disagrees with a
  score has the public vote record, not an appeal button.
- Any token, NFT, or badge.
- AI judging or AI summaries.
- A separate web frontend or backend — gnoweb pages only, plus txlink
  action buttons.
- Judges changing after the first submission, or open judge registration.
- Payment in tokens other than GNOT.

## Honest limits

- **GNOT, not a stablecoin.** Prize pools are in GNOT. For real
  organisers, the next step is a stablecoin prize pool.
- **Judges are trusted for their scores, not for the money.** The realm
  guarantees the payout follows the votes and the normalisation. It does
  not guarantee the votes are fair.
- **Normalisation can surprise.** A judge who scores everyone low gets
  pulled up; a judge who scores everyone high gets pulled down. Raw and
  adjusted scores are shown side by side on every entry page, with the
  formula, so nobody has to take it on trust.
- **No appeal process.** Deliberate, see the cut list.
- **Adena wallet friction.** First-time users need a wallet and testnet
  GNOT. The demo shows the faucet step.
- **Entries need 2 revealing judges to rank.** An entry with 1 judge
  wins nothing, even if that judge scored it 10/10.

## Deviations from the Dec 7 build (and why)

The Dec 7 build (`CreateChest` / `Vote` / `Payout` / `Claim` /
`Refund`, 16/16 tests) is superseded by this v1. It had no
commit-reveal, no normalisation, no recusal, no weighted rubric and no
tranches, and one chest per realm. This build replaces it: multiple
competitions per realm in an `avl.Tree`, commit-reveal scoring, judge
normalisation, recusal, weighted rubrics, retention tranches, and
`Solvency()` / scorecard reads. The old API (`CreateChest`, `Vote`,
`Payout`, `Refund`) no longer exists.

## Gno v1.8 API notes (verified against the v1.8.0 source, not memory)

- Block height is `chain/runtime.ChainHeight()`; `std.GetHeight` is
  deprecated in favour of it.
- `gno.land/p/nt/avl/v0` `Tree`: `Set` / `Get` / `Has` / `Iterate`,
  values are `any`.
- `gno.land/p/moul/authz/v0`: `NewWithMembers`,
  `NewMemberAuthority`, `MemberAuthority.Has(addr)`,
  `Authorizer.DoByPrevious`. An `Authorizer` stored as realm state is a
  proven pattern (see `r/gnops/valopers/admin.gno`).
- `gno.land/p/moul/txlink/v0`: `txlink.NewLink(fn).AddArgs(...).URL()`.
- `banker.NewBanker(banker.BankerTypeRealmSend, cur)` +
  `unsafe.OriginSend()` + `IsUserCall` guard, with cross-realm rejection
  tested via `testing.SetRealm(testing.NewCodeRealm(...))`.
- `crypto/sha256` exposes only `Sum256` (no streaming `New` / Write) —
  the commit hash builds the preimage as one byte slice first.
- `encoding/hex.EncodeToString` exists.
- `testing.MakeRealm` takes a `realm` as its prev argument (use
  `testing.OriginRealm()` as seed); `testing.SkipHeights` advances height.
- `ReadMemPackage` reads only the top-level directory (ignores
  subdirectories except `filetests`), so a `p/chest/v0/` subdir inside
  the realm dir is deploy-safe.
- Versioned package names use the meaningful name, not `v0` (package
  `chest` at `.../chest/v0`).
- `gno fmt` reports a loader error (`"gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0" has
  been declared twice`) when run on the realm directory, because of the
  nested package copy; the files are still formatted clean (verified
  with `gofmt -l`, no output). Format the files individually if `gno fmt`
  complains.
- `gno test` does not follow a symlinked realm/package directory into
  the gno repo's examples workspace — copy the directories in (see the
  test section above).

## Retention plan (after Dec 21, only if the entry wins upfront)

Mainnet deploy + release 1.1 in Jan; first outside organiser in Feb;
month 3 (Mar): 50 unique addresses, 500 direct calls, 20 monthly users,
200 followers; months 4–5: one project imports the scoring package;
month 6 (Jun): 100 addresses, 1,500 calls, 50 monthly users, 500
followers. Every month: at least one release or mainnet deployment, and
at least two public updates on X.
