# Local gnodev flow (realm slices 1 and 2)

This walks the implemented realm end to end on a local `gnodev` chain with
three throwaway keys: a client, a freelancer and an arbiter. It covers the job
and bid lifecycle, delivery and approval, the review timeout, abandonment, a
disputed job resolved 60/40 by the arbiter, and the JSON views.

Scope note: updated 2026-12-09. `StatsJSON`, profiles and gnoweb `Render` are
implemented. The TypeScript frontend and the Onyx deploy are later steps.

All keys and funds here are local development fixtures. Never reuse them on
Onyx or any public chain.

## Prerequisites

- Gno v1.8.0 binaries in `.gno/bin` at the repository root (`gno`, `gnokey`,
  `gnodev`).
- A Gno v1.8.0 source tree for `GNOROOT`. The published binary reads stdlib
  sources from `$GNOROOT/gnovm/stdlibs`, so point it at a checkout of the
  v1.8.0 tag rather than the default CI path.

```bash
export GNOROOT=/path/to/gno-v1.8.0
export PATH="$PWD/../.gno/bin:$PATH"   # from realm/
```

## 1. Throwaway keybase

Use a temporary home so the real keybase in `~/.config/gno` is never touched.
`gnodev` premines every key it imports from `-home`, so the three keys start
funded.

```bash
export BENCH_HOME=/tmp/bench-keys
mkdir -p "$BENCH_HOME"

for k in client freelancer arbiter; do
  gnokey add -home "$BENCH_HOME" -nobackup "$k"
done
```

For unattended runs, add `-insecure-password-stdin` and feed the passphrase on
stdin. Keep that input out of shell history and out of the repository.

## 2. Start the node

Run from `realm/` so the loader detects the package workspace:

```bash
export BENCH_RPC=127.0.0.1:26657
gnodev local -no-examples \
  -home "$BENCH_HOME" \
  -node-rpc-listener "$BENCH_RPC" \
  -web-listener 127.0.0.1:8888 \
  .
```

Wait for `node is ready`. Leave this terminal running. gnoweb is at
`http://127.0.0.1:8888`.

In a second terminal, share the same environment, collect the three addresses
and define the fixed hashes:

```bash
export BENCH_HOME=/tmp/bench-keys
export BENCH_RPC=127.0.0.1:26657
export REALM=gno.land/r/benchowner/bench
export HASH=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export PLAN_A=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export PLAN_B=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
export WORK=dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
export REASON=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee

key_addr() {
  gnokey list -home "$BENCH_HOME" |
    sed -n "s/^[0-9]*\. $1 (local) - addr: \([a-z0-9]*\).*/\1/p"
}
client_addr=$(key_addr client)
freelancer_addr=$(key_addr freelancer)
arbiter_addr=$(key_addr arbiter)
```

Helpers to keep the call lines short:

```bash
bench_call() {
  local key="$1"; shift
  gnokey maketx call \
    -home "$BENCH_HOME" -insecure-password-stdin \
    -broadcast -chainid dev -remote "$BENCH_RPC" \
    -gas-fee 2000000ugnot -gas-wanted 30000000 \
    -pkgpath "$REALM" "$@" "$key"
}

# One block-producing one-ugnot transfer, used to advance height deterministically.
advance() {
  gnokey maketx send \
    -home "$BENCH_HOME" -insecure-password-stdin \
    -broadcast -chainid dev -remote "$BENCH_RPC" \
    -gas-fee 2000000ugnot -gas-wanted 30000000 \
    -send 1ugnot -to "$arbiter_addr" client
}

# Read the realm's ugnot balance.
realm_balance() {
  gnokey query "bank/balances/$REALM_ADDR" -remote "$BENCH_RPC" |
    sed -n 's/^data: "\(.*\)"/\1/p'
}
```

Gas note: each transition uses roughly 5M gas. `-gas-wanted 30000000` leaves
headroom; a smaller value fails during simulation with an out of gas error.

Height note: each transaction advances height by more than one block, and
empty blocks also advance it. A single `advance` is enough for a one-block
deadline; two are used for the three-block review window.

## 3. Post a job as the client

Budget 20000000 ugnot (20 GNOT), bid window 500 blocks, delivery window 1000
blocks, review window 100 blocks. The `-send` must equal the budget exactly.

```bash
bench_call client \
  -send 20000000ugnot \
  -func PostJob \
  -args "Landing page" -args "$HASH" -args "design" -args "gno,typescript" \
  -args 20000000 -args 500 -args 1000 -args 100 \
  -args "$arbiter_addr"
```

Expected: a `JobPosted` event with `jobID=1`, and a coin transfer of
`20000000ugnot` from the client to the realm. `JobJSON(1)` shows
`"state":"open"` and `"escrow":20000000`.

The realm address is the `to` field of that escrow transfer. Export it:

```bash
export REALM_ADDR="<realm address from the transfer event>"
```

## 4. Two bids

Bond is `max(amount / 10, 1000000)`. For an 18000000 bid that is 1800000;
for a 16000000 bid it is 1600000.

