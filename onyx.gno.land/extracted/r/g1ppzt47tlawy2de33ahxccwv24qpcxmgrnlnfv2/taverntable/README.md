# 🍺 TavernTable

**A community menu board on Gno.land: local spots, real menu prices, and
neighbours who verify them.**

Built for the **Gnome Tavern Hackathon** (Gno.land × DoraHacks, Nov–Dec 2026).

- **Live on Onyx testnet:** _placeholder — link added after deployment_
  (`https://onyx.testnets.gno.land/r/<deployer>/taverntable`)
- **Demo video:** _placeholder — link added before submission_
- **License:** MIT

## The problem

Local food prices live in people's heads and in stale photos of menus.
Search engines show you a warung exists; nobody tells you whether the
kopi tubruk still costs IDR 8,000 or quietly became IDR 12,000 last month.
Price data goes stale fast, and there is no shared, accountable record of
who checked what, and when.

## The idea

TavernTable is one Gno realm that works like the chalkboard in a tavern,
except the whole neighbourhood can write on it — and every claim is
signed:

1. **Add a spot** you love (`AddSpot`) — name, area, category, a note.
2. **List its menu** (`AddItem`) — item name, price in whole currency
   units, 3-letter currency code.
3. **Verify prices** you checked in person (`VerifyPrice`). One vote per
   person per price version, and never on your own item.
4. **Report stale prices** (`ReportStale`) when a price has changed.
5. **Update the price** (`UpdatePrice`, item or spot creator only). The
   version bumps and the vote counts reset to zero, so a changed price
   has to earn the community's trust again.

Every price carries a **freshness score**:

```
freshness = 10 × verifications − 15 × stale reports + recency bonus
```

The recency bonus decays as a price version ages on chain (+10 under
10,000 blocks, +5 under 50,000, +2 under 200,000). Spots are ranked by
the sum of their items' freshness, so the board's front page is always
"where can I eat nearby, and can I trust these prices?"

**Prices are data, never money.** The realm holds no coins, takes no
payments, and has no admin keys. There is nothing to steal and nobody
to rug — the worst a bad actor can do is post a wrong price, which the
community can flag stale in one transaction.

## Why Gno.land fits

- **The realm *is* the app.** `Render` serves the board as Markdown on
  gnoweb — no backend, no separate frontend, no hosting bill. The
  Actions tab gives every visitor call forms for free.
- **Signed claims.** Caller identity comes from `cur.Previous()`, so a
  verification is attributable to an address, and one-person-one-vote
  per price version is enforced by the realm, not by a terms-of-service.
- **Events for indexers.** Every action emits a `chain.Emit` event
  (`SpotAdded`, `ItemAdded`, `PriceVerified`, `PriceReportedStale`,
  `PriceUpdated`), so a future map or mobile client can index the board
  without scraping state.
- **Markdown-injection safe.** All user text passes through
  `sanitize.InlineText` / `sanitize.TableCell` from
  `gno.land/p/nt/markdown/sanitize/v0` before it reaches `Render`.

## API

| Function | Who | What it does |
|----------|-----|--------------|
| `AddSpot(name, area, category, note) uint64` | anyone | Register a spot. Duplicate name+area (case-insensitive) is rejected. |
| `AddItem(spotID, name, price, currency) uint64` | anyone | Add a menu item. Price > 0 whole units; currency is a 3-letter code. |
| `VerifyPrice(itemID)` | anyone except item creator | "I checked, this price is right." Once per address per version. |
| `ReportStale(itemID)` | anyone except item creator | "This price is wrong now." Once per address per version; mutually exclusive with verifying. |
| `UpdatePrice(itemID, newPrice)` | item or spot creator | New price version; votes reset, history count kept. |
| `Freshness(itemID) int` | read | Current freshness score of an item. |
| `Stats() string` | read | One-line board summary. |
| `TopSpots(limit) string` | read | Best-ranked spots, one per line. |
| `SpotInfo(spotID) string` | read | Spot + menu in plain text. |
| `ItemInfo(itemID) string` | read | One item with votes and score. |
| `Render(path) string` | read | `""` = board home, `"spot/<id>"` = spot page with menu. |

Validation: length limits on every string, price capped at 10¹² whole
units, invalid IDs panic with a clear message (the Gno convention —
the transaction aborts, state is untouched).

## Run it locally

