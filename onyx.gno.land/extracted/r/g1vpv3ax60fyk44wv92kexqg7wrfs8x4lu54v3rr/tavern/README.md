# The Tavern

**An on-chain tavern on Gno.land.** Check in under a display name, order
food and drink from a priced menu, tip the keeper, and sign the
guestbook — every visit, order, refund and kind word lives in a single
Gno realm. No server, no database, no admin keys.

Built for the **Gnome Tavern Hackathon** (Gno.land, Dec 2026).

![Demo](demo/demo.gif)

*The demo above is a real terminal session (`demo/demo.sh`) driving the
realm with actual `gnokey` transactions. See `demo/storyboard.md` for a
narrated shot list.*

## Live deployment (Onyx testnet)

- Realm: `gno.land/r/g1vpv3ax60fyk44wv92kexqg7wrfs8x4lu54v3rr/tavern`
- Browse: https://onyx.testnets.gno.land/r/g1vpv3ax60fyk44wv92kexqg7wrfs8x4lu54v3rr/tavern
- Chain: `onyx-1` · RPC: `https://rpc.onyx.testnets.gno.land:443`
- Deploy transaction: *(recorded in `DEPLOYMENT.md` once published)*

## What you can do

| Action | Call | Cost |
|---|---|---|
| Check in (or rename / revisit) | `CheckIn(name)` | free |
| Order food & drink | `Order(itemID)` + send the price | menu price in GNOT |
| Tip the keeper | `LeaveTip()` + send any amount | your choice |
| Sign the guestbook | `SignGuestbook(message)` | free |

The realm renders its own pages (`Render`): the home page with the
menu, sales counts, leaderboards, the "fresh from the kitchen" order
feed and the latest guestbook entries; plus `menu`, `board`,
`guestbook`, and a card for every patron at `patron/<address>`.

### The house special

One menu item is always **25% off**. Which one is a pure function of
chain height (`height / 100 % len(menu)`), so every caller — and the
renderer — agrees on it without any stored state or keeper.

### Honest payments

Ordering is a real payment, verified the careful way:

- Payable functions require a **direct user call**
  (`cur.Previous().IsUserCall()`), so an intermediary realm or a
  `maketx run` script cannot consume the payment envelope first.
- The amount actually sent is read from the origin-send envelope, and
  must cover the effective price.
- **Overpayment is refunded in the same transaction.** Pay 5 GNOT for
  a 0.75 GNOT special ale and exactly 4.25 GNOT comes back; your
  patron card records only what you truly spent.

## Safety & validation

- Display names: 3–20 chars, letters/digits/space/`_`/`-` only.
- Guestbook messages: 1–140 chars, single line; user text is
  markdown-escaped at render time.
- Every validation failure panics *before* any state write.
- The realm has **no owner and no privileged functions** — nobody can
  edit the menu, forge a check-in, or drain the till. (The till and
  tip jar are simply the realm account's balance; this version never
  pays out, it only accepts and refunds change.)

## Layout

```
tavern.gno        realm state, menu, CheckIn / Order / LeaveTip / SignGuestbook
render.gno        Render() pages: home, menu, board, guestbook, patron/<addr>
tavern_test.gno   unit tests (10 tests: flows, refunds, validation, rendering)
demo/             demo.sh walkthrough, asciinema cast, GIF, storyboard
deploy-onyx.sh    one-command testnet deployment
gnomod.toml       module gno.land/r/g1vpv.../tavern
```

The code uses only the core standard library (`chain`, `chain/banker`,
`chain/runtime`, `strconv`, `strings`) — no external packages — so it
builds and tests anywhere the Gno toolchain runs.

## Run the tests

Requires the Gno toolchain (built/tested with **v1.8.1**):

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.1
# or use the prebuilt `gno` binary from the gnolang/gno v1.8.1 release

gno test -v .     # 10 tests, all passing
gno lint .        # clean
```

One testing subtlety worth knowing (documented in the test file): the
`testing` package's context setters act on the calling frame, so the
tests set the origin caller and payment envelope **inline** in each
test body — helpers would silently not apply.

## Try it locally

```sh
# terminal 1 — local chain with the realm loaded
gnodev local        # from this repo's root

# terminal 2 — walk the flow (check-in, orders, tip, guestbook, renders)
export TAVERN_KEY_PASSWORD=<your gnokey password>
bash demo/demo.sh
```

Or poke it by hand:

```sh
RPC=https://rpc.onyx.testnets.gno.land:443   # or http://127.0.0.1:26657 for gnodev
PKG=gno.land/r/g1vpv3ax60fyk44wv92kexqg7wrfs8x4lu54v3rr/tavern

# read the front page (no key needed)
gnokey query vm/qrender -remote $RPC -data "$PKG:"

# check in, order the special, tip, sign
gnokey maketx call -pkgpath $PKG -func CheckIn -args 'YourName' \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
  -chainid onyx-1 -remote $RPC yourkey
gnokey maketx call -pkgpath $PKG -func Order -args 0 -send 750000ugnot \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
  -chainid onyx-1 -remote $RPC yourkey
```

Testnet GNOT is free from the faucet at https://faucet.gno.land
(pick the Onyx network).

## Deploy to Onyx

```sh
bash deploy-onyx.sh   # addpkg + a smoke-test CheckIn, prints the tx hash
```

The realm path is derived from the deployer address; deploying from a
different key means changing the module path in `gnomod.toml` first.

## License

MIT — see `LICENSE`.

## Credits

Designed and built with AI assistance (Muse) under the direction of
the submitter; every line was reviewed and is covered by the test
suite and the recorded demo. All code is original to this hackathon
entry.
