# ShipLog

**Proof of progress, on-chain.** ShipLog is a Gno.land realm where hackathon
teams register a project once and post dated ship updates with proof links
(commits, deployed realms, demo videos). Anyone can endorse an update once.
The realm holds no funds — it is a public, append-only ledger of who shipped
what, when, readable by judges and sponsors on gnoweb without trusting
screenshots or private repo histories.

Built for the Gnome Tavern Hackathon (Gno.land on DoraHacks, submissions close
2026-12-18 01:00 UTC).

## Why

Hackathon judging and builder-retention reviews both ask the same question:
"did this team actually keep shipping?" ShipLog makes that answer a chain
query instead of a slide deck. It is deliberately small, fund-free and
agent-friendly: every action is one crossing function call.

## Functions

| Function | Who | What |
|---|---|---|
| `RegisterProject(name, tagline, repoURL)` | any address, once | create your project entry |
| `PostUpdate(title, summary, proofURL)` | project owner | append a dated ship update with an https proof link |
| `Endorse(updateID)` | anyone except the author, once per update | add an endorsement |
| `Render(path)` | gnoweb | `""` board · `project/<id>` detail · `stats` |
| `ProjectCount()` / `UpdateCount()` | read-only | counters for dashboards and agents |

Guardrails: one project per address, length caps on all text, https-only
links, no self-endorsement, no duplicate endorsements.

## Run locally

Install the Gno toolchain (see https://docs.gno.land/builders/getting-started/),
then from this directory:

```sh
gno test -v .
gnodev .
# open http://localhost:8888 and click into gno.land/r/dev/shiplog
```

## Deploy (Onyx testnet)

Packages on Gno are immutable and live under your address namespace. Get test
GNOT from the faucet (pick Onyx), set the module path to your address, then:

```sh
# 1. after tests pass, point gnomod.toml at your namespace
sed -i 's|gno.land/r/dev/shiplog|gno.land/r/<your-g1-address>/shiplog|' gnomod.toml

# 2. deploy
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/shiplog" \
  -pkgdir . \
  -broadcast \
  -gas-wanted 100000000 \
  -gas-fee 1000000ugnot \
  -max-deposit 20000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key-name>

# 3. browse the live realm
# https://onyx.testnets.gno.land/r/<your-g1-address>/shiplog
```

Then register the project itself on ShipLog and post the deployment as its
first update — the demo is the product.

## Roadmap (retention checkpoints)

- Month 1: mainnet deployment, project categories, agent API examples.
- Month 3: update feeds per project, endorsement-weighted board ranking.
- Month 6: importable package so other realms can log releases in-place.

## License

MIT. No funds are custodied by this realm; endorsements carry no monetary value.
