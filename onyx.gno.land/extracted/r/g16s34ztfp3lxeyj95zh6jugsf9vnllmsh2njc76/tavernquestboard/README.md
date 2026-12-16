# Tavern Quest Board

**An on-chain bounty board with escrowed rewards, built as a single Gno realm.**

Pin a quest to the board, escrow the bounty in GNOT, and let a hunter earn it.
Every coin is locked inside the realm until the quest settles — paid to the
hunter on proof, or refunded to the poster on expiry. No admin, no fee, no
hostage purse.

Built for the Gnome Tavern Hackathon (Gno.land × DoraHacks).

**Live on the Onyx testnet:**
https://onyx.testnets.gno.land/r/g16s34ztfp3lxeyj95zh6jugsf9vnllmsh2njc76/tavernquestboard

## The problem

Bounties and micro-tasks run on trust: a poster promises payment, a hunter does
the work, and then someone has to go first. Pay upfront and the work may never
arrive; work first and the poster may never pay. Existing bounty boards solve
this with a trusted intermediary holding the money — which reintroduces the
custody and fees the chain was supposed to remove.

Tavern Quest Board removes the intermediary. The bounty is escrowed in the
realm the moment a quest is posted, and the release rules are code, not
promises. Both sides can verify the purse is real before anyone lifts a finger,
and neither side can hold it hostage:

- **Poster goes silent after proof?** The hunter is paid automatically once the
  review window ends.
- **Hunter never delivers?** The bounty refunds to the poster after the deadline.
- **Poster wants out after a claim?** Not possible — once claimed, the escrow is
  committed until the deadline rules settle it.

## How it works

### Lifecycle

```
                 AcceptQuest            SubmitProof
  PostQuest ──►  OPEN  ──────────► CLAIMED ──────────► SUBMITTED
  (escrow)        │                   │  ▲                  │  │
                  │ CancelQuest       │  │ RejectProof      │  │ ReleaseQuest (poster)
                  │ RefundExpired     │  └──────────────────┘  │ ReleaseExpired (anyone,
                  ▼                   │ AbandonQuest           ▼  review window over)
               REFUNDED               └──► back to OPEN      PAID
                                      RefundExpired ──► REFUNDED
```

### Functions

| Function | Who | What |
| --- | --- | --- |
| `PostQuest(title, description, durationSeconds)` | anyone, with `-send <amount>ugnot` | Pins a quest and escrows the bounty. Returns the quest ID. Duration: 60s–90 days. |
| `AcceptQuest(id)` | any hunter (not the poster) | Claims an open quest. |
| `AbandonQuest(id)` | the claiming hunter | Returns the quest to the board. |
| `SubmitProof(id, proof)` | the claiming hunter | Records proof (link/text) before the deadline; starts the review window. |
| `ReleaseQuest(id)` | the poster | Pays the full bounty to the hunter. |
| `RejectProof(id, reason)` | the poster | Sends the quest back to the hunter with a reason; they may resubmit. |
| `CancelQuest(id)` | the poster | Refunds an **unclaimed** quest in full. |
| `RefundExpired(id)` | anyone | After the deadline with no proof awaiting review: refunds the poster. |
| `ReleaseExpired(id)` | anyone | After the review window with proof submitted and a silent poster: pays the hunter. |
| `QuestCount()`, `EscrowHeld()`, `RealmBalance()`, `Stats()`, `QuestInfo(id)` | anyone | Read-only views. |
| `Render(path)` | gnoweb | `""` = the board, `quest/<id>` = one quest, `hall` = hunter leaderboard, `help` = how it works. |

The **review window** — how long a poster may stay silent after proof arrives —
is a quarter of the quest duration, clamped to [60 seconds, 3 days]. Short
quests settle quickly; long quests give posters real review time.

### Safety properties

- **Caller identity** always comes from `cur.Previous()`, never from a parameter.
- **Payment envelope:** `PostQuest` requires a direct user call
  (`cur.Previous().IsUserCall()`) plus exactly one coin of `ugnot` in
  `unsafe.OriginSend()` — the only shape where the chain guarantees the sent
  coins landed at this realm. Non-payable functions reject attached coins, so
  nothing can get stuck outside escrow accounting.
- **Payouts** use a `BankerTypeRealmSend` banker, which can only spend this
  realm's own balance — the escrow purse and nothing else.
- **Accounting invariant:** `totalEscrowed == totalPaid + totalRefunded +
  EscrowHeld()` at all times, and the realm balance covers `EscrowHeld()`.
  State is updated before each transfer; a failed transfer aborts the whole
  transaction.
- **Input hygiene:** title/description/proof are length-capped, must be valid
  UTF-8, and may not contain control characters. User text is Markdown-escaped
  in `Render()`, so a quest title cannot inject links or break the board page.
- **No admin, no fee, no upgrade key.** The hunter receives the full bounty.
- Every transition emits a chain event (`QuestPosted`, `QuestAccepted`,
  `ProofSubmitted`, `ProofRejected`, `QuestPaid`, `QuestRefunded`, …).

