# 🔨 Gavel & Grail — the Tavern Auction House

A fully on-chain **English auction house** for the Gnome Tavern, built as a single
Gno.land realm. Anyone can put a treasure under the gavel; bids are escrowed in
native GNOT at the realm's own address; outbid bidders are **refunded in the same
transaction** that outbids them; last-second bids trigger an **anti-sniping
extension**; and settlement pays the seller automatically, minus a 2% house fee
that accrues to an auditable on-chain till.

There is **no backend and no separate frontend**. The realm's `Render()` output
*is* the app: gnoweb shows the live board, each auction's page, and a Hall of
Fame, and gnoweb's **Actions tab** (or `gnokey`) drives every function.

Built for the **Gnome Tavern Hackathon** (Gno.land × DoraHacks, deadline
18 Dec 2026 01:00 UTC).

---

## Why an auction house?

The Gnome Tavern already has tavern sims, quest boards, escrow tabs and
prediction markets. What it didn't have is a real **marketplace with competitive
price discovery** — the one genre that exercises the hardest parts of Gno at
once: escrowed native-coin payments, refunds, block-height time logic,
anti-sniping, settlement splits and fee accounting, all atomically, all in one
realm, all verifiable on-chain.

## How it works

1. **List** — `ListTreasure(title, lore, startBidUgnot, durationBlocks)` puts a
   treasure on the block. Opening bid ≥ 0.001 GNOT; duration 20–500,000 blocks
   (~5 s/block on Onyx).
2. **Bid** — `Bid(id)` with ugnot attached (`-send`). First bid must meet the
   opening price; later bids must beat the current bid by ≥ 1% (or 0.001 GNOT,
   whichever is larger). The previous highest bidder is refunded **in full,
   inside the same transaction**. Sellers can't bid on their own auctions.
3. **Anti-sniping** — a bid landing in the final 10 blocks extends the end by
   10 blocks.
4. **Settle** — after the end block, anyone can call `Settle(id)`. The seller
   receives the winning bid minus the **2% house fee**; the fee accrues to the
   till. No bids → the auction just closes, nothing moves.
5. **Cancel** — sellers can cancel while an auction has no bids.
6. **Hall of Fame** — patrons set a nickname (`SetNickname`) and climb the
   boards: biggest winners, richest sellers, record sales.
7. **Till** — only the keeper (deployer) can `WithdrawTill`, and only the fee
   balance. Escrowed bids are unreachable by anyone — keeper included — outside
   the Bid/Settle flows.

## Pages (Render)

| Path | What you see |
|---|---|
| `""` | The board: house ledger, open auctions ending soonest first, recently closed |
| `auction/<id>` | One treasure: lore, current bid, next minimum, blocks left, how to bid |
| `hall` | Hall of Fame: top winners, top sellers, record sales |
| `help` | The house rules + exact `gnokey` commands |

## Security notes

- The only payable function, `Bid`, follows the Gno security guide exactly as
  in the canonical `atomicswap` example: it requires a **direct user call**
  (`cur.Previous().IsUserCall()` — not `IsUser()`, which would accept
  `maketx run` ephemeral realms) and reads the amount from
  `unsafe.OriginSend()`. Together these guarantee the coins checked are the
  coins that actually landed at the realm's address; a malicious intermediate
  realm cannot fake a payment or consume the envelope first.
- All payouts use a `BankerTypeRealmSend` banker minted from the live `cur`.
  A failed send panics → the whole transaction reverts → state can never
  record a payment that didn't happen.
- Caller identity always comes from `cur.Previous()` in crossing functions —
  never from stack-walking helpers or tx-origin.
- All user text (titles, lore, nicknames) is sanitized at write time *and*
  again at render time before it reaches markdown output.
- Input caps everywhere: title ≤ 80 chars, lore ≤ 560, nickname ≤ 24,
  max 10 open auctions per seller, bounded durations and minimum bids.

