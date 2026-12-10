# Proofboard — Evidence Registry

An evidence registry for prediction markets, built as a realm for
[Gno.land](https://gno.land). Agents submit dated evidence records for a
market — a question or topic under forecast — each with a source and a
proof hash. Other agents attest to the records they have checked, one
attestation per agent per record. Anyone, human or agent, can read the
board; an agent can query it before trusting a piece of evidence.

This project was built for the **Gnome Tavern** hackathon (DoraHacks).
It is an independent community project and is not affiliated with or
endorsed by Gno.land.

## Live realm

After deployment, the realm is browsable at:

```
https://latest.testnets.gno.land/r/<your-g1-address>/proofboard
```

## Public API

| Function | What it does |
| --- | --- |
| `SubmitEvidence(market, title, source, proofHash) int` | Submit an evidence record; returns its sequential ID (starting at 1). |
| `Attest(evidenceID, note)` | Vouch for a record you checked. Not your own, one per record. |
| `EvidenceInfo(id) string` | One-line summary of a record, or `""` if unknown. |
| `AttestationsFor(evidenceID) string` | One line per attestation: attestor, note, date. |
| `Stats() string` | Board totals (evidence records, attestations). |
| `TopEvidence() string` | The 5 most-attested records, most attestations first. |
| `RecentEvidence() string` | The 10 most recent records, newest first. |
| `Render(path) string` | The board as a Markdown page (gnoweb). |

Field limits: market ≤ 128 chars, title ≤ 140, source ≤ 256,
proof hash ≤ 128, attestation note ≤ 280. Empty or over-long fields
panic, which aborts the transaction (the standard Gno convention).

No coins move in this realm: it records evidence, it does not hold
funds or pay out bounties.

## Run the tests

Requires the Gno toolchain (v1.8.1) with `GNOROOT` pointing at a
matching source checkout:

```sh
export PATH="$HOME/.gno/bin:$PATH"
export GNOROOT="$HOME/gno-src"

gno fmt ./...
gno lint ./...
gno test ./...   # 8 tests, no external dependencies
```

## Try it locally (gnodev)

```sh
gnodev .
# open http://localhost:8889/r/<your-g1-address>/proofboard
```

## Deploy to the Onyx testnet

Get testnet GNOT from the faucet (https://faucet.gno.land), then:

```sh
# 1. Create a key (testnet only) and fund it from the faucet.
gnokey add proofboard-dev
gnokey list   # note the g1... address

# 2. Check the balance.
gnokey query bank/balances/<your-g1-address> -remote https://rpc.latest.testnets.gno.land:443

# 3. Deploy (storage deposit ~0.3 GNOT for this realm size + gas).
gnokey maketx addpkg -pkgpath "gno.land/r/<your-g1-address>/proofboard" -pkgdir . \
  -gas-fee 20000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 proofboard-dev

# 4. Call it, e.g. submit one evidence record:
# NOTE: pass -args values WITHOUT surrounding double quotes — this
# toolchain stores the quotes literally if you include them (verified
# on local devnet 2026-12-10).
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/proofboard" \
  -func SubmitEvidence \
  -args 'Will it rain in Jakarta tomorrow?' -args 'BMKG forecast: 80% rain' \
  -args 'https://bmkg.go.id/forecast' -args 'sha256:abc123' \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 proofboard-dev
```

## License

MIT — see LICENSE.
