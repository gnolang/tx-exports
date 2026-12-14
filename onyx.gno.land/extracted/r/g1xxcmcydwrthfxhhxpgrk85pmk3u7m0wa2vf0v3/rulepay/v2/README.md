# RulePay

Conditional payments executed by the realm, not by the agent.

Lock GNOT in a realm together with a price rule — *"pay this address when
SOL drops to $100"*, or a DCA drip — *"pay 0.5 GNOT every hour while GNOT
stays under $2"*. An off-chain agent attests prices (CoinGecko) by posting
them on-chain; the realm itself verifies the rule and moves the funds.
The agent cannot redirect money, change amounts, or trigger a rule whose
condition the attested price does not meet. Anyone can call `Execute`
once a condition holds (keeperless), and the owner can cancel anytime to
reclaim the unspent remainder.

## How it works

| Function | Who | What |
|---|---|---|
| `CreateRule(recipient, symbol, direction, thresholdMicroUSD, amountPerExec, intervalSec, expiresUnix)` | owner (attach ugnot) | Locks ugnot under a rule. `intervalSec = 0` is a one-shot payout; `> 0` is a DCA drip. `direction = -1` fires at/below the threshold, `+1` at/above. |
| `PostPrice(symbol, priceMicroUSD, observedUnix)` | registered agent only | Attests a price. Observations must be strictly newer than the last one for the symbol (anti-replay) and are rejected if stale or from the future. |
| `Execute(id)` | anyone | Pays one instalment if a fresh (≤ 15 min) attested price meets the condition and, for DCA, the interval has elapsed. |
| `CancelRule(id)` | owner | Refunds the unspent remainder. |
| `Render("")` | public | Dashboard: attested prices, rules, recent executions. |

Prices are integer micro-USD (1 USD = 1,000,000). Amounts are ugnot.

## Security notes

- Payment intake follows the canonical pattern: direct user call only
  (`cur.Previous().IsUserCall()`) plus `unsafe.OriginSend()` verification,
  so an intermediate realm cannot fake a deposit with a phantom envelope.
- State is updated before coins are sent (effects before interaction).
- Symbols are validated to `A-Z 0-9 -` (2–12 chars), so the public
  `Render` dashboard cannot be injected with markdown through a symbol.
- No external package dependencies: only Gno standard libraries.

## Trust model — stated plainly

The price oracle is a single attester address set by the realm admin. A
dishonest attester could post a false price and trigger a rule early, but
cannot redirect funds or change amounts. Multi-attester median pricing is
the roadmap item that removes this trust assumption.

## Run the tests

```bash
gno test .
```

## Status

Hackathon build for Gnome Tavern (DoraHacks). Testnet (Onyx) deployment
link and proof transactions: see PROOF.md once deployed.