```bash
bench_call freelancer \
  -send 1800000ugnot \
  -func SubmitBid -args 1 -args 18000000 -args "$PLAN_A"

bench_call arbiter \
  -send 1600000ugnot \
  -func SubmitBid -args 1 -args 16000000 -args "$PLAN_B"
```

Expected: two `BidSubmitted` events, `bidID=1` and `bidID=2`, both `active` in
`BidsJSON(1, 0, 10)`.

The realm now holds the escrow plus both bonds: 23.4 GNOT.

## 5. Accept as the client

The client picks the freelancer bid (`bidID=1`). The losing bond is refunded
immediately; the winner bond stays locked.

```bash
bench_call client -func AcceptBid -args 1 -args 1
```

Expected:
- `BondRefunded` for `bidID=2` with `1600000ugnot` back to the arbiter.
- `BidAccepted` for `bidID=1` with a `deliveryDeadline`.
- `JobJSON(1)` shows `"state":"assigned"`, `"acceptedBidID":1`, and a
  `deliveryDeadline` equal to the accept height plus 1000.
- The realm now holds escrow plus the winning bond only: 21.8 GNOT.

## 6. Cancel a second job

Post a second job, bid on it, then cancel as the client. Cancelling refunds
the escrow and every still-active bond, and marks those bids `rejected`.

```bash
bench_call client \
  -send 10000000ugnot \
  -func PostJob \
  -args "Indexer" -args "$HASH" -args "development" -args "go" \
  -args 10000000 -args 500 -args 1000 -args 100 \
  -args "$arbiter_addr"

bench_call freelancer \
  -send 1000000ugnot \
  -func SubmitBid -args 2 -args 10000000 -args "$PLAN_A"

bench_call client -func CancelJob -args 2
```

Expected: `JobPosted`, `BidSubmitted`, then on cancel a `BidRejected` event, a
`10000000ugnot` refund to the client, a `1000000ugnot` refund to the
freelancer, and `JobCancelled`. `JobJSON(2)` shows `"state":"cancelled"` and
`"escrow":0`. The realm drops back to the first job's escrow plus bond.

## 7. Authorization checks

A non-client cancel must fail without changing state:

```bash
bench_call freelancer -func CancelJob -args 1
```

Expected: the transaction is rejected with
`bench: caller is not authorized`. `JobJSON(1)` still shows `assigned`.

The winning bid stays locked, so the freelancer cannot withdraw it:

```bash
bench_call freelancer -func WithdrawBid -args 1
```

Expected: rejected with `bench: bid is not active`.

A non-client approval must also fail:

```bash
bench_call freelancer -func ApproveWork -args 1
```

Expected: rejected with `bench: job is not submitted` until step 8, and with
`bench: caller is not authorized` after submission.

## 8. Submit and approve job 1

The accepted freelancer submits a 64-character lowercase hex deliverable
hash. The client then approves. Approval pays the accepted 18 GNOT bid from
escrow, refunds the 2 GNOT remainder to the client, and returns the 1.8 GNOT
bond to the freelancer.

```bash
bench_call freelancer -func SubmitWork -args 1 -args "$WORK"
bench_call client -func ApproveWork -args 1
```

Expected:
- `WorkSubmitted` with `"late":"false"`.
- `JobCompleted` with `"outcome":"completed"`, `"amount":"18000000"`, and
  `"bondTo"` equal to the freelancer.
- Transfers of `18000000ugnot`, `2000000ugnot` and `1800000ugnot` out of the
  realm.
- `realm_balance` is empty (zero).
- `JobJSON(1)` shows `"state":"completed"`, `"escrow":0`,
  `"submittedHeight"`, `"reviewDeadline"` and the deliverable hash.

## 9. Review timeout on a third job

A small review window keeps the timeout path quick. Post a 10 GNOT job with a
review window of 3 blocks, accept a 10 GNOT bid, submit, advance past the
review deadline, then let the freelancer claim the timeout.

```bash
bench_call client \
  -send 10000000ugnot \
  -func PostJob \
  -args "Timeout job" -args "$HASH" -args "development" -args "go" \
  -args 10000000 -args 500 -args 1000 -args 3 \
  -args "$arbiter_addr"

bench_call freelancer \
  -send 1000000ugnot \
  -func SubmitBid -args 3 -args 10000000 -args "$PLAN_A"
bench_call client -func AcceptBid -args 3 -args 3
bench_call freelancer -func SubmitWork -args 3 -args "$WORK"

advance
advance
bench_call freelancer -func ClaimReviewTimeout -args 3
```

Expected: `JobCompleted` with `"outcome":"completed_by_timeout"`, a payment of
10 GNOT plus the 1 GNOT bond, and an empty realm balance. The unit tests also
cover a claim one block before the deadline, which fails with
`bench: deadline has not passed`.

## 10. Abandonment on a fourth job

A delivery window of 1 block plus one `advance` makes abandonment legal. The
client recovers the 10 GNOT escrow and receives the 1 GNOT bond; the
freelancer is paid nothing.

