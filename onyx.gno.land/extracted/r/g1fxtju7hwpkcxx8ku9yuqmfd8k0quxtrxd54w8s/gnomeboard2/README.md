# Gnome Board — on-chain bounty board with GNOT escrow

Post a task, lock its bounty in escrow, get the work done. Built for the
**Gnome Tavern Hackathon** (Gno.land, Dec 2026) on the **Onyx testnet**
(chain `onyx-1`).

> **Live deployment:** `gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2`
> (Onyx testnet) — browse it at
> `https://latest.testnets.gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2`
> *(v1 at `.../gnomeboard` is superseded: its "How to use" box showed
> `--gas-fee 1ugnot --gas-wanted 2000000`, which fails on-chain. v2 fixes
> the example to `--gas-fee 7000ugnot --gas-wanted 7000000` — verified
> working by running the exact example end to end.)*

## What it is

A realm where anyone can post a task with a GNOT bounty held in escrow by
the realm itself. Another user claims the task, submits proof of the work
(text and/or a URL), and the poster releases the escrow on acceptance.
If the poster goes silent, the claimant can take the bounty after a 24h
review period. If the work never arrives, the poster cancels for a full
refund.

No separate frontend, no backend server: the board *is* the `Render()`
page, and every rule is readable Gno that anyone can audit on-chain.

## Flow

```
Post (attach bounty) -> Claim -> SubmitProof -> Release (poster pays claimant)
                                       \-> ClaimTimeout (poster silent 24h)
Post -> Cancel (unclaimed, or claimed but no proof by deadline -> refund)
```

## Rules (enforced on-chain)

| Rule | Detail |
|---|---|
| Bounty | Exactly one `ugnot` payment, minimum **1 GNOT** (1,000,000 ugnot). The realm verifies the coins actually landed before recording the task; a failed `Post` reverts the whole transaction, so the bounty never gets stuck. |
| Work window | Poster sets 1–720 hours (30 days). Deadlines use on-chain block time. |
| Claim | One claimant per task; the poster cannot claim their own task; only before the deadline. |
| Proof | Claimant only, 1–2000 chars, before the deadline. |
| Release | Poster only; works on claimed tasks (accepted without proof) and submitted tasks. Pays the claimant. |
| ClaimTimeout | After proof is submitted and **24h** pass with no release, *anyone* may call it — the money always goes to the claimant, never to the caller. |
| Cancel | Poster only. Open tasks: instant full refund. Claimed tasks with no proof after the deadline: full refund. Submitted tasks cannot be cancelled — the poster must release or let the review period run out. |
| Money destinations | The bounty is only ever paid to the claimant or refunded to the poster. No other destination exists in the code. No fees are taken. |

## Functions

| Function | Who | What |
|---|---|---|
| `Post(title, details, durationHours) int` | anyone (+ bounty) | Create a task, returns its id |
| `Claim(id)` | anyone except poster | Take an open task |
| `SubmitProof(id, proof)` | claimant | Record proof of work |
| `Release(id)` | poster | Accept work, pay claimant |
| `ClaimTimeout(id)` | anyone | Pay claimant after 24h of poster silence |
| `Cancel(id)` | poster | Refund bounty, close task |
| `Count() / OpenCount() / EscrowTotal()` | anyone | Board stats |
| `Status(id) / Bounty(id) / Task(id)` | anyone | Read one task |
| `MinBounty() / ReviewPeriodHours() / MaxDurationHours()` | anyone | Board constants |
| `Render(path)` | gnoweb | The board page / task page |

## Try it (Onyx testnet)

Get test GNOT from the faucet: https://faucet.gno.land/ (Onyx Faucet,
100 GNOT per claim). Then, with `gnokey`:

```sh
# Post a task with a 5 GNOT bounty, 48h window
gnokey maketx call -pkgpath "gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2" \
  -func Post -args "Fix the docs" -args "See issue #1" -args 48 \
  -send 5000000ugnot -gas-fee 7000ugnot -gas-wanted 7000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443

# Work it
gnokey maketx call -pkgpath "gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2" \
  -func Claim -args 1 -gas-fee 7000ugnot -gas-wanted 7000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443
gnokey maketx call -pkgpath "..." -func SubmitProof -args 1 -args "done: https://example.com/pr/1" ...
gnokey maketx call -pkgpath "..." -func Release -args 1 ...   # as the poster
```

Read-only calls need no key:

```sh
gnokey query vm/qeval -remote "https://rpc.onyx.testnets.gno.land:443" \
  -data "gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2.Render(\"\")"
```

## Tests

19 unit tests, all passing, covering the full lifecycle plus edge cases
(double claim, wrong caller, zero/wrong-denom payment, bad input, late
claim/proof, early timeout, cancel rules, escrow accounting, Render).

```sh
# Needs the Gno toolchain (gno v1.8.0) and the standard library sources.
# On a normal machine, gno.land/p/... imports resolve from the chain.
gno test ./... -v
```

## Security notes

- Payment verification pairs `unsafe.OriginSend()` with a direct-user-call
  check *and* a realm-balance check, following the pattern used by
  `gno.land/r/demo/defi/atomicswap` and the `agentbook` realm: a phantom
  payment from an intermediate realm cannot drain pre-existing escrow.
- Every payout re-checks the realm balance before sending; insufficient
  escrow panics and reverts the transaction.
- `Render()` never writes state and never echoes the raw URL path back.
- No admin, no upgrade path, no fee extraction: the deployer cannot touch
  escrowed funds. The only way money moves is the documented flow above.

## Status

- [x] Realm written (~500 lines) + 19/19 tests passing (`gno test`)
- [x] `gno fmt` / `gno lint` clean
- [ ] Deploy to Onyx testnet — **blocked on faucet funding**: the deployer
  key needs test GNOT and the faucet requires an hCaptcha solve in a
  browser (see `notes/` in the hackathon workspace)
- [ ] Live demo walkthrough on gnoweb + demo video

## What ships next (retention story)

Disputes (either side can open one, community vote), milestone payouts
(split a bounty across check-ins), and a lightweight reputation score
(completed tasks per address) — all build on the escrow core without
changing the money rules.

## Disclosure

This entry was built with AI assistance (Muse, an AI agent) under the
direction of the submitter, and every line was reviewed and tested before
submission. The code, tests, and deployment are original work for this
hackathon; the escrow patterns follow the public Gno examples
(`atomicswap`, `agentbook`) cited above. The old gno.land bounty program
that closed to AI submissions in Feb 2026 was a different program; this
entry is submitted to the Gnome Tavern Hackathon, whose rules allow
AI-built entries.

## License

MIT — see `LICENSE`.