Requires the Gno toolchain (developed against **gno v1.8.1**, Go 1.25.9).
Install it with the official installer from
[docs.gno.land](https://docs.gno.land/builders/getting-started/), or build
from source:

```sh
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git
cd gno && make install   # installs gno, gnokey, gnodev
```

Then, in this directory:

```sh
gno fmt ./...
gno lint ./...
gno test .               # 15 tests: rules, panic cases, ranking, render
gnodev .                 # local chain + gnoweb, accounts pre-funded
# open the printed URL and browse to the taverntable realm
```

> **Module path note:** `gnomod.toml` ships with the placeholder module
> `gno.land/r/taverntable/taverntable` for local development. Permissionless
> realm paths on a shared network live under the deployer's own address,
> so before deploying, change it to
> `gno.land/r/<g1-deployer-address>/taverntable`.

## Deploy to the Onyx testnet

Network: chain ID `onyx-1`, RPC `https://rpc.onyx.testnets.gno.land:443`,
faucet <https://faucet.gno.land>, explorer <https://onyx.testnets.gno.land>.

```sh
# 1. Create a dedicated testnet key (never reuse it for real funds)
gnokey add taverntable-dev
gnokey list                       # note the g1... address

# 2. Fund it from the faucet (paste the address, pick Onyx), then check
gnokey query bank/balances/<g1-address> \
  -remote https://rpc.onyx.testnets.gno.land:443

# 3. Point gnomod.toml at your namespace (see note above), then deploy.
#    Gas fee is a flat amount in ugnot (floor: 1 ugnot per 1000 gas);
#    storage deposit locks 100 ugnot per byte of code + state.
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<g1-address>/taverntable" \
  -pkgdir . \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  taverntable-dev

# 4. Seed the board and try the loop
gnokey maketx call -pkgpath "gno.land/r/<g1-address>/taverntable" \
  -func AddSpot -args '"Kedai Senja"' -args '"Kediri"' \
  -args '"coffee"' -args '"best tubruk in town"' \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  taverntable-dev
```

The realm page then lives at
`https://onyx.testnets.gno.land/r/<g1-address>/taverntable`, with spot
pages at `.../taverntable:spot/<id>`.

> **Storage deposit:** `addpkg` locks 100 ugnot per byte uploaded.
> Deploying just `taverntable.gno` + `gnomod.toml` (~18 KB) locks
> roughly **1.8 GNOT** of testnet funds; including the README and
> license brings it to ~2.7 GNOT. Deploy from a clean copy of the
> directory with only the files you want on chain if faucet funds are
> tight, and simulate first (`-simulate only`) to size gas exactly.
>
> **Sandboxed network?** If `gnokey`/`gno` fail with a TLS handshake
> error while `curl` works, your HTTPS egress proxy is not honoured by
> the Go RPC client. Run `python3 tools/rpc-proxy.py` and point
> `-remote http://127.0.0.1:26657` at it; it forwards JSON-RPC to the
> public Onyx RPC (with retries for its intermittent 502s) and never
> sees your keys.

## Security & limitations

- **No custody, no payments, no admin.** Nothing in the realm moves
  coins; there is no owner who can edit or delete entries.
- **Caller identity** is `cur.Previous().Address()` inside crossing
  functions — the runtime-validated caller, not a parameter.
- **Sybil resistance is economic, not absolute.** One vote per address
  per version stops casual double-voting; a determined actor can still
  fund many addresses. Stale reports (-15) outweigh verifications (+10)
  so a small honest minority can flag a gamed price.
- **Vote keys accumulate.** Old-version vote keys stay in state as an
  audit trail; at scale this wants pruning or an AVL-backed design.
- **Prices are whole units** (no decimals): right for IDR-style
  currencies, coarse for USD-style ones. A minor-unit field is on the
  roadmap.
- **No photos or geolocation yet** — area is a free-text label, which
  keeps the realm small and the demo honest.

## Roadmap (retention path)

The hackathon's retention prizes reward winners who keep shipping for
3–6 months: live on mainnet, monthly releases, growing unique users and
transactions, public updates. TavernTable's plan toward those bars —
ambitious, not promised:

- **Month 1:** mainnet deployment under a registered namespace; seed
  50+ real spots across a few Indonesian cities with the first
  community verifiers; minor-unit prices; area pages in `Render`.
- **Month 2:** a lightweight map/list web client reading realm state
  and events; photo links per spot; "price changed" event feed.
- **Month 3:** target the first retention checkpoint — monthly release
  cadence, ~50 unique addresses, ~500 direct transactions, ~20 monthly
  active users, 2 public updates a month, growing community following.
- **Months 4–6:** spot-owner claims (a spot's real owner can take over
  menu upkeep), verifier reputation from lifetime accuracy, other
  realms embedding TavernTable prices; scale toward ~100 unique
  addresses, ~1,500 transactions, ~50 MAU.

## Repository layout

```
taverntable.gno       the realm (state, rules, scoring, Render)
taverntable_test.gno  board tests (validation, ranking, render, escaping)
vote_test.gno         voting tests (verify/stale rules, price updates)
gnomod.toml           module path (placeholder namespace, see above)
README.md             this file
SUBMISSION.md         DoraHacks submission draft
docs/DEMO.md          2-minute demo video script
tools/rpc-proxy.py    local RPC proxy for sandboxed networks (see below)
LICENSE               MIT
```
