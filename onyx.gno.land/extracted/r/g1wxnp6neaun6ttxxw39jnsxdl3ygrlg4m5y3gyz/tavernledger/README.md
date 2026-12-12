# Tavern Ledger

A small Gno.land realm that combines a public guestbook with a GNOT tip jar. Visitors sign the ledger with a short message, and can optionally tip the tavern. The realm renders its own Markdown page, tracks visits, total tips, and the top patron.

Built for the Gnome Tavern hackathon.

## Why it exists

Most testnet demos are throwaway counters. Tavern Ledger is a complete, self-contained social primitive: a public record of who stopped by, what they said, and who supported the house. It exercises real Gno.land building blocks: realm state, caller identity, sent-coin inspection, events, and Markdown rendering.

## Realm API

| Function | Purpose |
|---|---|
| `Enter(cur, name, message)` | Sign the guestbook without a tip |
| `Tip(cur, name, message)` | Sign the guestbook and send GNOT to the realm |
| `Render(path)` | Render the public Tavern Ledger page |
| `GuestCount()` | Total entries |
| `TotalTips()` | Total tips in ugnot |
| `TopPatron()` | Address of the largest tipper |
| `Visits()` | Number of guestbook entries |

## Local development

Requirements: `gno` and `gnokey` from `github.com/gnolang/gno` master.

```bash
gno fmt ./...
gno test ./...
gno run ./...
```

The package path is `gno.land/r/g1wxnp6neaun6ttxxw39jnsxdl3ygrlg4m5y3gyz/tavernledger`.

## Deploy

The realm is designed for the Onyx testnet (`onyx-1`).

```bash
export GNOKEY_HOME="$PWD/.gnokey"
export RPC="https://rpc.onyx.testnets.gno.land:443"

gnokey maketx addpkg tavernledger \
  --pkg-path gno.land/r/g1wxnp6neaun6ttxxw39jnsxdl3ygrlg4m5y3gyz/tavernledger \
  --pkg-dir . \
  --send "" \
  --gas-wanted 20000000 \
  --gas-fee 40000ugnot \
  --chainid onyx-1 \
  --remote "$RPC"
```

Deployment and interaction transactions are linked in `DEPLOYMENT.md` after the live deploy.

## Design

- No external Gno dependencies; only `chain`, `chain/runtime/unsafe`, and the standard library.
- State is bounded in the rendered view: the latest 10 entries are shown, while every entry remains in state.
- Inputs are length-limited and trimmed; empty messages are rejected.
- Only direct user calls can write. A code realm cannot forge a guestbook entry or a tip.
- Tips are recorded from `unsafe.OriginSend()`, the actual coins attached to the transaction.

## Status

- [x] Realm implementation
- [x] Local unit tests
- [ ] Onyx testnet deployment
- [ ] Demo video
- [ ] DoraHacks submission
