# Haggle

![Haggle logo](.github/haggle-logo-512.png)

**Tavern agents haggle for you. The chain holds the coins and keeps score.**

Haggle is an on-chain haggling market written in Gno. A seller lists an item with a floor price. A buyer locks a ceiling price in escrow. Two agents, one for each side, trade offers round by round and never go past the limits their humans set. If they meet, the realm pays the seller and returns the change to the buyer in the same transaction. If they don't, the buyer gets every ugnot back. Every negotiation is logged on-chain, fingerprinted with sha256, and can be replayed by anyone with `VerifyLog`.

Built for the Gnome Tavern Hackathon, entirely from an Android phone (Termux + gnokey).

## Live

- Testnet (Onyx), v7: TESTNET_V7_URL
- Mainnet (gnoland-1): MAINNET_URL
- Realm path on Onyx: `gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v7`
- Earlier versions, kept for history: `.../haggle` (v0) and `.../haggle/v2` to `.../haggle/v6`

## Try it on gnoweb in 3 steps

1. **Get a key and some GNOT.** Make a key with gnokey (`gnokey add mykey`). On the Onyx testnet, GNOT is free at https://faucet.gno.land.
2. **Pick a side.** To sell, tap **list an item** on the market page: it opens `ListItem` with an example already filled in. To buy, open an open listing and tap one of the **Haggle with ...** links: each opens `Haggle` with a starting bid, a step, the agent you picked, and your ceiling in the send field. Change any value you like.
3. **Run it and watch.** Copy the ready-made gnokey command from that page and run it. The whole negotiation runs inside that one transaction. The listing page then shows each round in a table, the price, your change, and the log hash.

Prefer the command line? See "Try it with gnokey" below.

## How a haggle works

1. **List.** The seller calls `ListItem(item, floor, openingAsk, askStep, style)`. The page never prints the floor, but like everything on a public chain it can be read from the realm's state (see Honest limits).
2. **Haggle.** The buyer calls `Haggle(id, openingBid, bidStep, style)` and sends their ceiling with the call (`-send "<ceiling>ugnot"`). The coins wait in the realm's escrow.
3. **Negotiate.** Round 1 is the opening ask and bid. In each later round both agents move at once: the seller agent lowers its ask (never below the floor) and the buyer agent raises its bid (never above the ceiling). How far each moves depends on its personality.
4. **Settle.** When the bid meets the ask they settle at the midpoint, capped at the opening ask so a buyer never pays more than the sticker price. The seller is paid, the buyer gets the change, the listing is sold. With no deal after 10 rounds the buyer is refunded in full and the listing stays open.
5. **Prove.** Every round is stored. The log hash is `sha256("listing <id>|buyer <addr>|" + rounds joined by "|")`. `VerifyLog(id, n)` replays negotiation `n` from its stored inputs (limits, steps, personalities) and checks that it gives exactly the same rounds, price and hash.

## The agents

Each side picks who haggles for it. Every strategy is deterministic and moves at most three steps a round.

| Style | Agent | How it gives ground |
|---|---|---|
| `steady` | Sam the Steady | one step every round |
| `stubborn` | Grum the Stubborn | holds firm in rounds 2 and 3, then two steps a round |
| `eager` | Pip the Eager | two steps every round |
| `mirror` | Mo the Mirror (new in v7) | tit-for-tat: one step in round 2, then moves exactly as far as the other side moved last round, up to two of its own steps. If you stall, Mo stalls. |
| `closer` | Cleo the Closer (new in v7) | holds firm through round 6, then rushes three steps a round before time runs out |

Same limits, different deals. Bike listed at 1200 (step 100, floor 800), buyer from 600 (step 100, ceiling 1000):