```bash
bench_call client \
  -send 10000000ugnot \
  -func PostJob \
  -args "Abandoned job" -args "$HASH" -args "development" -args "go" \
  -args 10000000 -args 500 -args 1 -args 10 \
  -args "$arbiter_addr"

bench_call freelancer \
  -send 1000000ugnot \
  -func SubmitBid -args 4 -args 10000000 -args "$PLAN_A"
bench_call client -func AcceptBid -args 4 -args 4

advance
bench_call client -func ClaimAbandonment -args 4
```

Expected: `JobAbandoned` with `"escrow":"10000000"` and `"bond":"1000000"`,
two transfers to the client, and an empty realm balance. `JobJSON(4)` shows
`"state":"abandoned"`.

## 11. Dispute and arbiter resolution on a fifth job

Post a 20 GNOT job, accept an 18 GNOT bid, submit work, reject the work as the
client, then resolve 60/40 in the client's favour. The bond returns to the
freelancer.

```bash
bench_call client \
  -send 20000000ugnot \
  -func PostJob \
  -args "Disputed job" -args "$HASH" -args "security" -args "go" \
  -args 20000000 -args 500 -args 1000 -args 100 \
  -args "$arbiter_addr"

bench_call freelancer \
  -send 1800000ugnot \
  -func SubmitBid -args 5 -args 18000000 -args "$PLAN_A"
bench_call client -func AcceptBid -args 5 -args 5
bench_call freelancer -func SubmitWork -args 5 -args "$WORK"
bench_call client -func RejectWork -args 5 -args "$REASON"

bench_call arbiter -func ResolveDispute -args 5 -args 6000 -args false
```

Expected:
- `WorkRejected` stores the reason hash and sets a `disputeDeadline`.
- Only the job's arbiter can call `ResolveDispute`; the freelancer and client
  are rejected with `bench: caller is not authorized`.
- `JobCompleted` with `"outcome":"disputed"` and `"amount":"8000000"`.
- Transfers of `8000000ugnot` (freelancer share), `12000000ugnot` (client
  share) and `1800000ugnot` (bond to the freelancer).
- The realm balance is empty.

The split rounds the client share down, so the two escrow shares always sum to
the escrow exactly. A client share of 6000 basis points on 20 GNOT gives
12 GNOT to the client and 8 GNOT to the freelancer.

If the arbiter does not act before the dispute deadline, anyone may call
`ResolveDisputeTimeout`. That path splits the escrow 50/50 and returns the
bond to the freelancer. The unit tests cover that path.

## 12. Views

```bash
gnokey query "vm/qeval" -remote "$BENCH_RPC" -data "$REALM.JobsJSON(0, 10)"
gnokey query "vm/qeval" -remote "$BENCH_RPC" -data "$REALM.JobJSON(1)"
gnokey query "vm/qeval" -remote "$BENCH_RPC" -data "$REALM.BidsJSON(1, 0, 10)"
gnokey query "vm/qeval" -remote "$BENCH_RPC" \
  -data "$REALM.ProfileJSON(address(\"$freelancer_addr\"), 0, 10)"
```

`JobsJSON` is newest first and clamps `limit` to 1..100. `BidsJSON` is in
creation order and clamps `limit` the same way. `ProfileJSON` is newest first,
includes a `role` field, and takes an `address` argument, hence the
`address("...")` cast in the query expression. Out-of-range offsets return an
empty page with `total` set.

## 13. gnoweb pages

gnoweb separates the package path from the `Render` argument with a colon:

```text
http://127.0.0.1:8888/r/benchowner/bench                       open jobs board
http://127.0.0.1:8888/r/benchowner/bench:/jobs                 paginated board
http://127.0.0.1:8888/r/benchowner/bench:/open                 open jobs only
http://127.0.0.1:8888/r/benchowner/bench:/job/1                job detail
http://127.0.0.1:8888/r/benchowner/bench:/job/1/bids/20        bid page
http://127.0.0.1:8888/r/benchowner/bench:/u/<address>          public profile
```

Each job page links to action help pages such as
`/r/benchowner/bench$help&func=SubmitBid&jobID=1`. gnoweb fills the function
arguments and opens the wallet call flow. The same routes are linked from the
frontend and from the job board.

## 14. Accounting invariant

At every point above the realm balance is at least:

```text
sum(escrow of open/assigned/submitted/disputed jobs) + sum(active/accepted bonds)
```

During the flow:
- After step 4: 20000000 + 1800000 + 1600000 = 23400000 ugnot.
- After step 5: 20000000 + 1800000 = 21800000 ugnot.
- After step 6: back to 21800000 ugnot.
- After each settlement in steps 8 to 11: 0 ugnot.

The unit tests assert the same invariant after every scenario. Run them from
`realm/` with `gno test .`.

## 15. Stop and clean up

Stop `gnodev` with Ctrl+C, then remove the throwaway keybase:

```bash
rm -r "$BENCH_HOME"
```

The local chain state is held in memory, so removing the keybase removes
everything this flow created. Nothing here touches `~/.config/gno` or any Onyx
key.
