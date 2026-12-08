# Tavern Escrow

A small escrow realm for Gno.land. One person locks ugnot for a job,
another does the work, and a neutral third party settles it if the two
disagree. Built for the Gnome Tavern Hackathon.

**Live realm:** _TODO after Onyx deploy (Fase 2, 8–9 Dec 2026) — paste
the gnoweb URL and deploy tx hash here._

## How it works

Every escrow moves through one state machine:

```
Open ──► Done ──► Released
  │        │
  │        └────► Disputed ──► Resolved
  ├─────────────► Disputed ──► Resolved
  └──► Refunded (deadline passed, work never marked done)
```

- **CreateEscrow(payee, arbiter, title, deadlineSeconds)** — the payer
  locks ugnot with `-send` and gets back a 1-based escrow id. The
  arbiter must be neutral (not the payer, not the payee).
- **MarkDone(id)** — payee only, while Open and before the deadline.
- **Release(id)** — payer only, from Open or Done. Pays the full amount.
- **Dispute(id)** — payer or payee, from Open or Done.
- **Resolve(id, payeePercent)** — arbiter only. Splits the locked amount
  by percentage: the payee gets `payeePercent`, the rest returns to the
  payer. 100, 70/30, and 0 are all valid outcomes.
- **RefundTimeout(id)** — anyone can call it once an Open escrow passes
  its deadline; the money goes back to the payer.

There is no unilateral cancel. If the payer changes their mind after
the payee has started, the path is Dispute → arbiter, so funds can't be
pulled out from under finished work. An escrow marked Done can't be
timeout-refunded either — the payer has to Release or Dispute, and the
payee can Dispute if the payer goes silent.

`Render("")` lists the 20 newest escrows with copy-paste `gnokey`
commands; `Render("<id>")` shows one escrow in detail. User-supplied
titles are sanitized before they reach the page. Every transition emits
a `chain.Emit` event (EscrowCreated, MarkedDone, Released, Disputed,
Resolved, Refunded) so indexers and demos can follow along.

## Design choices

- **ugnot only.** CreateEscrow rejects other denoms and multi-coin
  sends. No fake-denom tricks, no GRC20 allowance complexity.
- **Panic on invalid calls.** In Gno, returning an error doesn't revert
  state, so every check runs before any mutation and failures abort.
  This follows the official atomicswap example.
- **Auth from the caller, not tx.origin.** Checks use
  `cur.Previous().Address()` with `cur.IsCurrent()`, per
  `r/docs/security_patterns`. CreateEscrow requires a direct user call
  because `unsafe.OriginSend()` is only valid from an EOA.
- **Percentage splits, not win/lose.** Real disputes rarely end 100/0.
  The split math divides before multiplying, so it can't overflow.
- **Zero external dependencies.** The realm imports only the standard
  library (`chain`, `chain/banker`, `chain/runtime/unsafe`, `strconv`,
  `strings`, `time`). It deploys without waiting on any other package,
  and the tests run anywhere with no chain downloads.

## Tests

10 tests, all passing (`gno test`, lint and fmt clean):

- Happy path Open → Done → Released, plus terminal-state rejection
- Release straight from Open
- Dispute → Resolve at 100%, at 70/30 (of 1001 ugnot, rounding to
  700/301), and at 0%
- Timeout refund, including late MarkDone being rejected and refund by
  a third party
- Done escrows refusing timeout refund
- Authorization for every role (payer / payee / arbiter / stranger)
- CreateEscrow validation: denom, send amount, addresses, title,
  deadline
- Render output and Markdown-injection sanitization

## Run it yourself

```sh
cd escrow
gno test .
```

Module: `gno.land/r/g15pxlypux50x4xqluvht8q5f7v4upkvwtrdqaw7/tavernescrow`

_TODO Fase 2: add the exact `gnokey maketx call` commands used against
the live Onyx realm, with the real realm path, once deployed._
