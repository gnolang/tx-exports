# Arena Rewards — on-chain settlement for a browser FPS

Arena Ledger is a browser-based, peer-hosted first-person shooter where the
match result itself is settled by the chain. This realm is the money layer: it
opens rooms, escrows entry fees, decides who won from the players' own signed
reports, and pays out. Gameplay stays free and instant; only settlement touches
Gno.

Live today:

- Game — https://judetulel.github.io/arena-ledger/
- Realm on Onyx testnet — `gno.land/r/g15kxg0rv5nf5hvjf5myc4cm2pm9c5tdzgkcum76/arena_ledger`
  (deployed with this README; the source here declares `package arena_rewards`
  for the devnet, so the package clause and the path element must be renamed
  together when publishing at a new path)
- Source — https://github.com/JudeTulel/arena-ledger

## The problem

Competitive web games have no neutral money layer. Wagers mean trusting a
server operator who can skim, refuse payouts, or disappear. Smart-contract game
tokens "fixed" that by putting the *game* on chain, which no FPS can afford at
minutes of latency per action.

## The split

Keep the game off chain; put only the dispute surface on chain.

1. A host opens a room with an entry price. Each player pays their own seat.
2. When the round ends, every seated wallet submits the table it observed
   (`kills:deaths` per seat) in one transaction.
3. The realm resolves once a strict majority of the frozen roster has submitted
   the same table, then credits 60/30/10 of the pool to the top three.
4. No majority before the deadline? Anyone may call `Expire`; every seat is
   refunded in full and any reserved boost returns to the community pool.
5. Balances are pull-based (`ClaimRewards`), so a payout never depends on the
   host, the peer lobby, or this realm's owner being online.

That is the thesis: **use the chain exactly where trust is required — escrow,
roster, resolution, refunds — and nowhere else.**

## What already exists

- Playable three.js FPS in the browser, peer-hosted over PeerJS, with bots, six
  weapons, three arenas and nine-clip character animation.
- Paid private rooms: host sets a GNOT price, entrants pay their own seat from
  the in-game staging bay, and the roster table shows PAID/PENDING live from the
  chain roster.
- Quick Play: a shared public room where 40% of each entry funds the community
  pool and the rest is ranked prize money.
- Settlement screen: per-match table of kills, deaths, K/D, projected payout,
  and live signature chips for which wallets have approved.
- This realm, exercised end to end on a local devnet, then deployed to Onyx.

## Why Gno

- Deterministic, cadence-free realms settle a whole round in ~1.8–1.9 M gas per
  write at `1ugnot`/gas — about 20 GNOT for a complete three-player match, with
  no oracle and no bridged wrapper token to audit.
- Realm state is the API: `MatchStatus(id)` returns host, roster, clocks,
  entry, pool and closure in one free query, so the client needs no indexer to
  run a match.
- The settlement asset is the native token.

## Protocol summary

- 3–10 seats per room; entry 1 ugnot to 1,000,000,000,000 ugnot per seat.
- Private rooms: 3% of the combined entries to the deployer. Quick Play: 40% of
  each entry to the community pool, the rest reserved as ranked prizes. Shares
  round down to whole ugnot.
- Lobby window 30 minutes. The host sets the round length when opening a private
  room (30–600 s); Quick Play rounds are 120 s. The vote window is 10 minutes
after the round ends.
- Resolution needs a strict majority of the frozen roster on one table. Kill
  ties break by earlier roster seat; integer rounding remainder goes to first
  place.
- Quick Play boost: when the community pool covers 1.2 GNOT per seated player,
  the realm reserves it at `Start` and doubles the prizes; expiry releases it.
- Expiry is permissionless after the deadline and refunds every wallet.

## Status, and what is not solved

Pre-mainnet. The realm has been driven end to end on a local devnet (open →
join → start → vote → settle → claim, plus expiry and full refunds) and runs on
Onyx testnet for external testing.

The unsolved part matters: **results are peer-reported, so a colluding majority
of the roster can approve a false table.** The honest minority is not enough on
its own. Keep stakes testnet-sized until independent verification exists. That
gap is the first thing a grant should close, not the last.

## What funding would buy

1. **Independent result verification** — server-signed match attestations and a
   replayable event log, so honest clients cannot be outvoted by collusion.
2. **Security review of this realm** — split-vote griefing, expiry/liveness
   assumptions, deposit handling.
3. **Persistent infrastructure** — a dedicated Onyx-class node and a match
   history indexer, so rooms do not live on a laptop devnet.
4. **Presentation** — owned character/VFX art (current models are store
   placeholders), mobile controls, audio.

Costs are measured, not estimated: deploying this realm on Onyx took 30.7 M gas
plus ~7.1 GNOT of storage deposit, and a full match costs ~20 GNOT of fees plus
its stakes. Ten matches a day for a month is under 10 GNOT of chain fees once
deployed.

## Verify it

```bash
# Render the realm
curl -s "https://rpc.onyx.testnets.gno.land:443/abci_query?path=\"vm/qrender\"&data=0x$(printf '%s:' gno.land/r/g15kxg0rv5nf5hvjf5myc4cm2pm9c5tdzgkcum76/arena_ledger | xxd -p | tr -d '\n')"

# Or read a match with the tooling
gnokey query vm/qrender -remote https://rpc.onyx.testnets.gno.land:443 \
  -data "gno.land/r/g15kxg0rv5nf5hvjf5myc4cm2pm9c5tdzgkcum76/arena_ledger:MatchStatus/<id>"
```

Note: the public Onyx RPC returns empty data for `vm/qfile`/`vm/qrender` on
some queries; `https://onyx.testnets.gno.land/r/<pkg>/` is the reliable view.

## Deploy and test

Use Gno and gnokey v1.8.1; run `gno lint .` and `gno test .` here first.

From the repository root, copy `.env.example` to `.env` and set
`GNO_DEPLOYER_KEY` to a funded Onyx key. `GNO_PKG_PATH` must be inside a
namespace that key controls, and must match the module path in
`contracts/rewards/gnomod.toml` exactly. If the path is already live, deploy to
a fresh one.

```powershell
$deploy = Get-Content -Raw .env | ConvertFrom-StringData
$addPkg = @(
  '-pkgpath', $deploy.GNO_PKG_PATH,
  '-pkgdir',  $deploy.GNO_PKG_DIR,
  '-remote',  $deploy.GNO_RPC_URL,
  '-chainid', $deploy.GNO_CHAIN_ID,
  '-gas-wanted', $deploy.GNO_GAS_WANTED,
  '-gas-fee',    $deploy.GNO_GAS_FEE
)
gnokey maketx addpkg @addPkg -simulate only $deploy.GNO_DEPLOYER_KEY   # dry run
gnokey maketx addpkg @addPkg $deploy.GNO_DEPLOYER_KEY                  # publish
```

Then point the game at it: paste the package path into the
`arena:rewards-realm` meta tag in `game/index.html` (GitHub Pages is static, so
the meta tag is the config) and serve the game over HTTPS.

Test with three separately funded Adena wallets: open a private room at a custom
price such as 0.002501 GNOT and check that all three send exactly `2501ugnot`;
repeat with Quick Play at `2000000ugnot`. Start each round, enter the arena,
approve the same table from two wallets, then claim a winner's balance. Use one
more match to verify expiry and refund.

## Repository layout

```
game/                 browser client (three.js, PeerJS, Adena wallet bridge)
contracts/rewards/    this realm
dev/                  devnet scripts: up/down/status, faucet-funded wallets
```
