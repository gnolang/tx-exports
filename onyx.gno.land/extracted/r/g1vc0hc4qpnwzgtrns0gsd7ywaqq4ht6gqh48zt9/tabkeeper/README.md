# TabKeeper — split the tavern bill, on-chain

Built for the **Gnome Tavern Hackathon** (Gno.land x DoraHacks, submissions close 18 Dec 2026 01:00 UTC).

## Problem

Splitting a group bill still runs on trust: one person pays, then chases everyone for their share. TabKeeper moves that chase into a Gno realm. The host opens a tab, each guest pays one equal share, and the realm — not a person — holds the coins until the tab is full.

## How it works

1. `OpenTab(title, totalUgnot, shares)` — host opens a tab. The total must divide evenly into shares, so every guest pays the same amount.
2. `PayShare(id)` — a guest sends exactly one share in `ugnot`. Wrong amount, wrong denom, or a second payment from the same address is rejected. Coins sit in the realm as escrow.
3. When the last share lands, the full total is paid to the host in the same transaction. No partial payout, ever.
4. `CancelTab(id)` — the host can cancel an unfilled tab; every payer is refunded their exact share.

`Render` lists all tabs as markdown on gnoweb: title, host, total, share size, paid count, and status (open / settled / cancelled).

Safety rules enforced in code: user-call only (no intermediate realm can consume the payment envelope), exact-share payment checked against `OriginSend`, one share per address, host-only cancel, settled or cancelled tabs reject further payments.

## Live deployment

- Realm: `gno.land/r/g1s6nwc6tra25h0r3gd75gxs9d8l096cchl8z4ga/tabkeeper`
- Network: Onyx testnet (`onyx-1`), RPC `https://rpc.onyx.testnets.gno.land:443`
- gnoweb: https://onyx.testnets.gno.land/r/g1s6nwc6tra25h0r3gd75gxs9d8l096cchl8z4ga/tabkeeper
- Status: deploy pending faucet funding of the deployer address above (faucet.gno.land requires a human captcha). Code is tested and lint-clean; deploy is one `addpkg` transaction, commands below.

## Test

```
gno test -v .
gno lint .
```

4 tests, all passing: open-and-settle with real coin movement, cancel-and-refund, share math, render output.

## Deploy (Onyx)

```
gnokey add tabkeeper            # fresh testnet-only key
# fund the printed g1... address at https://faucet.gno.land (Onyx)
gnokey maketx addpkg \
  -pkgpath gno.land/r/<your-g1-address>/tabkeeper \
  -pkgdir . \
  -gas-fee 2000000ugnot -gas-wanted 50000000 \
  -broadcast -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  tabkeeper
```

## Use it

```
# host opens a 3 GNOT tab split 3 ways
gnokey maketx call -pkgpath gno.land/r/g1s6nwc6tra25h0r3gd75gxs9d8l096cchl8z4ga/tabkeeper \
  -func OpenTab -args "Friday round" -args 3000000 -args 3 \
  -gas-fee 100000ugnot -gas-wanted 5000000 -broadcast \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <host-key>

# each guest pays one 1 GNOT share
gnokey maketx call -pkgpath gno.land/r/g1s6nwc6tra25h0r3gd75gxs9d8l096cchl8z4ga/tabkeeper \
  -func PayShare -args 0 -send 1000000ugnot \
  -gas-fee 100000ugnot -gas-wanted 5000000 -broadcast \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <guest-key>
```

## Roadmap

Uneven shares (per-guest amounts), tab expiry with auto-refund, GRC20 support, and a small gnoweb-friendly table view per tab.

MIT licensed.
