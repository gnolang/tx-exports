# BagiDuit — split payment links & campaign escrow on Gno.land

BagiDuit is a single-file Gno realm that turns revenue sharing into a
link: create a split once (recipients + basis points), share it, and
every payment is distributed instantly and verifiably on-chain. It also
offers simple campaign links: contributions are held in escrow by the
realm until a target is reached (then distributed pro-rata) or a
deadline passes (then every contributor pulls their money back in
full).

Built for the **Gnome Tavern Hackathon** (Gno.land) on DoraHacks.
BagiDuit is a full rewrite in Gno of our own earlier EVM project of the
same name (payment links with automatic multi-recipient splits, built
for the Aevum and Arbitrum Open House hackathons).

## Status

- Toolchain: gno / gnokey **v1.8.0**
- Local tests: `gno test` — **8/8 test groups pass**
- **Deployed on the Onyx testnet** (`onyx-1`), 2026-11-28.

Package path:

```
gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit
```

Realm package address (holds campaign escrow):
`g1zp5ffsaa7q7r2mvnt0f0kd2ym4dr8l2t7vxpnp`

Deploy transaction: `cf6e8aa9734f0a49cf01fc09cc967fca34afd81590c183a6276f78817d0a8cb7`
(block 1472246).

Live pages (gnoweb renders the realm's `Render` output):

- Index: https://onyx.testnets.gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit
- Demo split: https://onyx.testnets.gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit:split/0
- Demo campaign: https://onyx.testnets.gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit:campaign/0

## Live demo on Onyx (2026-11-28, fully reconciled on-chain)

Split **"Warung Berkah"** (70/20/10) paid with 5.000001 GNOT:
3.500001 / 1.0 / 0.5 GNOT landed exactly (the 1-ugnot rounding dust
went to the first recipient, as designed); the realm held 0 afterwards.

Campaign **"Galang Dana Mesin Kopi"** (target 10 GNOT, deadline block
1472798): two contributors added 6 + 4 GNOT into escrow (realm balance
exactly 10 GNOT), then `Finalize` distributed 7 / 2 / 1 GNOT pro-rata;
realm back to 0, status `finalized`.

| Step | Tx hash (hex) | Block |
|---|---|---|
| CreateSplit | `0909f53c9fc6d8ae1984cfac783e6b271ecc4c9149741cc2b83255841ce8a783` | 1472291 |
| Pay 5.000001 GNOT | `900eb59746b55db3744283f43169b193afcc9c48ff112f75a084c7e104ea5679` | 1472294 |
| CreateCampaign | `2703abc3c9d6cd89e3cba6f304d4f52e6d05b93b01cd7471ffb6bc68beabd055` | 1472298 |
| Contribute 6 GNOT | `148362f07501586b4b12cfcd238b53847bfa190aa7d728858378ac9d15d77e35` | 1472301 |
| Contribute 4 GNOT | `2a62e3f1688f4ca4dd5de8c445c1496383f9f8372b81fa9cd9ece03843759e39` | 1472303 |
| Finalize | `e75bac0b94bfa0715d3c4509b7caad4b9426dad3febcc176a08326045afff879` | 1472307 |

Known cosmetic issue in the *deployed* build: the index page's
markdown links contain a duplicated `r/` segment (`/r/r/<addr>/…`),
so they 404 on gnoweb; the detail pages work at the canonical URLs
above. The one-line fix is already in this source tree (and tests stay
green); the deployed package itself is immutable, so the fix ships
with any future redeployment.

## How it works

All amounts are in **ugnot** (1 GNOT = 1,000,000 ugnot). Shares are
basis points and must sum to exactly 10,000.

| Function | What it does |
|---|---|
| `CreateSplit(title, recipientsCSV, bpsCSV) → id` | Create a reusable payment link (1–10 recipients). |
| `Pay(id)` *(payable)* | Pay a split; the attached ugnot is distributed instantly: floor shares per recipient, rounding dust to the first recipient. Splits never hold funds. |
| `CreateCampaign(title, targetUgnot, durationBlocks, recipientsCSV, bpsCSV) → id` | Create an escrow campaign ending `durationBlocks` from now. |
| `Contribute(id)` *(payable)* | Add the attached ugnot to a campaign's escrow. |
| `Finalize(id)` | Once the target is reached, anyone can distribute the full collected total pro-rata. Terminal. |
| `Refund(id)` | After the deadline, if the target was missed, each contributor pulls back exactly their own contribution (once). |

Public read-out is the realm's `Render`: the index page lists every
split and campaign; `split/<id>` and `campaign/<id>` show details.
gnoweb renders it as a web page and its Actions tab provides call
forms — no separate frontend needed.

Safety properties, all covered by tests:

- **Conservation**: distributions always add up to exactly the amount
  paid in; escrow is held at the realm's own package address.
- **Checks-effects-interactions**: bookkeeping is updated before any
  coin moves; refund balances are zeroed before sending.
- **Terminal states**: a finalized campaign can never be reopened or
  refunded; a refund can never be taken twice.
- Payable entry points accept only direct user calls
  (`cur.Previous().IsUserCall()` + `runtime.AssertOriginCall()`).

## Run the tests

Requires the Gno toolchain (v1.8.0) and its source tree as `GNOROOT`:

```sh
export PATH="$HOME/.gno/bin:$PATH"
export GNOROOT="$HOME/.gno/gnoroot"   # source tree of the v1.8.0 release
gno test .
```

The test suite has zero external dependencies (no `gno.land/p/...`
imports), so it runs in a plain checkout.

## Layout

```
bagiduit.gno        the realm (state, splits, campaigns, Render)
bagiduit_test.gno   invariant tests (gno test)
gnomod.toml         module gno.land/r/<deployer>/bagiduit
```

## License

MIT
