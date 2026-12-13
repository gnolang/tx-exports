# MugRound

Split the bill, escrow does the chasing — group bill-splitting with on-chain
escrow, built for the Gnome Tavern hackathon on Gno.land.

**Live realm (Onyx testnet):**
https://onyx.testnets.gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground

## How it works

A host opens a "round" for a shared bill (dinner, trip, team lunch): a total
amount in ugnot and how many people split it. Everyone chips in their share
directly to the realm, where it sits in escrow. The moment the round is fully
funded, the realm pays the host automatically — in the same transaction as the
final contribution. If plans fall through, the host cancels and every
contributor is refunded in full, automatically.

Safety by design:

- Coin-moving entry points only accept direct user calls, so payments can't be
  faked through an intermediate realm.
- Payouts use `BankerTypeRealmSend` — the realm can only spend its own balance.
- Overpayments are capped and refunded immediately; a round can never
  over-collect.
- Equal shares are ceil-divided; the last payer just pays what's left.
- `RoundInfo(id)` / `Stats()` give one-line machine-readable summaries for
  scripts and agents; the gnoweb board renders every round as Markdown.

## Try it (gnokey, Onyx testnet)

```bash
# open a round: 0.3 GNOT total, split by 3
gnokey maketx call -pkgpath "gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground" \
  -func CreateRound -args "Team dinner" -args 300000 -args 3 \
  -gas-fee 1000000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# chip in your share (0.1 GNOT) to round 1
gnokey maketx call -pkgpath "gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground" \
  -func Contribute -args 1 -send 100000ugnot \
  -gas-fee 1000000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# host cancels an open round; everyone is refunded
gnokey maketx call -pkgpath "gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground" \
  -func CancelRound -args 1 \
  -gas-fee 1000000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

## Develop

Single Gno realm package (~300 lines) + unit tests covering settle, overpay
cap/refund, cancel refunds, validation, and Render. Toolchain: Gno v1.8.1.

```bash
gno test -v .
```

## Roadmap

Mainnet deploy, deadlines/auto-cancel, multi-denom + GRC20, small web UI for
non-CLI friends.
