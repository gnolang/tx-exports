# PinjamKit — community tool lending on Gno.land

PinjamKit is a peer-to-peer equipment lending library implemented as a single
Gno realm. A community member lists a physical tool — a drill, a projector, a
tent — with a refundable deposit and a daily fee in ugnot. A borrower locks
deposit + fee in the realm, takes the tool off-chain, and marks the return
with a hash of the return-condition evidence. The realm then settles the
money exactly:

- **Clean return** → borrower is refunded the full deposit, owner earns the fee.
- **Late return** → each started late day deducts one daily fee from the deposit.
- **Damage** → the owner claims up to the deposit; the borrower can accept, or
  a neutral inspector named at listing time assesses an amount up to the claim.
- **Never returned** → after the due date plus a 7-day grace period, the owner
  forfeits the deposit + fee and the item is marked lost forever.

The realm never judges the physical world. Condition hashes (SHA-256 of a
photo set, for example), the inspector, and the parties' own confirmation are
the evidence layer. What the realm guarantees is the accounting: every ugnot
it holds is exactly one active loan's deposit + prepaid fee, deductions are
capped at the deposit, and every settlement pays out deposit + fee in full,
split between owner and borrower. `HeldUgnot()` exposes that liability so
anyone can audit it against the realm's bank balance.

Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land). Target network:
Gno.land testnet Onyx (`onyx-1`).

## Status

- Realm implemented: listing, terms update, retire, borrow with exact-payment
  escrow, return marking, clean/late/damage settlement, inspector dispute
  resolution, overdue forfeit, per-address lending history, gnoweb `Render`.
- Tests: **13/13 passing** (`gno test -v .`), `gno lint` clean, Gno v1.8.1.
- Deployment to Onyx: pending faucet funding of the deployer key (the faucet
  requires a browser captcha step). See `docs/DEPLOY.md`.

## How it works

| Function | Who | What |
| --- | --- | --- |
| `RegisterItem(name, category, conditionHash, deposit, dailyFee, maxDays, inspector)` | owner | Lists a tool. `conditionHash` is sha256 hex of condition evidence. Inspector must differ from owner. |
| `UpdateTerms(id, deposit, dailyFee, maxDays, inspector)` | owner | Changes terms while available. Active loan terms never change. |
| `RetireItem(id)` | owner | Removes an available item from lending. |
| `Borrow(id, days)` | borrower | Payable. Attach exactly `Quote(id, days)` ugnot as one coin (`-send`). Direct user call only. Owner and inspector cannot borrow. |
| `MarkReturned(id, returnHash)` | borrower | Records the physical return + evidence hash. Stops the late-fee clock. |
| `ConfirmReturn(id, damageClaim)` | owner | `0` settles now (minus late fee). `>0` opens a damage dispute. |
| `AcceptDamage(id)` | borrower | Settles the dispute at the claimed amount. |
| `ResolveDamage(id, damage)` | inspector | Settles at an assessed amount, `0..claim`. |
| `ForfeitOverdue(id)` | owner | After due + 7 days unreturned: owner receives deposit + fee. |
| `Quote(id, days)` | anyone | `(total, deposit, fee)` to attach to `Borrow`. |
| `IsAvailable(id)`, `ItemSummary(id)`, `HeldUgnot()`, `HistoryOf(addr)` | anyone / other realms | Read-only queries. `HistoryOf` returns borrows, completed, late returns, total late days, damage cases, lost items, lent out. |

Amounts are ugnot (1 GNOT = 1,000,000 ugnot). Example: a drill listed with a
5 GNOT deposit and 0.1 GNOT/day fee, borrowed for 3 days, locks
5,300,000 ugnot. Returned clean on time, the borrower gets 5,000,000 back
and the owner earns 300,000. Returned 2 started days late, the refund is
4,800,000 and the owner earns 500,000.

## Payment safety

`Borrow` is the only payable entry point. It requires a direct user call
(`cur.Previous().IsUserCall()`) before reading `unsafe.OriginSend()`, so the
coins checked are the coins that actually landed at this realm — an
intermediary realm cannot fake the envelope. The envelope must be exactly one
ugnot coin equal to deposit + fee; under- and overpayment are rejected, never
partially kept. Non-payable entry points reject attached coins so nothing can
be stranded. Payouts use a `BankerTypeRealmSend` banker, which can only spend
this realm's own coins, and state is cleared before any coin moves
(checks-effects-interactions).

## Run the tests

Requires the Gno toolchain v1.8.1 and a Gno source tree for `GNOROOT`
(the prebuilt binary's compiled-in `GNOROOT` does not exist on most machines):

```sh
# toolchain: https://docs.gno.land/builders/install/
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git
export GNOROOT=$PWD/gno
gno fmt -w ./...
gno lint .
gno test -v .   # 13 tests
```

## Deploy to Onyx testnet

See `docs/DEPLOY.md` for the full runbook. Short version: fund a key from
https://faucet.gno.land (pick Onyx), set the module path in `gnomod.toml` to
`gno.land/r/<your-g1-address>/pinjamkit`, then `gnokey maketx addpkg` against
`https://rpc.onyx.testnets.gno.land:443` with `-chainid onyx-1`. Then run
`scripts/demo.sh` for the register → borrow → return → confirm flow.

## Honest limitations

- The realm cannot see the physical tool. A borrower who marks a return
  without returning, or an owner who claims false damage, is checked only by
  the inspector and the evidence hashes — choose inspectors both sides trust.
- If the inspector disappears during a dispute, the deposit stays locked
  until the borrower accepts the claim. There is no timeout override in v1;
  a dispute deadline with a default split is the first planned hardening.
- One active loan per item; no reservations or waitlist in v1.
- Native ugnot only; no GRC20 deposits.

## License

MIT — see `LICENSE`.
