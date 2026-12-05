# 🎟️ TavernPass — event badges on Gno.land

Create an event, share the link, attendees claim exactly one on-chain
attendance badge each from their own wallet. No spreadsheets, no fake
check-ins, no duplicate claims.

Built for the **Gnome Tavern Hackathon** (DoraHacks). Target network:
Gno.land testnet **Onyx** (`onyx-1`).

- Realm: `gno.land/r/g1hlkc3vyxu36ggvxek88zq5jy93savy2warsd27/tavernpass`
- gnoweb: https://onyx.testnets.gno.land/r/g1hlkc3vyxu36ggvxek88zq5jy93savy2warsd27/tavernpass

## How it works

| Function | What it does |
|---|---|
| `CreateEvent(title, capacity, claimCodeHash)` | Register an event, returns its id. `claimCodeHash` = hex sha256 of a secret code shared only with physical attendees; `""` = open event |
| `ClaimBadge(eventID, code)` | Claim your single badge (code checked against the stored hash) |
| `CloseEvent(eventID)` | Organizer stops further claims |
| `HasBadge(eventID, addr)` | Check a badge |
| `Holders(eventID)` | Comma-joined badge holder addresses |
| `BadgeCount(addr)` | Total badges held across events |
| `Render(path)` | gnoweb gallery: `""` lists events, `e/<id>` shows one event + holders |

Safety: claims require a direct wallet call (`IsUserCall`), so nobody can
claim on someone else's behalf through a relay realm. One badge per wallet
per event, capacity enforced, only the organizer can close, and the secret
claim code is never stored on-chain — only its sha256 hash.

## Run locally

```sh
# toolchain: https://docs.gno.land/builders/quickstart/
export PATH="$HOME/.gno/bin:$PATH"
gno test -v .
gnodev .   # local chain + gnoweb at http://localhost:8888
```

## Deploy to Onyx testnet

```sh
gnokey add tavernpass-dev          # testnet-only key
# fund the g1... address at https://faucet.gno.land (Onyx)
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<g1-address>/tavernpass" -pkgdir . \
  -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  tavernpass-dev
```
