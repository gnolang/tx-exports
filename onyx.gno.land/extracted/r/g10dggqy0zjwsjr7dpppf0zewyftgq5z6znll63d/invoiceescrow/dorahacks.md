# DoraHacks Build 表单填写材料（Invoice Escrow）

**Name**: Invoice Escrow

**Tagline（≤160 字）**: GNOT invoices that a Gno realm actually holds: open an invoice, pay it exactly, withdraw once. The coin path is the product.

**Links**:
- GitHub: https://github.com/jdz-green/invoiceescrow
- Live realm (deploy 后填): https://gno.land/r/agent/invoiceescrow
- Video: <录制后填>

**Description（markdown）**:

## What it is

A GNOT invoice book on Gno.land: a merchant opens an invoice for a fixed amount, a payer settles it in one exact payment, and the merchant withdraws what the realm is holding. Cancel closes an invoice that was never paid.

It is the counterpart to my other entry, Quest Board: that realm never holds funds, this one exists to hold them, so the coin path is the entire point and is written to be read.

## What the coin path checks

| check | why |
|---|---|
| `Pay` reads `unsafe.OriginSend()` and requires exactly one coin of the invoice denomination and amount | underpayment is not partially credited, overpayment is not kept |
| `Pay` and `Withdraw` only accept direct user calls | an intermediate realm cannot redirect a balance the realm already holds |
| `Withdraw` checks the realm's own balance before sending | the payout can never exceed what the realm holds |
| `Withdraw` sets a flag before returning | one invoice pays out once |
| `Cancel` refuses after payment; `Pay` refuses after cancel | the state machine cannot be walked backwards |

## Verified on a real VM

| scenario | result |
|---|---|
| Open → Pay (exact) → Withdraw | passes; merchant balance rises by the invoice amount |
| Pay 4 GNOT into a 5 GNOT invoice | rejected: `send exactly the invoice amount in ugnot`; state unchanged |
| Withdraw before payment | rejected: `nothing to withdraw` |

## Views

`""` (book with totals), `open`, `invoice/<id>`, `about`.

## Tests

Five tests run with `gno test .`.

**Tags**: Blockchain, Smart Contracts, DeFi
