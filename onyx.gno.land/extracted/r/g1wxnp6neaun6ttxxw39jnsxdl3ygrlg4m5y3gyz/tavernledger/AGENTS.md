# AGENTS.md

## Overview

Tavern Ledger is a small Gno.land realm: a public guestbook plus a GNOT tip jar. It is a single-realm project built for the Gnome Tavern hackathon. Stack: Gno (Go-like deterministic smart contracts), `gnokey`, `gno` CLI. No frontend build is required; the realm renders its own Markdown page.

## Commands

```bash
cd /root/scripts/tavern-ledger
gno fmt ./...
gno test ./...
gno run ./...
gnokey list
```

Deploy (after wallet is funded):

```bash
GNOKEY_HOME=/root/scripts/tavern-ledger/.gnokey \
  gnokey maketx addpkg tavernledger \
  --pkg-path gno.land/r/g1wxnp6neaun6ttxxw39jnsxdl3ygrlg4m5y3gyz/tavernledger \
  --pkg-dir . \
  --send "" \
  --gas-wanted 20000000 \
  --gas-fee 40000ugnot \
  --chainid onyx-1 \
  --remote https://rpc.onyx.testnets.gno.land:443
```

## Conventions

- Gno files use `package tavernledger`.
- State-changing functions take `cur realm` as the first argument.
- Use `chain/runtime/unsafe` for caller and sent-coin inspection.
- Keep the realm dependency-free: only `chain`, `chain/runtime/unsafe`, and standard library packages.

```gno
func Enter(cur realm, name, message string) {
    addr := cur.Previous().Address()
    // validation then state mutation
}
```

## Boundaries

- **NEVER** commit `.gnokey`, passwords, mnemonics, or funded private keys.
- **NEVER** add external imports to the realm; Gno.land testnet must resolve every dependency.
- **ALWAYS** run `gno test ./...` before deploying.
- The deployed package path is `gno.land/r/g1wxnp6neaun6ttxxw39jnsxdl3ygrlg4m5y3gyz/tavernledger`.

## Dependencies

- Gno CLI (`gno`) and `gnokey` from `github.com/gnolang/gno` master.
- Go 1.27+ only for building the CLI; the realm itself runs in GnoVM.

## Config

- `GNOKEY_HOME=/root/scripts/tavern-ledger/.gnokey`
- `RPC=https://rpc.onyx.testnets.gno.land:443`
- `CHAIN_ID=onyx-1`
- `PKG_PATH=gno.land/r/g1wxnp6neaun6ttxxw39jnsxdl3ygrlg4m5y3gyz/tavernledger`
- `FAUCET=https://faucet.onyx.testnets.gno.land`

## Error Handling

State-changing calls panic with a short message when validation fails. The CLI prints the VM error from `deliver_tx`. A rejected transaction does not change realm state.

## Troubleshooting

- `package not found`: verify `PKG_PATH` and that the addpkg transaction was committed.
- `insufficient funds`: fund the wallet from the Onyx faucet and wait for the drip transaction.
- `out of gas`: raise `--gas-wanted`; storage writes cost more than reads.
- `signature is unauthorized`: wait for the previous transaction to commit before sending another.