## Layout

```
gavel.gno          state, listing/bidding/settlement logic, getters, events
render.gno         Render() pages: board, auction detail, Hall of Fame, help
gavel_test.gno     8 unit tests (validation, refunds, anti-sniping, splits…)
filetests/         1 end-to-end filetest: list → bid → outbid → settle
gnomod.toml        module gno.land/r/dev/gavel (dev namespace; see Deploy)
```

Events emitted for indexers: `AuctionListed`, `BidPlaced`, `AuctionSettled`,
`AuctionCancelled`.

## Run the tests

Toolchain: official Gno **v1.8.1** precompiled binaries
(<https://github.com/gnolang/gno/releases/tag/v1.8.1>) with `GNOROOT` pointing
at a v1.8.1 source checkout.

```sh
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"
gno test -v .
```

Expected: **8 unit tests + 1 filetest, all passing** (verified 5 Dec 2026).

> Tooling quirk: the filetest imports the realm by its module path; run from a
> copy of this directory inside a Gno source checkout
> (`<checkout>/examples/gno.land/r/dev/gavel`) so the import resolves locally
> instead of via the mainnet RPC. Unit tests pass from anywhere.

## Try it locally (gnodev)

```sh
# from a copy inside a Gno source checkout, as above
gnodev .
# open http://localhost:8888 → gno.land/r/dev/gavel
```

Keys in your local `gnokey` keybase are pre-funded on the devnet. Verified
locally 5 Dec 2026: board renders, `ListTreasure` + `Bid` executed via
`gnokey maketx call` (chainid `dev`), board and auction pages updated live.

## Deploy to Onyx testnet

Deployer key (already generated locally, testnet-only): **`gavel-deployer`**
→ address **`g1t0nj59d544xvryh58dehktyu7hxfqld7g0w75v`**.
The realm's keeper constant is already set to this address.

1. **Fund the key** — open <https://faucet.gno.land>, pick **Onyx**, solve the
   captcha, claim **300 GNOT** to the deployer address.
   ⚠️ The faucet is captcha-gated: this step needs a human in a browser.
   (From a sandboxed VM, `gnokey` also cannot POST to the public RPC through
   the egress proxy — deploy from a normal machine/network.)
2. **Point the module at the deployer namespace** and deploy:

   ```sh
   sed -i 's|gno.land/r/dev/gavel|gno.land/r/g1t0nj59d544xvryh58dehktyu7hxfqld7g0w75v/gavel|' gnomod.toml
   gnokey maketx addpkg \
     -pkgpath "gno.land/r/g1t0nj59d544xvryh58dehktyu7hxfqld7g0w75v/gavel" \
     -pkgdir . -broadcast \
     -gas-wanted 100000000 -gas-fee 1000000ugnot -max-deposit 20000000ugnot \
     -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
     gavel-deployer
   ```

3. Wait for the **gpas package-approval** verdict on Onyx, then browse:
   `https://onyx.testnets.gno.land/r/g1t0nj59d544xvryh58dehktyu7hxfqld7g0w75v/gavel`
4. **Seed the board** (keeper key lists; a second key, `gavel-bidder`, bids):
   three lore auctions (e.g. *The Doomhammer Stein* @ 0.5 GNOT / 20,000 blocks,
   *Moonpetal Cloak* @ 0.25 GNOT, *First Tavern Key* @ 1 GNOT), then one full
   bid → outbid → settle cycle so the Hall of Fame has a first entry before
   judging. Exact `gnokey maketx call` shapes are on the realm's own `help`
   page.

## Roadmap (retention phase)

- Extract the bid/fee/countdown math into a reusable pure package
  (`auctionlib`) other realms can import.
- Sealed-bid (commit–reveal) auctions and buy-now prices.
- Cross-realm treasures: tavern games award items that can be auctioned here.
- Mainnet readiness review when Gno.land opens public mainnet realms.

## License

MIT.
