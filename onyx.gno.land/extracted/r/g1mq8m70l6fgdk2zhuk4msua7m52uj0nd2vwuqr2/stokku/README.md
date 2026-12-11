# StokKu — small-shop inventory, till & debt ledger on Gno.land

**Gnome Tavern Hackathon entry (DoraHacks × Gno.land).**
Realm: `gno.land/r/g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2/stokku`
Network: Onyx testnet (`onyx-1`)

StokKu brings the paper notebook of an Indonesian warung on-chain. It is the
on-chain version of a real product line its builder already ships for small
shops (a POS app, an inventory app, and a debt book): live stock levels, till
sales that can never oversell inventory, low-stock alerts, sales reports with
best sellers, and a customer debt book (*utang*) with partial repayments.

Only the address that registered a shop can change it. Everyone can audit the
ledger through the realm's public pages — no separate frontend, gnoweb renders
the realm's Markdown directly.

## Pages (Render)

| Path | What you see |
|------|--------------|
| *(home)* | Directory of all shops, lifetime recorded sales, low-stock alert counts |
| `shop/<id>` | Catalog with live stock, prices, stock status, low-stock alerts |
| `shop/<id>/report` | Revenue, best sellers, recent sales, customer debt book |
| `help` | How to use StokKu |

## Actions (crossing functions)

| Function | What it does |
|----------|--------------|
| `RegisterShop(name, city)` | Create a shop owned by the caller; returns shop ID |
| `AddProduct(shopID, name, price, stock, lowAt)` | List a product (price in rupiah, low-stock threshold) |
| `Sell(shopID, productID, qty)` | Record a till sale; stock decrements, overselling is rejected |
| `Restock(shopID, productID, qty)` | Add stock after a supplier run |
| `SetPrice(shopID, productID, price)` / `SetActive(shopID, productID, bool)` | Catalog maintenance |
| `AddDebt(shopID, customer, amount, note)` | Record a customer debt (*utang*) |
| `PayDebt(shopID, debtID, amount)` | Record a partial or full repayment; overpayment is rejected |

Prices and amounts are recorded in Indonesian rupiah as plain integers.
StokKu is a transparent ledger — it never custodies coins.

## Design notes

- **Owner-only mutation, public audit.** Every mutating call checks
  `cur.Previous().Address()` against the shop owner. Reads are the public
  `Render` pages.
- **No overselling, ever.** `Sell` validates stock before mutating, so the
  ledger cannot record a sale the shelf could not fulfil — the exact failure
  mode of paper notebooks this replaces.
- **Zero dependencies.** The realm imports only the Gno standard library
  (`chain/runtime`, `strconv`, `strings`), so it deploys as a single package
  with no `gno.land/p/...` imports to resolve.
- **Rupiah-native formatting** (`Rp12.500`) in every rendered page.

## Run the tests

Requires the Gno toolchain v1.8.1 (`gno`, `gnokey`) and a `GNOROOT` pointing
at a v1.8.1 source checkout (the prebuilt `gno` binary reads the standard
library from `$GNOROOT/gnovm/stdlibs`):

```sh
export GNOROOT=/path/to/gno-v1.8.1-checkout
cd stokku
gno fmt ./...
gno lint ./...
gno test -v .
```

Tests cover the full shop flow (register → list → sell → low-stock → restock →
reprice), oversell rejection, owner-only access control, the debt book with
partial repayment and overpayment rejection, input validation, Render output,
and rupiah formatting.

## Deploy to Onyx testnet

Deployer key: `stokku-deployer`
(`g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2`), a dedicated testnet-only key.
The realm path lives under the deployer address, as Onyx namespace rules
require.

```sh
# 1. Fund the deployer from the faucet (hCaptcha, human step):
#    https://faucet.gno.land  -> paste the g1 address, select Onyx
# 2. Check the balance:
gnokey query bank/balances/g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2 \
  -remote https://rpc.onyx.testnets.gno.land:443
# 3. Deploy (from this directory):
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2/stokku" \
  -pkgdir . \
  -gas-wanted 20000000 -gas-fee 20000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  stokku-deployer
# 4. Seed demo data + smoke-test: see ../seed.sh
# 5. View: https://onyx.testnets.gno.land/r/g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2/stokku
```

A public realm cannot be redeployed at the same path, so deploy only after
`gno test` is green.

## Roadmap after the hackathon

- Multi-cashier roles per shop (owner delegates till access)
- Daily closing reports anchored by block height ranges
- Optional GNOT-denominated pricing alongside rupiah
- WhatsApp debt reminders generated from the on-chain debt book