## Run it locally

Requirements: the Gno toolchain (`gno`, `gnokey`, `gnodev`), v1.8.x.

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$HOME/.gno/bin:$PATH"
```

> Note: the `gno` binary needs the stdlib sources at `$GNOROOT/gnovm/stdlibs`.
> If `gno test` complains about a missing stdlib path, point `GNOROOT` at a
> checkout of the matching gnolang/gno tag:
> `export GNOROOT=/path/to/gno-checkout`.

```sh
# Format, lint, test (10 tests: full lifecycle, cancel, both expiry paths,
# reject/resubmit, abandon/reclaim, caller guards, accounting invariant,
# render + Markdown escaping)
gno fmt -w ./...
gno lint ./...
gno test -v .

# Local chain with hot reload + gnoweb UI (accounts are pre-funded)
gnodev .
# open http://localhost:8888 — the board renders via Render(),
# and the Actions tab gives you a form for every function above.
```

## Deploy to the Onyx testnet

The module path in `gnomod.toml` points at the author's address-based
namespace. To deploy your own copy, set it to your own address-based
namespace — every account gets one, nothing to register:

```sh
# 1. Create a testnet key (back up the mnemonic; testnet only)
gnokey add tavern
gnokey list   # note your g1... address

# 2. Fund it from the faucet: https://faucet.gno.land (pick Onyx)
gnokey query bank/balances/<your-g1-addr> -remote https://rpc.onyx.testnets.gno.land:443

# 3. Point the module at your namespace
#    edit gnomod.toml:  module = "gno.land/r/<your-g1-addr>/tavernquestboard"

# 4. Deploy
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-addr>/tavernquestboard" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  tavern

# 5. Your board is live at:
#    https://onyx.testnets.gno.land/r/<your-g1-addr>/tavernquestboard
```

Storage deposit note: deploying locks ~100 ugnot per byte of code/state. This
realm is ~23 KB of source, so expect a deposit on the order of 2–3 GNOT of
testnet funds on top of gas — request enough from the faucet (it is
rate-limited per address; wait out the cooldown if needed).

## Demo walkthrough (2 minutes)

Using two keys (`poster`, `hunter`) against the deployed realm — or click the
same flow in gnoweb's Actions tab with a wallet:

```sh
PKG="gno.land/r/<your-g1-addr>/tavernquestboard"
RPC="https://rpc.onyx.testnets.gno.land:443"

# 1. Poster pins a 1 GNOT quest with a 10-minute deadline (escrowed instantly)
gnokey maketx call -pkgpath "$PKG" -func PostQuest \
  -args "Write the tavern menu" -args "One page, readable, funny." -args 600 \
  -send 1000000ugnot -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote "$RPC" poster
# -> (1 uint64)   quest #1 is on the board; refresh the realm page to see it

# 2. Hunter claims it
gnokey maketx call -pkgpath "$PKG" -func AcceptQuest -args 1 \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" hunter

# 3. Hunter submits proof
gnokey maketx call -pkgpath "$PKG" -func SubmitProof \
  -args 1 -args "https://example.com/menu.pdf" \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" hunter

# 4. Poster releases the bounty — hunter receives the full 1 GNOT
gnokey maketx call -pkgpath "$PKG" -func ReleaseQuest -args 1 \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" poster

# 5. The safety net, in miniature: post a 60-second quest nobody claims,
#    wait a minute, then anyone settles the auto-refund.
gnokey maketx call -pkgpath "$PKG" -func PostQuest \
  -args "Nobody came" -args "Watch the escrow refund itself." -args 60 \
  -send 100000ugnot -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote "$RPC" poster
# ... 60 seconds later, from any key:
gnokey maketx call -pkgpath "$PKG" -func RefundExpired -args 2 \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" hunter
```

Finish on the `hall` page: the hunter is ranked with quests completed and GNOT
earned, straight from realm state.

## Project layout

```
questboard.gno       the realm (state machine, escrow, Render)
questboard_test.gno  10 tests covering lifecycle, expiry, guards, accounting
gnomod.toml          module path (set to your namespace before deploying)
README.md            this file
```

## Design notes & honest limits

- **Proof is public and permanent.** Hunters should link to work, not paste
  secrets. Judging proof quality is the poster's job — the realm enforces the
  money rules, not taste.
- **One hunter per quest.** First claim wins; abandoning re-opens the quest.
  Multi-hunter or split bounties are a natural v2.
- **Native coin only** (`ugnot`). GRC20 bounties would slot into the same
  state machine.
- **Board size:** quests are stored in a slice and rendered in full. That is
  deliberate for a readable, dependency-free realm; a production board with
  thousands of quests would move to an AVL tree with paged rendering.
- **Review window trade-off:** a poster who rejects in bad faith can delay,
  but cannot steal — after the deadline with no accepted proof the bounty
  refunds, and after submitted proof plus silence the hunter is paid. The
  worst case for either side is waiting, never losing the purse to the other.
