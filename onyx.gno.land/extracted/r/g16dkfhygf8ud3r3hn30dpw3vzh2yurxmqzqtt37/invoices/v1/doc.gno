// Package invoices at .../invoices/v1 is the second logic version of Ostracon
// invoices: rules only. It owns no state; everything lives in the storage
// realm gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices (imported here as storage), which
// forwards calls here once the admin has called Upgrade with this path.
//
// Changes from v0: a part payment may no longer leave a remainder too small
// to cover its own fees, and Create refuses an amount that could never be
// paid in full. Under v0, an invoice whose merchant bears both a protocol and
// an operator fee could be left with 1 unit nobody can pay, and then never be
// paid, cancelled or settled. Everything else is unchanged, so invoices
// created under v0 simply follow these rules after the upgrade.
//
// Rules in this version (non-refundable invoices):
//   - Only the merchant can cancel, confirm, settle or clean up their invoice.
//   - Payments: only while open and before the deadline, only by an allowed
//     payer, only in the invoice's asset, at least MinPay (except the final
//     remainder), never more than what is left (no overpayment, no refunds).
//   - A part payment may not leave a remainder too small to cover its own
//     fees (1 unit, when the merchant bears both a protocol and an operator
//     fee): nobody could ever pay it, and the invoice could never close.
//   - Assets: native coins (e.g. ugnot) are paid with Pay and -send; GRC20
//     tokens (e.g. wugnot) with PayToken after approving the invoices realm.
//     Which one applies follows from the invoice's Denom: a key registered
//     in grc20reg is a token, anything else a native coin.
//   - Fees and payee shares are paid out in the same transaction; the realm
//     keeps nothing (tokens go straight from the payer to each recipient).
//   - Cancel: only before any payment has arrived. Once someone has paid,
//     the invoice runs until it is paid in full or its deadline passes.
//   - A part-paid invoice whose deadline passed stays on-chain as the record
//     until the merchant calls Settle (resolution with the payer happens
//     off-chain, the realm holds no funds to refund from, and this might
//     require a special realm just with ability to refund).
//   - Cleanup, after CleanupWindow blocks: once confirmed, cancelled or
//     settled. An expired invoice nobody paid can be cleaned up at once.
package invoices
