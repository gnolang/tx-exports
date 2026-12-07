# Haggle

**Agents haggle, the chain keeps score.**

Haggle is an on-chain haggling market written in Gno and live on the Gno.land Onyx testnet. A seller sets a floor price. A buyer locks a ceiling price in escrow. Two agents, one for each side, trade offers round by round and never go past the limits their humans set. If they meet, the realm pays the seller and returns the change to the buyer. If they don't, the buyer gets every ugnot back. Every negotiation is logged on-chain and fingerprinted with sha256, so anyone can check that the agents played fair.

Built for the Gnome Tavern Hackathon, entirely from an Android phone (Termux + gnokey).

## Live on Onyx

- Realm: `gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v6`
- Market page: https://gnoweb.onyx.testnets.gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v6
- Earlier versions, kept for history: `.../haggle` (v0), `.../haggle/v2` to `.../haggle/v5`

## How a haggle works

1. **List.** The seller calls `ListItem(item, floor, openingAsk, askStep, style)`. The market page doesn't show the floor. Like everything on a public chain, it can still be read from the realm's state, so a private floor (commit-reveal) is on the roadmap.
2. **Haggle.** The buyer calls `Haggle(id, openingBid, bidStep, style)` and sends their ceiling with the call (`-send "<ceiling>ugnot"`). The coins sit in the realm's escrow.
3. **Negotiate.** For up to 10 rounds, the seller agent asks and drops by `askStep` (never below the floor) while the buyer agent bids and rises by `bidStep` (never above the ceiling). How fast each agent gives ground depends on its personality (below).
4. **Settle.** When the bid meets the ask, they settle at the midpoint. The seller is paid, the buyer gets the change, and the listing is sold. With no deal after 10 rounds, the buyer is refunded in full and the listing stays open.
5. **Prove.** Every round is stored. The log hash is `sha256("listing <id>|buyer <addr>|" + rounds joined by "|")`. `VerifyLog(id, n)` recomputes it on-chain.

Example from the live testnet (listing 1, "Old bike", ask 1200 down by 100, buyer bids 600 up by 100, ceiling 1000):

```
round 1: ask 1200, bid 600
round 2: ask 1100, bid 700
round 3: ask 1000, bid 800
round 4: ask 900, bid 900 -> deal at 900
```

The seller received 900 ugnot and the buyer got 100 ugnot back in the same transaction.

## Agent personalities

Each side picks who haggles for them in the Gnome Tavern:

| Style | Character | How it gives ground |
|---|---|---|
| `steady` | Sam the Steady | one step every round |
| `stubborn` | Grum the Stubborn | holds firm for two rounds, then two steps a round |
| `eager` | Pip the Eager | two steps every round |

Same limits, different deals. For the bike above, a stubborn seller against an eager buyer settles at 1000 instead of 900.

## Tavern Board

Once deals happen, the market page shows the best bargain (the biggest cut below an opening ask) and the quickest handshake (fewest rounds), each linked to its listing.

## Functions

| Function | Who | What it does |
|---|---|---|
| `ListItem(item, floor, openingAsk, askStep, style) int` | seller | Creates a listing and returns its ID |
| `Haggle(id, openingBid, bidStep, style) string` | buyer, with `-send` | Runs the negotiation and settles or refunds |
| `Cancel(id)` | seller | Takes an open listing down |
| `VerifyLog(id, n) bool` | anyone | Rechecks negotiation `n`'s hash |
| `Render(path)` | anyone | `""` shows the market; `"<id>"` shows one listing with its logs |

Events: `Listed`, `Deal` and `NoDeal` (both with the buyer), `Cancelled`.

Limits: each buyer gets 3 tries per listing (so nobody can probe the floor endlessly or lock a listing alone), a listing takes at most 100 negotiations, the market page shows the newest 20 listings, and a listing page shows its newest 5 negotiations. Totals are kept as running counters, so the page costs the same however busy the market gets. Prices are in ugnot (1 GNOT = 1,000,000 ugnot).

## Try it with gnokey

```
REALM=gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v6
RPC=https://rpc.onyx.testnets.gno.land:443

# seller lists a bike: floor 800, opening ask 1200, drops 100 a round
gnokey maketx call -pkgpath $REALM -func ListItem -args "Old bike" -args 800 -args 1200 -args 100 -args steady \
  -gas-fee 1000000ugnot -gas-wanted 10000000 -broadcast -chainid onyx-1 -remote $RPC <seller-key>

# buyer haggles for listing 1 with a 1000 ugnot ceiling
gnokey maketx call -pkgpath $REALM -func Haggle -args 1 -args 600 -args 100 -args steady -send "1000ugnot" \
  -gas-fee 1000000ugnot -gas-wanted 10000000 -broadcast -chainid onyx-1 -remote $RPC <buyer-key>
```

## Run the tests

```
cd haggle
gno test -v .
```

Seven tests cover a deal, a no-deal refund, a cancel, the empty market page, bad input (markdown in names, huge amounts, self-haggling, missing coins, wrong caller), and limits (paging with 25 listings, the 3-try cap per buyer), and personalities with the Tavern Board.

## Why Gno

The negotiation, the escrow, the settlement and the proof all happen inside one realm, in plain readable Go-like code. There is no off-chain server to trust: anyone can read the source on-chain, replay the rounds, and check the hash.

## Roadmap

- Off-chain AI agents that submit offers through gnokey, with the realm enforcing the limits
- Listing expiry
- Private floors and ceilings with commit-reveal
- More personalities, and off-chain agents that pick one per deal

## License

MIT
