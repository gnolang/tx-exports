# 🍺 Tavern Board

A message board with GNOT tips, built on Gno.land — submission for the
**Gnome Tavern Hackathon** (DoraHacks, 23 Nov – 18 Dec 2026).

Anyone can pin a message on the board. Anyone can tip GNOT to a post they
like. The most-tipped posts rise to the top of the leaderboard.

## Live deployment (Onyx testnet)

- **Board:** https://gnoweb.onyx.testnets.gno.land/r/nym-ukkas001/tavern
- **Realm:** `gno.land/r/nym-ukkas001/tavern` · **Package:** `gno.land/p/nym-ukkas001/tavernkit`
- **Chain:** Onyx testnet (`onyx-1`) · **RPC:** https://rpc.onyx.testnets.gno.land:443
- **Deployer (testnet-only key):** `g1p794c82mg83pf52hzjtq8u0zpssqufuq7ekmdq`

> ⏳ **Status: code complete, deploy pending.** Unit tests 21/21 green and the
> local end-to-end test passed (see `docs/TEST-LOG.md`). Testnet deployment
> is waiting on faucet funds — the Onyx faucet requires an hCaptcha solve
> (see `PROGRESS.md` Langkah 5). This README's live link goes live the
> moment the deploy lands.

## Try it

**Read the board — no wallet needed.** Open the live link above in a browser.

**Post a message** (needs `gnokey` + testnet GNOT from https://faucet.gno.land):

```bash
gnokey maketx call -pkgpath "gno.land/r/nym-ukkas001/tavern" -func Post \
  -args "First pint is on the house!" \
  -gas-fee 1000000ugnot -gas-wanted 10000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

**Tip a post** (minimum 1 GNOT — the amount is the coins sent with the call):

```bash
gnokey maketx call -pkgpath "gno.land/r/nym-ukkas001/tavern" -func Tip -args 0 \
  -send 2000000ugnot -gas-fee 1000000ugnot -gas-wanted 10000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

**Read state** (no wallet, no gas):

```bash
gnokey query vm/qeval -data 'gno.land/r/nym-ukkas001/tavern.TopPosts(5)' \
  -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qrender -data 'gno.land/r/nym-ukkas001/tavern:' \
  -remote https://rpc.onyx.testnets.gno.land:443
```

## How it works

```
┌──────────────────────┐      ┌──────────────────────────────┐
│  p/tavernkit         │      │  r/nym-ukkas001/tavern (realm)      │
│  (pure package)      │      │  state: posts, order, tips   │
│  ValidatePost 1–280  │◄─────│  Post(text)      — crossing  │
│  Truncate            │      │  Tip(postID)     — payable   │
│  MinTip = 1 GNOT     │      │  GetPost/ListPosts/TopPosts  │
│  EscapeMD            │      │  Render() — Markdown board   │
└──────────────────────┘      └──────────────────────────────┘
```

- **Post** — 1–280 characters, no control characters (single-line messages).
  Returns the post id.
- **Tip** — payable. The tipped amount is read from the coins sent with the
  call (`origSend`), never from an argument, so it cannot be faked.
  Minimum 1 GNOT; tipping a non-existent post or below the minimum panics.
- **TopPosts(n)** — posts sorted by total tip, ties broken by earlier post.
- **Render()** — the board as Markdown (served free by gnoweb, no frontend
  to build): top 5 + full board; `post/<id>` renders a single post page.

## Security decisions (deliberate)

- **Tips stay in the realm. There is NO withdraw function.** The realm
  owner cannot take tipped funds out unilaterally — this is an anti-rug
  design choice, not a missing feature.
- **Tip amounts come from `origSend`, not arguments.** A caller cannot claim
  to have tipped more than they sent.
- **All user text is validated and Markdown-escaped** before rendering, so a
  post cannot inject links, images, or page chrome into the board.
- **Core logic is split into testable internals** (`postInternal` /
  `tipInternal` return errors) with thin panicking wrappers — 21 unit tests
  cover valid posts, every rejection, leaderboard order, and rendering.

## Run the tests locally

```bash
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"   # gno v1.8.0
cd tavern-board
gno test ./...    # 21/21 PASS (8 tavernkit + 13 realm)
gno lint ./...    # clean
gno fmt -diff     # clean
```

Local end-to-end test (gnodev): `docs/TEST-LOG.md` — 5 live transactions,
state verified via `qeval`, negative test (0.5 GNOT tip rejected on-chain).

## Docs

- `docs/ARCHITECTURE.md` — data flow + design decisions
- `docs/LESSONS.md` — what we learned building on Gno v1.8
- `docs/TEST-LOG.md` — every command + output of the local test
- `demo/demo-script.md` — 2-minute demo video script

## Credits

Built for the Gnome Tavern Hackathon by **ukkas** (`gno.land/r/nym-ukkas001/tavern`).
Gno.land docs: https://docs.gno.land — toolchain `gno` v1.8.0.
