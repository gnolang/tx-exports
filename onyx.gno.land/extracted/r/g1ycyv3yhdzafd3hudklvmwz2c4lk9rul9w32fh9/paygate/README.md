# Paygate — pay-per-call for APIs & agents, on Gno.land

Paygate is a single Gno realm that lets anyone sell metered access to a
service — an API, a data feed, an AI agent endpoint — without accounts,
API keys, or a billing backend. The chain is the billing system.

**Status: built and unit-tested locally; not yet deployed.** Deployment
to the Onyx testnet is the next step (see [DEPLOY.md](DEPLOY.md)).

## How it works

1. **Provider registers a service** — name, description, price in ugnot
   per call. Prices are immutable; to reprice, pause the service and
   register a new one (existing credits stay refundable at the price
   paid).
2. **Buyer prepays call credits** — `BuyCredits` with exactly
   `price × calls` ugnot attached as the transaction send envelope. The
   coins sit in escrow in the realm.
3. **Each call spends one credit** — `CallService` debits the buyer,
   credits the provider's withdrawable balance, and writes an on-chain
   receipt (buyer, price, chain height, optional note such as a request
   hash the provider matches off-chain).
4. **Unused credits are refundable** at any time, even if the service is
   paused — buyer money is never trapped.
5. **Provider withdraws** earnings whenever they like.

The realm's `Render` page is a public catalog: stats, every service
with its price and call count, per-service pages (`service/<id>`), and
the latest receipts (`receipts`) — readable by anyone, no wallet needed.

## Functions

| Function | Who | What |
|---|---|---|
| `RegisterService(name, desc, price) → id` | provider | List a service; caller becomes its provider |
| `SetActive(serviceID, active)` | provider | Pause/resume sales and calls (refunds/withdrawals still work) |
| `BuyCredits(serviceID, calls) → credits` | buyer | Prepay credits; attach exactly `price × calls` ugnot via `-send` |
| `CallService(serviceID, note) → receiptID` | buyer | Spend one credit, pay the provider, record a receipt |
| `RefundCredits(serviceID, calls)` | buyer | Cash out unused credits |
| `Withdraw(amount)` | provider | Withdraw earned ugnot |
| `CreditOf(buyer, serviceID)`, `ProviderBalanceOf(provider)`, `EscrowHeld()`, `ServiceCount()`, `ReceiptCount()` | anyone | Read-only views |
| `Render(path)` | anyone | Catalog (`""`), `service/<id>`, `receipts` |

## Safety design

- **Exact-envelope payment.** `BuyCredits` reads `unsafe.OriginSend()`
  and requires exactly one coin: `price × calls` ugnot. Underpayment,
  overpayment, wrong denom, and smuggled extra denoms all abort.
- **Phantom-payment guard.** `OriginSend()` only describes coins that
  really landed at this realm when the caller is a direct user call
  (`maketx call`). An intermediary realm or `maketx run` script could
  otherwise present an envelope it spent elsewhere and mint credits
  backed by other people's escrow. `BuyCredits` therefore requires
  `cur.Previous().IsUserCall()`.
- **Agent-friendly where it's safe.** `CallService`, `RefundCredits`,
  and `Withdraw` need no user-call guard: they only ever debit or pay
  `cur.Previous()` itself, so an agent realm can spend its own credits
  but never anyone else's.
- **Escrow invariant.** At all times
  `EscrowHeld() == Σ unused credits × price + Σ provider balances`,
  and payouts debit the ledger before sending coins
  (effects-before-interaction).
- **Overflow-safe bounds.** Price ≤ 10¹² ugnot, ≤ 100 000 credits per
  purchase/refund, so `price × calls` cannot overflow int64.

## Known limits

- Receipts and services are append-only lists; `Render` shows the first
  50 services and latest 20 receipts. Storage grows with usage (the
  deployer/caller pays the storage deposit per byte).
- A call is a payment record, not proof the off-chain service was
  delivered. Providers match receipts (note field) to requests
  off-chain; buyers who don't get service can refund unused credits but
  not spent ones.
- Coins sent directly to the realm address outside `BuyCredits` are not
  counted and cannot be recovered through this realm.

## Develop

Requires the Gno toolchain (`gno`, `gnokey`) — see
[docs.gno.land/builders/install](https://docs.gno.land/builders/install/).
Built and tested against **gno v1.9.0**.

```sh
export GNOROOT=$HOME/.gno/src   # source tree matching your gno binary
export PATH=$HOME/.gno/bin:$PATH
gno fmt -w ./...
gno lint ./...
gno test -v ./...
```

Tests cover the full money path (register → buy → call → refund →
withdraw, with real coin-balance checks), wrong-payment rejection
(under/over/none/wrong-denom/extra-denom), the intermediary-realm
phantom-payment attack, pause behavior, and authorization guards.

## Deploy

See [DEPLOY.md](DEPLOY.md) for the Onyx testnet runbook and
[DEMO-SCRIPT.md](DEMO-SCRIPT.md) for a 2-minute demo walkthrough.
Short version: fund a key from the faucet, set your address namespace
in `gnomod.toml`, then `gnokey maketx addpkg` to
`gno.land/r/<your-address>/paygate` on chain `onyx-1`.

## License

MIT — see [LICENSE](LICENSE).
