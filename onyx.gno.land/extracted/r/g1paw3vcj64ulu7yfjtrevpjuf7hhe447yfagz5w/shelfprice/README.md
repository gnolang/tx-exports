# ShelfPrice

A community price-watch board that lives entirely on Gno.land.

Anyone can post a product and the price they saw. Other visitors vote
helpful prices up, so a good deal rises to the top and a stale or wrong
price sinks. The board renders as Markdown on gnoweb — no separate
frontend, no server, no coins held or moved.

Built for the Gnome Tavern hackathon (DoraHacks), deadline
18 Dec 2026 01:00 UTC (09:00 Beijing).

## Why

Price information is scattered and goes stale fast. A small on-chain
board keeps every observation public, timestamped by the chain, and
ranked by the people who checked it — one vote per address, and authors
cannot vote for their own post.

## Functions

- `AddPost(title, price, note)` — publish a price observation, returns id.
  Title 1–60 chars, price a positive whole number, note up to 140 chars.
  Markdown-breaking characters are stripped before storing.
- `Vote(id)` — mark a post helpful. One vote per address.
- `Count()` — number of posts.
- `Render(path)` — the board as Markdown, most-voted first.

## Run locally

```sh
export PATH="$HOME/workspace/tools/gno/bin:$PATH"
export GNOROOT="$HOME/workspace/tools/gno/src"
gno fmt -w .
gno lint .
gno test . -v   # 2 tests pass
```

## Deploy to Onyx testnet

Namespace must be your own address: `gno.land/r/<your-g1-addr>/shelfprice`.
Update `gnomod.toml` module path to match before deploying.

```sh
gnokey add shelfprice-dev        # testnet-only key; keep the mnemonic safe
gnokey list                      # note the g1... address
# Fund it: https://faucet.gno.land -> Onyx (onyx-1), paste the address
gnokey query bank/balances/<g1-addr> -remote https://rpc.onyx.testnets.gno.land:443
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<g1-addr>/shelfprice" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  shelfprice-dev
# Live at: https://onyx.testnets.gno.land/r/<g1-addr>/shelfprice
```

Seed it after deploy so judges see a working board:

```sh
gnokey maketx call -pkgpath "gno.land/r/<g1-addr>/shelfprice" \
  -func AddPost -args "USB-C cable 1m" -args 29 -args "seen in store" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  shelfprice-dev
```

## Safety

No coin custody, no transfers, no admin keys. Input length limits and
Markdown sanitising on every stored field. Caller identity comes from
`cur.Previous().Address()` after an `IsCurrent()` check.
