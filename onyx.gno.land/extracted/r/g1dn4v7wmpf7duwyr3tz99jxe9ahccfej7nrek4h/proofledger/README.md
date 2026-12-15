# ProofLedger

**Client-countersigned work receipts for data freelancers — a Gno.land realm.**

Built for the **Gnome Tavern Hackathon** (DoraHacks × Gno.land), Onyx testnet (`onyx-1`).

> A freelancer's proof of work today is screenshots and platform-locked
> reviews. ProofLedger makes the proof itself on-chain, quantitative, and
> countersigned by the client who received the work.

## The problem

Freelance marketplaces own your reputation. Leave the platform and your
history stays behind; stay, and a single disputed order can bury years of
delivered work. Screenshots of dashboards and "trust me" testimonials prove
nothing — they are trivially faked and impossible to verify.

Data work has a second problem: quality is invisible. "I cleaned your data"
says nothing about how many rows were checked, how many faults were found,
or whether the totals actually reconciled.

## How ProofLedger works

1. **Register** — The worker calls `CreateReceipt` with the deliverable's
   fingerprint (a hash computed off-chain), the named client's address, and
   the quantitative quality checks that were run: rows checked, faults
   found, whether totals reconciled.
2. **Counter-sign** — Only that named client can `ApproveReceipt(id, rating)`
   or `DisputeReceipt(id, reason)`. Approval is the client's on-chain
   signature: *this deliverable, with this fingerprint, was received and
   accepted.*
3. **Dispute fairly** — A disputed receipt earns no score. The worker can
   `RespondToDispute` on the same permanent record; the client can then
   `ResolveDispute(id, rating)` after a fix. The dispute history is never
   erased.
4. **Silence can't erase work** — If the client does nothing for 14 days,
   the worker can `FinalizeReceipt`. It records delivered work but scores
   less than an approval and carries no rating: silence is weaker evidence
   than a signature.

## The score

Fixed in code, published on the realm's front page, recomputable by anyone
from the receipts themselves:

| Component | Points |
|---|---|
| Approved receipt | 100 |
| Finalized receipt (no counter-signature) | 60 |
| Unique client | 15 each, capped at 150 |
| Average rating | × 20 (max 100) |
| Rows checked | ÷ 1000, capped at 50 |
| Reconciled-totals receipt | 10 each, capped at 50 |
| Open dispute | −40 each |

Every farmable component is capped, and unique clients are weighted, so one
friendly address cannot manufacture a reputation.

## Design decisions

- **No coins held or moved.** This is a proof layer, not an escrow.
  Custody would add risk without adding proof.
- **Zero external dependencies.** Only the Gno standard library, so the
  realm deploys as a single `addpkg` transaction and cannot break because
  an upstream package changed.
- **Self-approval is structurally impossible.** Client must differ from
  worker; only the client can approve/dispute; every transition is one-way
  and checked for caller, status, and timing before state is touched.
  Double-approval, stranger approval, late dispute, and early finalize all
  panic with a specific reason (all covered by tests).
- **Injection-safe rendering.** All user text is length-capped and stripped
  of markdown/control characters, and bare-URL/@mention autolinking is
  defused before storage, so `Render()` output cannot be injected.
- **Deterministic leaderboard.** Total-order comparator (score → approved →
  address); no map-iteration order leaks into output.

Honest limitation: two colluding addresses can countersign fake work — true
of every reputation system. ProofLedger raises the cost (unique-client
weighting, caps, permanent dispute history) rather than pretending to
eliminate it.

## Functions

| Function | Who | What |
|---|---|---|
| `RegisterProfile(name, skills)` | worker | public name/skills for the leaderboard |
| `CreateReceipt(client, title, kind, fingerprint, summary, rowsChecked, faultsFound, totalsReconciled)` | worker | register a deliverable; returns receipt ID |
| `ApproveReceipt(id, rating)` | named client | counter-sign, rating 1–5 |
| `DisputeReceipt(id, reason)` | named client | contest within 14 days |
| `RespondToDispute(id, response)` | worker | reply on the permanent record |
| `ResolveDispute(id, rating)` | named client | accept after a fix |
| `FinalizeReceipt(id)` | worker | close after 14 days of client silence |
| `ScoreOf(addr)` / `ProfileOf(addr)` / `GetReceipt(id)` | anyone | read-only views |
| `Render(path)` | anyone | `""` leaderboard, `receipt/{id}`, `worker/{addr}` |

Kinds: `data-cleaning`, `invoice-extraction`, `sql-report`, `dashboard`,
`chatbot`, `automation`, `other`.

## Run it locally

Requires the Gno toolchain (developed against **gno v1.9.0**; the realm
uses the current `cur realm` API) and a Gno source tree for the standard
library (`GNOROOT`).

```bash
export GNOROOT=/path/to/gno-source
gno fmt -w .
gno lint .
gno test -v .     # 11 tests: happy paths + every failure path
```

## Deploy to Onyx testnet

Realm path: `gno.land/r/g1dn4v7wmpf7duwyr3tz99jxe9ahccfej7nrek4h/proofledger`
Live link (after deploy): https://onyx.testnets.gno.land/r/g1dn4v7wmpf7duwyr3tz99jxe9ahccfej7nrek4h/proofledger

1. Fund the deployer address from https://faucet.gno.land (Onyx, 100 GNOT
   per claim; hCaptcha — a human step). Deploy + storage deposit needs
   well under 1 GNOT.
2. Run `./deploy.sh` (see script header for the proxy note if your network
   requires an egress proxy), or directly:

```bash
gnokey maketx addpkg \
  -pkgpath gno.land/r/g1dn4v7wmpf7duwyr3tz99jxe9ahccfej7nrek4h/proofledger \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 50000000 \
  -broadcast -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  proofledger-deploy
```

3. Seed demo data with `seed.sh` (registers a profile and two receipts,
   approves one from a second demo key) so the leaderboard is alive for
   judges. Demo data is labelled as demo in the receipt titles.

## Roadmap (retention phase)

- Per-kind leaderboards (best invoice-extraction record, best SQL record…)
- Client-side "verified hirer" badges from countersignature history
- Optional escrow companion realm that releases payment on `ApproveReceipt`
- Mainnet deployment once Onyx usage proves the score formula

## License

MIT. Built with AI assistance under the submitter's direction; every line
reviewed and tested before submission.