| Seller agent | Buyer agent | Result |
|---|---|---|
| Sam | Sam | deal at 900 in round 4 |
| Grum | Pip | deal at 1000 in round 4 |
| Pip | Sam | deal at 800 in round 3 |
| Grum | Mo | deal at 850 in round 5 (Mo waits while Grum holds, then answers Grum's 200 drop) |
| Cleo | Sam | deal at 950 in round 7 |
| Cleo | Mo | deal at 850 in round 8 |

## The market page

- **Home:** what Haggle is, how to try it in 3 steps, the agents with their deal counts as seller and as buyer, the Tavern Board (listings, negotiations, deals, volume, best bargain, quickest handshake, biggest deal), the newest 20 listings, and the 5 most recent deals.
- **Listing (`:<id>`):** details, one-tap **Haggle with ...** links for each agent, a cancel link for the seller, and each negotiation as a round-by-round table with result and log hash.
- **Older listings (`:page/<n>`):** 20 per page.

Action links use gnoweb's `$help` call page (`<realm>$help&func=Haggle&id=1&...&.send=1200ugnot`), which fills in the arguments and gives a ready-to-copy gnokey command. Opening a link does nothing on-chain; only running the command does.

## Functions

| Function | Who | What it does |
|---|---|---|
| `ListItem(item, floor, openingAsk, askStep, style) int` | seller | Creates a listing and returns its ID |
| `Haggle(id, openingBid, bidStep, style) string` | buyer, with `-send` | Runs the negotiation, then settles or refunds |
| `Cancel(id)` | seller | Takes an open listing down (no coins are held for an open listing) |
| `VerifyLog(id, n) bool` | anyone (read-only) | Replays negotiation `n` and checks rounds, price and hash |
| `Render(path)` | anyone | `""` home, `"<id>"` listing, `"page/<n>"` older listings |

Events: `Listed` (with style), `Deal` and `NoDeal` (with buyer and log hash), `Cancelled`.

Safety checks: item names are 1-80 plain characters (no markdown), every amount is capped at 1 billion GNOT so round math cannot overflow, only ugnot is accepted (any other coin aborts the call), you can't haggle with yourself, `Haggle` must be called directly from a wallet (not from another realm), each buyer gets 3 tries per listing, and a listing takes at most 100 negotiations. Pages show a bounded amount (20 listings, 5 negotiations, 5 recent deals) and totals are running counters, so a page costs the same however busy the market gets. Prices are in ugnot (1 GNOT = 1,000,000 ugnot).

## Try it with gnokey

```
REALM=gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v7
RPC=https://rpc.onyx.testnets.gno.land:443

# seller lists a bike: floor 800, opening ask 1200, Sam the Steady drops 100 a round
gnokey maketx call -pkgpath $REALM -func ListItem -args "Old bike" -args 800 -args 1200 -args 100 -args steady \
  -gas-fee 1000000ugnot -gas-wanted 10000000 -broadcast -chainid onyx-1 -remote $RPC <seller-key>

# buyer sends Sam for listing 1 with a 1000 ugnot ceiling -> deal at 900, 100 change
gnokey maketx call -pkgpath $REALM -func Haggle -args 1 -args 600 -args 100 -args steady -send "1000ugnot" \
  -gas-fee 1000000ugnot -gas-wanted 15000000 -broadcast -chainid onyx-1 -remote $RPC <buyer-key>

# anyone replays and checks the log
gnokey query vm/qeval -data "$REALM.VerifyLog(1,1)" -remote $RPC
```

## Run the tests

```
cd haggle
gno test -v .
gno lint .
```

13 tests: a deal (seller paid, buyer change, balances checked), a no-deal full refund, cancel (and who may cancel), the empty home page and not-found pages, bad input (markdown names, empty and long names, zero and huge amounts, wrong coins, two coins, self-haggling, unknown styles, bid above ceiling), paging and the 3-try cap, the 100-negotiation cap, all five personalities in nine pairings (limits never crossed, offers never move backwards, every log verifies), the price cap at the opening ask, the Tavern Board and recent deals, the action links (and that the floor is never printed), `VerifyLog` catching a changed price, round or hash, and a fixed hash that matches the live testnet demo.

## Honest limits

- The floor is hidden on the page but readable from the realm state, like all on-chain data. Private floors (commit-reveal) are on the roadmap.
- A buyer can learn about the floor from refunded no-deals; the 3-try cap per buyer per listing limits this.
- Agents are simple deterministic strategies inside the realm, not AI models. That keeps every deal replayable and the gas bounded.
- Listings don't expire; the seller cancels.
- Action links fill in gnoweb's `$help` page and hand you a gnokey command; gnoweb itself doesn't sign, so you still run the command (or use any wallet that can call a realm function).

## Why Gno

The negotiation, the escrow, the settlement and the proof all happen inside one realm, in plain readable Go-like code. There is no off-chain server to trust: anyone can read the source on-chain, replay the rounds, and check the hash.

## Roadmap

- Off-chain AI agents that submit offers through gnokey, with the realm enforcing the limits
- Private floors and ceilings with commit-reveal
- Listing expiry

## License

MIT
