# bountypot

A coin escrow for bounty style quests, written as a Gno realm.

A poster opens a pot with a title, a reward per accepted finding and a deadline,
and escrows `ugnot` in the realm. Anyone can submit a finding by publishing a
hash of their write-up plus a URI where it can be read. The poster accepts
findings one at a time and the realm pays the hunter straight out of the escrow.
Whatever is left when the poster closes the pot goes back to the poster.

## Why

Bounties usually run on trust. The hunter sends a report and hopes to be paid,
the poster pays and hopes the report was real. bountypot removes the second half
of that: the money is already on chain, the payout rule is public, and the
poster cannot promise a reward it does not hold. It is deliberately small enough
to read in one sitting, which is the point for a tool other realms can import.

## What is on chain

- `Open(cur, title, reward, deadline) int` escrows the coins sent with the
  transaction and returns the pot id. The escrow becomes the pot's budget and
  the reward is checked against it.
- `Submit(cur, id, uri, hash) int` records a finding. Anyone may submit, more
  than once, until the deadline.
- `Accept(cur, id, index)` pays one finding. Only the poster can call it, and a
  finding can only be paid once.
- `Close(cur, id)` ends the pot and refunds the remaining escrow to the poster.
- `Render(path)` renders the pot list at `/r/.../bountypot` and a single pot at
  `/r/.../bountypot/1`, so the whole thing is usable from gnoweb.

Read only helpers used by tests and by other realms: `PotsCount`, `FindingsCount`,
`GetBudget`, `GetPaid`, `IsAccepted`, `GetHunter`.

## Safety notes

Three things are load bearing and are enforced in the code, not by convention.

1. **Pots do not share money.** Every payout is checked against that pot's own
   `Budget` and decremented in the same call. One pot running dry cannot touch
   another pot's escrow, and `Close` only ever refunds what is left of its own
   budget.
2. **Escrow accounting is not the realm balance.** The realm's `ugnot` balance
   is the sum of all budgets. A realm that trusted its balance instead would let
   a second pot spend the first pot's coins.
3. **Only a direct user call opens a pot.** `unsafe.OriginSend` describes a real
   receipt at this realm only when the caller is an externally owned account. An
   intermediate realm can attach coins to a transaction and spend the envelope
   somewhere else, which would leave this realm crediting an escrow it never
   received. `Open` therefore rejects anything that is not a user call.

A finding can be accepted after the deadline, as long as the poster has not
closed the pot: the deadline stops new findings, it does not erase work that
arrived in time.

## Running it

Tests are pure Gno and need no chain:

```
gno test .          # or: gno test -v .
```

The three tests cover the full happy path (open, escrow, submit, accept, payout
bookkeeping), the refund path on close, and the renderer.

To deploy on the Gno.land testnet:

```
gnokey maketx addpkg mykey \
  --pkgpath gno.land/r/<yourname>/bountypot \
  --pkgdir . \
  --deposit 100ugnot \
  --gas-fee 1gnot --gas-wanted 3000000 \
  --broadcast --chainid test13 --remote https://rpc.test13.testnets.gno.land:443
```

Then open a pot with a coin send, submit a finding from another account, and
watch it at `https://gno.land/r/<yourname>/bountypot`:

```
gnokey maketx call mykey --pkgpath gno.land/r/<yourname>/bountypot \
  --func Open --args "audit the tavern" --args 100000 \
  --args "<RFC3339 deadline>" --send 500000ugnot \
  --gas-fee 1gnot --gas-wanted 3000000 --broadcast \
  --chainid test13 --remote https://rpc.test13.testnets.gno.land:443
```

## What comes next

Milestones, partial payouts for multi step work, and a challenge window where a
rejected hunter can escalate to a second reviewer instead of arguing in a
Discord. None of it changes the escrow rule above, which is the part that has to
stay simple.
