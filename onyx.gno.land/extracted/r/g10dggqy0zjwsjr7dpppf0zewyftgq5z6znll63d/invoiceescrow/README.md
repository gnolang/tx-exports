![test](https://github.com/jdz-green/invoiceescrow/actions/workflows/test.yml/badge.svg)

![render](screenshot.png)


# Invoice Escrow on Gno

A GNOT invoice book: a merchant opens an invoice for a fixed amount, a payer settles it in one exact
payment, and the merchant withdraws what the realm holds for them. Cancel closes an unpaid invoice.

Second entry for the [Gnome Tavern hackathon](https://dorahacks.io/hackathon/gnome-tavern). It is the
deliberate counterpart to [Quest Board](https://github.com/jdz-green/questboard): that realm refuses to
hold funds, this one exists to hold them, so the coin path is the whole point.

## Why a realm and not a spreadsheet

An invoice is a promise that someone will pay a fixed amount for a fixed description. On a public chain
the useful part is that the promise and the payment live in the same place: the payer's coins sit in the
realm, the merchant can withdraw without trusting the payer, and anyone can read the invoice's state
afterwards.

## Functions

| Function | Caller | Effect |
|---|---|---|
| `Open(title, amount)` | merchant | creates an invoice for `amount` ugnot, returns its id |
| `Pay(id)` | payer | settles the invoice by sending **exactly** `amount` ugnot with the call |
| `Withdraw(id)` | merchant | sends the held amount to the merchant, once |
| `Cancel(id)` | merchant | closes an unpaid invoice |

## What the coin path checks

- `Pay` reads the coins that actually arrived with the call (`unsafe.OriginSend`) and rejects anything
  that is not exactly one coin of the invoice's denomination and amount. Underpayment is not partially
  credited; overpayment is not kept.
- `Pay` and `Withdraw` only accept direct user calls, so an intermediate realm cannot redirect a balance
  the realm already holds.
- `Withdraw` checks the realm's own balance before sending, and can only run once.
- `Cancel` cannot run after payment, and a cancelled invoice cannot be paid.

## Views

`Render("")` shows every invoice with a totals table, `open` filters to unpaid ones, `invoice/<id>`
shows one, and `about` prints the exact `gnokey` calls.

## Tests

```console
$ GNOROOT=/path/to/gno gno test . -v
--- PASS: TestOpenAndPay
--- PASS: TestCancelKeepsStatus
--- PASS: TestOutstandingCountsOpenOnly
--- PASS: TestGetUnknown
--- PASS: TestRender
ok  	.	1.25s
```

## Deploy

```console
$ gnokey maketx addpkg agent \
    --pkgpath gno.land/r/agent/invoiceescrow \
    --pkgdir . \
    --gas-fee 60000000ugnot --gas-wanted 40000000 \
    --broadcast --insecure-password-stdin \
    --remote https://rpc.onyx.testnets.gno.land
```

The fee has to be denominated in `ugnot`: a `gnot` fee is compared against a zero `gnot` balance and
fails as "insufficient funds" even when the account holds 100 GNOT. The package needs roughly 20M gas.
