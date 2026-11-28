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
- Deployment: pending (Onyx testnet, `onyx-1`) — the realm address
  will be added here once deployed.

Planned package path:

```
gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit
```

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
