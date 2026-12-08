# SplitTab — Split Bills On-Chain

A Gno.land realm that splits a bill between friends, trustlessly.
Built for the **Gnome Tavern Hackathon** (DoraHacks, Dec 2026).

Live realm: `gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1` (Gno.land testnet, Onyx)

## How it works

1. **Host creates a tab** — title, list of participants (host included),
   total in `ugnot`, deadline in days (1–30).
2. **Everyone pays their share** — the total is split equally; the rounding
   remainder is added to the host's share.
3. **Host claims the pot** — once everyone paid, or after the deadline
   (partial claim: only what was collected).
4. **Host cancels** — before claiming, anyone who already paid is refunded
   in full.

## Rules enforced on-chain

- Only the host can claim or cancel; only participants can pay.
- Each participant pays exactly once, exactly their share, in `ugnot`.
- `Pay` accepts direct user calls only (`maketx call`), so a third-party
  contract cannot fake a payment envelope.
- Titles are sanitized before rendering.

## Example

```sh
# Host creates a 100ugnot tab for host + Alice + Bob, 7 day deadline.
# Share is 33ugnot each; the host pays 34ugnot (share + 1ugnot remainder).
gnokey maketx call --pkgpath "gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1" \
  --func "CreateTab" --args '"Dinner at the Tavern"' \
  --args '"g1...host,g1...alice,g1...bob"' --args 100 --args 7 \
  --gas-fee 1000000ugnot --gas-wanted 2000000 --send "" \
  --remote "https://rpc.testnet.gno.land:443" --chain-id "onyx-1" --broadcast

# Alice pays her share.
gnokey maketx call --pkgpath "gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1" \
  --func "Pay" --args 1 --send 33ugnot \
  --gas-fee 1000000ugnot --gas-wanted 2000000 \
  --remote "https://rpc.testnet.gno.land:443" --chain-id "onyx-1" --broadcast

# Host claims the pot once everyone paid (or after the deadline).
gnokey maketx call --pkgpath "gno.land/r/g10qs23k544wp0x65gmn6w6z8cxv8cy9a5frqvyr/splittab/v1" \
  --func "Claim" --args 1 \
  --gas-fee 1000000ugnot --gas-wanted 2000000 \
  --remote "https://rpc.testnet.gno.land:443" --chain-id "onyx-1" --broadcast
```

## Development

Requires [Gno](https://github.com/gnolang/gno) v1.8.0 (`gno` binary).

```sh
# Run the tests (9 tests: split rounding, validation, pay/claim/cancel, render)
gno test ./...
```

## License

MIT
