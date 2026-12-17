# Pixel Tavern Heroes

A tiny pixel-adventure game that lives **entirely on-chain** as a single
[Gno.land](https://gno.land) realm. No frontend, no server, no database —
the smart contract *is* the web page, rendered as Markdown by gnoweb.

Built for the **Gnome Tavern Hackathon** on DoraHacks.

- Testnet (Onyx) deployment: `https://onyx.testnets.gno.land/r/g16tjcvh0qp2zwfgldkmuan6ls9fhd6xlv2363pq/pixeltavern` *(pending faucet funding — see Status)*
- Mainnet deployment link: _to be added before the deadline_
- Mainnet realm or package path: `gno.land/r/g16tjcvh0qp2zwfgldkmuan6ls9fhd6xlv2363pq/pixeltavern`

## How to play

1. Open the realm on gnoweb and go to the **Actions** tab.
2. Call `RegisterHero` with your hero name. One hero per wallet address.
3. Call `DailyQuest` once a day (UTC). You roll a d20 (plus a level
   bonus) against a monster, from a humble Slime to the Pixel Dragon.
4. Win XP and gold, keep your daily streak alive for bonus rewards,
   level up, and climb the leaderboard on the realm's home page.

Every roll is derived from the block height, your address and the UTC
day number, so anyone can recompute and verify it on-chain. There is no
hidden randomness and no admin key: the realm has no owner functions.

## Realm API

| Function | Type | Description |
|---|---|---|
| `RegisterHero(cur realm, name string) string` | call | Create your hero (name is sanitized, 1–24 chars) |
| `DailyQuest(cur realm) string` | call | Fight today's monster; once per UTC day |
| `HeroOf(addr string) string` | view | One hero's stats as a line |
| `Stats() (int, int)` | view | `(heroes, quests fought)` |
| `Render(path string) string` | view | `""` = leaderboard + how to play; `"hero/<g1>"` = character sheet |

Game design notes:

- **Levels:** level *n* needs `50·n·(n−1)/2` XP, so early levels come
  fast and later ones stretch out. Every 2 levels add +1 to your roll.
- **Streaks:** consecutive quest days add +1 XP/gold each, capped at +10.
- **Losing still pays** a little XP, so showing up daily always counts.
- **Zero dependencies:** only the Gno standard library (`strconv`,
  `strings`, `time`, `chain/runtime`). State is a `map` plus a
  registration-order slice; the board sorts by XP then gold.

## Run it locally

You need the Gno toolchain v1.8.1 (precompiled binaries, no Go required):

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.1
export PATH="$HOME/.gno/bin:$PATH"
# the binaries read the standard library from GNOROOT:
curl -fsSL -o /tmp/gno.tar.gz https://github.com/gnolang/gno/archive/refs/tags/v1.8.1.tar.gz
mkdir -p ~/.gno/src && tar -xzf /tmp/gno.tar.gz -C ~/.gno/src
export GNOROOT="$HOME/.gno/src/gno-1.8.1"

gno fmt -w ./... && gno lint ./... && gno test -v ./...
gnodev local .          # local chain + gnoweb at http://localhost:8888
```

Then call it with a real transaction:

```sh
gnokey maketx call \
  -pkgpath gno.land/r/g16tjcvh0qp2zwfgldkmuan6ls9fhd6xlv2363pq/pixeltavern \
  -func RegisterHero -args YourName \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://localhost:26657 -broadcast <your-key>

gnokey maketx call \
  -pkgpath gno.land/r/g16tjcvh0qp2zwfgldkmuan6ls9fhd6xlv2363pq/pixeltavern \
  -func DailyQuest \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://localhost:26657 -broadcast <your-key>
```

## Deploy

The package path uses the deployer's address namespace, so deploy with
that key (or change the path in `gnomod.toml` to your own address).

Testnet (Onyx, chain ID `onyx-1`) — fund the address at
https://faucet.gno.land first:

```sh
gnokey maketx addpkg \
  -pkgpath gno.land/r/g16tjcvh0qp2zwfgldkmuan6ls9fhd6xlv2363pq/pixeltavern \
  -pkgdir . \
  -gas-fee 10000ugnot -gas-wanted 20000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast <your-key>
```

Mainnet (chain ID `gnoland-1`) — same command with
`-chainid gnoland-1 -remote https://rpc.gno.land:443`. Storage deposit
is 100 ugnot per byte of code and state, locked (not spent); this realm
is ~8.5 KB of source, so budget roughly **1–2 GNOT** for the deploy
plus a few calls, and keep a margin.

## Status

- ✅ Unit tests pass (`gno test -v`, 5 tests) on toolchain v1.8.1.
- ✅ End-to-end verified on a local `gnodev` chain: `RegisterHero` and
  `DailyQuest` transactions succeeded and the leaderboard rendered the
  hero with XP/gold/streak.
- ⏳ Onyx testnet deploy: waiting on faucet funding (the faucet requires
  a browser captcha).
- ⏳ Mainnet deploy: needs ~1–2 GNOT in the deployer address.

## Roadmap

- Party quests: team up with other heroes against a weekly boss.
- Tavern shop: spend gold on dice upgrades and cosmetic titles.
- Seasons: monthly leaderboard snapshots with on-chain trophies.
