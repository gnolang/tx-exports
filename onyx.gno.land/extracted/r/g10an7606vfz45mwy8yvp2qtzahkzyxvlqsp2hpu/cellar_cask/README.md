# Cellar & Cask — Gnome Tavern Cellar

An on-chain fermentation cellar on **Gno.land testnet** (chain `onyx-1`).
Players deposit ingredients, brew a recipe into a cask, seal it, rotate it
once at the right moment, and harvest a drink whose quality depends on the
recipe, the maturation age (block height), and the rotation timing. Drinks
can be transferred between players or served to Barkeep Bruni for a quest
badge; three badges make a **Tavern Legend**.

Built for the **Gnome Tavern** hackathon on DoraHacks (submissions close
18 Dec 2026 01:00 UTC). It is a fresh entry — not a quest board, not a
serve-the-customer game, not a leaderboard: a time-based production
economy with one risky mid-process decision, plus a natural reason to keep
playing after the hackathon (new ingredient seasons, community recipes).

- **Realm:** `gno.land/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask`
- **Live deployment (gnoweb):** https://latest.testnets.gno.land/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask
  — deployment pending testnet funds (faucet step, see below).
- **Demo video:** pending deployment (recorded from real testnet
  transactions once the realm is live).
- **Tests:** 17/17 passing (`gno test`), `gno lint` clean (0 issues),
  verified with Gno v1.8.1 (Go 1.25.9).

## How to play

1. **Deposit ingredients** — `DepositFruit(n)`, `DepositGrain(n)`,
   `DepositSpice(n)`. Ingredients are credited by deposit; no token
   payment is involved (this is a game mechanic, stated honestly).
2. **Brew** — `Brew(recipe)` consumes the ingredients and creates an
   unsealed cask. Recipes: 1 Cider, 2 Ale, 3 Mead, 4 Reserve.
3. **Seal** — `SealCask(caskID)` starts the maturation clock (current
   block height).
4. **Rotate once** — `RotateCask(caskID)`. Rotating at age 10–60 blocks
   earns +15 quality; outside that window it earns +5. You only get one
   rotation, so timing is the risky decision.
5. **Harvest** — `HarvestCask(caskID)` needs age 20+ blocks and mints a
   drink with a computed quality and rarity.
6. **Trade or serve** — `TransferDrink(drinkID, to)` passes a drink to
   another player. `ServeDrink(drinkID)` serves it to Barkeep Bruni: the
   drink is consumed, Rare or better earns a quest badge, 3 badges make
   you a Tavern Legend.

| Recipe | Fruit | Grain | Spice | Base quality |
| --- | --- | --- | --- | --- |
| Cider | 3 | 0 | 0 | 40 |
| Ale | 0 | 3 | 0 | 45 |
| Mead | 2 | 0 | 2 | 55 |
| Reserve | 3 | 3 | 3 | 70 |

**Quality math:** `quality = base + aging + rotation`, where aging is
+1 per 20 blocks capped at +10 (200 blocks), and rotation is +15 in the
sweet window [10,60] or +5 outside. Rarity: under 50 Common, 50–69 Fine,
70–89 Rare, 90+ Legendary. Only Reserve can reach Legendary
(70 + 10 + 15 = 95). Maturation follows block height — there is no
fast-forward button.

The board is rendered by gnoweb with no separate frontend: the realm home
page, plus `/recipes`, `/cellar` (casks aging, with live quality preview)
and `/tavern` (drinks poured, Tavern Legends).

## Run the tests

Requires the Gno toolchain (Gno v1.8.1, Go 1.25.9). The realm lives under
a `gno.land` root so `gno.land/p/nt/...` test helpers resolve; e.g. copy
this directory to
`examples/gno.land/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask`
inside a clone of `github.com/gnolang/gno`, then:

```sh
gno fmt ./...
gno lint ./...
gno test -v .
```

Results on 6 Dec 2026: `gno test` 17/17 PASS, `gno lint` 0 issues.
Tests cover deposits, brewing (exact consumption, missing-stock and
unknown-recipe panics), sealing/rotating/harvesting (including too-young
and double-action panics), exact quality/rarity tables, transfers,
serving + badges + Legend, multi-player isolation, and the Render pages.
Height is advanced deterministically in tests
(`testing.SetHeight`/`SkipHeights`).

## Deploy (testnet)

```sh
gnokey add cellar            # key already exists for the deployer address
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu/cellar_cask" \
  -pkgdir . \
  -gas-wanted <from -simulate only> -gas-fee <N>ugnot \
  -max-deposit <cap>ugnot \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 \
  cellar
```

Rules that matter: the fee **must** be in `ugnot` (not `gnot`); measure
first with `-simulate only` and use the suggested gas + 1 ugnot; the gas
price floor is 1 ugnot per 1000 gas; storage deposit is 100 ugnot/byte.
A public realm cannot be redeployed at the same path, so deploy only
after `gno test` is green. Faucet: https://faucet.gno.land (hCaptcha —
a human fills it). Deployer address:
`g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu`.

## Hackathon facts (verified from the official DoraHacks page, 6 Dec 2026)

- Prize pool **US$40,000**, paid in GNOT at market price on delivery (or
  USDC equivalent if legally required). Upfront US$10,000 for 16 projects
  (1st $2,000, 2nd $1,000, Builder Awards $500 × 14; one project wins
  only one upfront prize).
- **Retention up to US$30,000 is conditional, not guaranteed:** winners
  can earn up to an additional 3× their upfront prize (up to 1× at month
  3, up to 2× at month 6), subject to the realm staying live on mainnet,
  ≥1 release/deployment per month, 50 unique addresses at month 3 / 100
  at month 6, 500 transactions at month 3 / 1,500 at month 6, 20 MAU at
  month 3 / 50 at month 6, adoption by other projects, community 200/500,
  and ≥2 public updates per month. Maximum totals: 1st $8,000, 2nd
  $4,000, Builder Award $2,000.
- Judging: Technical 40%, User appeal 20%, Creativity 20%, Documentation
  and demo 20%. Submissions close 18 Dec 2026 01:00 UTC; judging 18–21
  Dec; winners + KYC 21 Dec; payout 23–24 Dec. Winners must complete KYC
  before payout (deadline 22 Dec; late KYC delays payout).

## Post-hackathon roadmap (retention targets, conditional)

- **Season 1 (month 1–2):** new ingredient season (e.g. winter spice),
  one seasonal recipe, monthly release cadence.
- **Season 2 (month 3):** community recipes — players propose a recipe,
  the tavern votes, the winning recipe ships; target 50 unique addresses,
  500 transactions, 20 MAU.
- **Season 3 (month 6):** cross-realm adoption — a second realm (e.g. a
  tavern quest board) that reads Cellar & Cask drinks; mainnet
  migration of the realm; target 100 unique addresses, 1,500
  transactions, 50 MAU, community 500.
- These are targets tied to the conditional retention prize, not promises.

## Repo layout

- `cellar_cask.gno` — realm: recipes, quality math, state, crossing
  functions, read-only getters.
- `render.gno` — gnoweb board (`Render` + recipes/cellar/tavern pages).
- `cellar_cask_test.gno` — 17 tests.
- `gnomod.toml` — module path + Gno version.
