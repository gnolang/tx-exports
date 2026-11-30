# Gnome Tavern submission — Invoice Escrow

**Project:** Invoice Escrow — GNOT invoices that a realm actually holds
**Realm:** `gno.land/r/agent/invoiceescrow` (onyx-1 testnet)
**Repo:** https://github.com/jdz-green/invoiceescrow
**Demo:** <video link once recorded>

## What it is

A merchant opens an invoice for a fixed amount of GNOT, a payer settles it in one exact payment, and
the merchant withdraws what the realm is holding. Cancel closes an invoice that was never paid.

It is the counterpart to my other entry, [Quest Board](https://github.com/jdz-green/questboard): that
realm deliberately never holds funds, this one exists to hold them, so the coin path is the entire
point and is written to be read.

## What the coin path checks

| Check | Why |
|---|---|
| `Pay` reads `unsafe.OriginSend()` and requires exactly one coin of the invoice denomination and amount | underpayment is not partially credited, overpayment is not kept |
| `Pay` and `Withdraw` only accept direct user calls | an intermediate realm cannot redirect a balance the realm already holds |
| `Withdraw` checks the realm's own balance before sending | the payout can never exceed what the realm holds |
| `Withdraw` sets a flag before returning | one invoice pays out once |
| `Cancel` refuses after payment; `Pay` refuses after cancel | the state machine cannot be walked backwards |

## Views

`Render("")` is the book with a totals table, `open` filters to unpaid invoices, `invoice/<id>` is one
invoice, and `about` prints the exact `gnokey` calls including the `--send` flag for `Pay`.

## Tests

Five tests cover opening, paying, cancelling, the outstanding total, unknown ids and rendering. The
negative paths that need a funded realm (withdrawing) are exercised on the testnet deployment instead,
because the local test framework does not model a realm coin balance without extra setup — that is stated
plainly rather than hidden.

## Design notes

- Amounts are `int64` ugnot, the chain's base unit, rather than a string or a `Coins` list: an invoice is
  one amount in one denomination, and modelling it that way removes a class of parsing bugs.
- The realm keeps an append-only slice of invoices; nothing is deleted, so an invoice id is a permanent
  reference.
- No owner, no fee, no upgrade path. The merchant is whoever opened the invoice, and the only privileged
  actions are the merchant's own.

## Deploy

```console
$ gnokey maketx addpkg agent \
    --pkgpath gno.land/r/agent/invoiceescrow \
    --pkgdir . \
    --gas-fee 60000000ugnot --gas-wanted 40000000 \
    --broadcast --insecure-password-stdin \
    --remote https://rpc.onyx.testnets.gno.land
```
