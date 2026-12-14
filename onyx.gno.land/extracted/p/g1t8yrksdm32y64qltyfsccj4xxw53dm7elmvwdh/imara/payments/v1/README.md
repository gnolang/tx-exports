# IMD payments kit

Accept existing Live IMD from another realm. **Onyx testnet only; unaudited.**
No minting, protocol changes, custody, price oracle or payment fee.

Import:

```go
import "gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1"
```

Requests contain micro-IMD amount (1 IMD = 1,000,000), memo (at most 160 UTF-8
bytes, no ASCII controls), exclusive expiry **block height**, and a payee.
They are immutable scalar values; getters return copies. The kit accepts only
the exact existing Live IMD token ID, not Demo IMD or a matching ticker.

A merchant stores requests and paid/cancelled flags privately. At request
creation, construct and store its value under the merchant's request ID:

```go
request, code := payments.NewRequest(100000, "Coffee", expiryHeight, shopPayee)
if code != "" { panic(code) }
// Store request privately under an ID.
```

Later, inside the merchant's `func Checkout(cur realm, id uint64)`, load that
stored request and reject missing, paid or cancelled IDs. Then settle:

```go
receipt, code := payments.Checkout(0, cur, request,
    grc20reg.MustGet(payments.IMDTokenKey))
if code != "" { panic(code) }
// After success: store the receipt and mark this ID paid, as in the example.
```

`NewRequest` validates fields. `ValidateAt(height)` tests expiration;
`payments.Checkout` always uses actual chain height, never a caller-supplied time.
Each function returns `""` on success or a closed code from `errors.gno`.
The example's public checkout takes **only the request ID**, so the payer
cannot substitute amount, memo, expiry, payee or token. Do not rebuild a request
from payer-supplied values at checkout. The snippet illustrates the library
calls; use the complete [example realm](../../../r/imara/tipjar) for storage,
owner authorization, receipts and replay prevention.

Payer flow:

1. Read the immutable request and verify amount, payee, expiry and merchant.
2. Call Live Imara `Approve(merchantRealmAddress, amount)` with **no GNOT send**.
3. Call the merchant's `Checkout(id)` with **no GNOT send**. Leave GNOT for gas
   and storage, which the wallet displays separately. Revoke unused allowances.

Approve the **merchant realm**, not the pure package or Imara token realm.
The kit forwards the merchant's current realm to canonical `RealmTeller`,
spending that realm's allowance. Payer identity comes only from its immediate
verified caller. A realm may pay with its own balance and allowance; proxying
an EOA does not let that realm spend the EOA's allowance. No payer argument,
custom teller or callback is accepted. No mutable ledger or tree is exported.

A successful transfer emits `imd_payment` with stable `token`, `merchant`,
`payer`, `payee`, `amount`, `memo`, `height`, `expires_at` keys and returns a
value receipt. Transfers go directly to the payee. The concrete canonical GRC20
token has no external transfer callbacks. All rejecting checks precede the
transfer; the example then performs only local receipt bookkeeping.

**The pure kit is stateless:** it cannot enforce one-time payment by itself.
The importing realm must own request IDs and paid/cancelled status. Do not
expose its mutable store or accept arbitrary caller-supplied payment requests
as proof of an order. It must propagate checkout errors and grant goods/access
only after successful settlement. On a failed transaction, reconcile its hash
before resubmitting; do not treat a timeout as failure to pay.

The [tip-jar example](../../../r/imara/tipjar) implements this flow. Owner-created
requests may name a treasury/payee distinct from the owner, but each stored
request's payee is fixed. It exposes `CreateRequest`, `Checkout`, `Cancel`,
scalar/value getters and escaped, paginated gnoweb checkout links (20 per page).
Its local error set is separate from the Imara protocol's errors.

Run from the repository root with the installed Gno toolchain:

```sh
gno test -v ./gno/p/imara/payments ./gno/r/imara/tipjar
gno lint ./gno/p/imara/payments ./gno/r/imara/tipjar
```

Tests use a local canonical GRC20 fixture with the exact expected token identity;
test-only mint/ledger helpers are excluded from runtime compilation. They cover
bounds, counterfeit tokens, exact amounts, failure atomicity, current-realm
checks, proxy impersonation, direct realm payments, allowance direction, native
send refusal, expiry, duplicate checkout, cancellation, rendering and seeded
payment invariants. Real Onyx deployment/payment evidence is recorded separately
in [evidence/payments](../../../../evidence/payments).
