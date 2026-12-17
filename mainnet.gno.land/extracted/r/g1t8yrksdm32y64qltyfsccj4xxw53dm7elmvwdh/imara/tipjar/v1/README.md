# IMD checkout example

Onyx-only, unaudited example for the separate [payments kit](../../../p/imara/payments).
It imports the kit and looks up existing Live IMD in `grc20reg`; it does not
import or change Imara protocol code. No customer funds stay in this realm.

The owner creates fixed requests with `CreateRequest(amount, memo, expiresAt,
payee)`. Amount is micro-IMD; expiry is an exclusive chain height within 22,600
blocks. A payer approves this realm's address on the existing IMD token, then
calls `Checkout(id)`. The kit transfers directly to the stored payee and the
example records a one-time receipt. The owner can cancel an unpaid request.

`Render("")` lists 20 requests; `page/20` continues. `request/1` shows amount,
payee, memo, expiry, status and prefilled approval/checkout links. Inputs are
escaped and rejected requests do not consume IDs. The example does not rely
on an oracle: already-issued IMD remains spendable during a price freeze.

See the kit README for integration constraints and tests. Deployed status,
paths, activation and any real payment receipts belong in `evidence/payments`;
a submitted package is not claimed active until chain metadata confirms it.
