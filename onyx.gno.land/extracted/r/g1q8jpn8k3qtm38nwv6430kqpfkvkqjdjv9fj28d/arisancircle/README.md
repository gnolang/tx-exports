# Arisan Circle

On-chain rotating savings circles (**arisan**) as a Gno realm for
[Gno.land](https://gno.land), built for the Gnome Tavern Hackathon
(DoraHacks, deadline 18 Dec 2026 08:00 WIB).

> **Status (12 Dec 2026): code complete, 14/14 unit tests pass, local
> `gnodev` render verified. NOT yet deployed to the Onyx testnet** — the
> deployer address below has 0 test-GNOT because the faucet claim needs a
> human hCaptcha step. See [Deployment](#deployment-onyx-testnet) for the
> exact remaining step. This README will be updated with the live realm
> link and tx hash once deployed; nothing here claims a deployment that
> has not happened.

## What is an arisan?

An arisan is a rotating savings club, common across Indonesia and in many
forms worldwide (ROSCA — rotating savings and credit association). A fixed
group contributes the same amount every round; each round the whole pot
goes to one member chosen by draw (*kocok arisan*); every member wins
exactly once. Early winners get an interest-free loan, late winners get a
forced-savings payout. Traditionally a trusted organizer holds the money
and runs the draw — Arisan Circle moves both jobs into realm code:

- **Custody:** contributions sit in the realm, never with the organizer.
- **Draw:** deterministic from a seed fixed when the circle starts, so the
  organizer cannot rig the order afterwards (see honesty note below).
- **Accounting:** members, who paid, winners and payouts are public on the
  realm's Render page.

## How it works

1. **Create** — `CreateCircle(name, contributionUgnot, maxMembers)`.
   The caller is organizer + first member. Contribution 0.001–1,000,000
   GNOT/round (1 GNOT = 1,000,000 ugnot), 2–50 members.
2. **Join** — `JoinCircle(id)` while the circle is open. No duplicates,
   no joining after start, no joining a full circle.
3. **Start** — organizer calls `StartCircle(id)` (needs ≥ 2 members).
   Membership locks and the draw seed is fixed from the final member
   list, circle name/id and start height.
4. **Contribute** — every member calls `Contribute(id)` each round with
   exactly the contribution attached (`-send 1000000ugnot` for 1 GNOT).
   Wrong amount, double payment, and non-member payment all revert.
5. **Draw** — once everyone has paid, anyone calls `DrawWinner(id)`.
   The winner is picked deterministically among members who have not won
   yet and is paid the full pot (`contribution × members`) immediately.
6. **Repeat** until every member has won once → circle `finished`.

**Default handling:** if a member stops paying mid-circle, the organizer
can `CancelCircle(id)`. Contributions paid into the current incomplete
round are refunded in full to their payers; completed rounds stand. A
fully-paid round cannot be cancelled — it must be drawn. Cancelling
before start is free (no funds held).

**Money-safety details**

- Payable entry points require a direct user call
  (`cur.Previous().IsUserCall()`) before reading `unsafe.OriginSend()`,
  so credited coins are coins the realm actually received (a
  `maketx run` script cannot fake a contribution).
- Non-payable entry points reject attached coins, so funds cannot be
  stranded in the realm by accident.
- `RealmBalance()` always equals the sum of contributions paid into
  incomplete rounds; tests assert this invariant through the lifecycle.

**Draw honesty note:** the draw is deterministic pseudo-randomness
(FNV-1a + xorshift over the seed fixed at start). The full winning order
is computable by anyone once a circle starts. That is a deliberate
trade-off for an arisan — the order is provably fixed and unriggable
after start, at the cost of the draw not being a surprise. It is **not**
a VRF and must not be reused for gambling where unpredictability matters.

## Architecture

Single realm package, no external dependencies beyond the Gno stdlib
(`chain`, `chain/banker`, `chain/runtime`, `chain/runtime/unsafe`).

| File | Contents |
|---|---|
| `arisancircle.gno` | Circle state machine, entry points, getters, draw, payouts/refunds via `chain/banker` |
| `render.gno` | `Render(path)` markdown pages: circle list (`""`) and per-circle detail (`circle/<id>`) with members / paid status / winners / payouts |
| `arisancircle_test.gno` | 14 unit tests: full lifecycle, validation, join/start/contribute/draw rules, cancel+refund, coin-rejection, multi-circle independence, Render, formatting |
| `gnomod.toml` | Module path `gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle` |

State is a slice of circle structs (members, per-round paid flags,
winners, payouts, seed) — linear scans are fine at ≤ 50 members and keep
persistence simple.

## Run locally

Install the Gno toolchain (official installer, prebuilt binaries):

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$HOME/.gno/bin:$PATH"
gno version   # v1.8.1 at time of writing
```

> **Stdlib gotcha:** the prebuilt `gno` binary looks for stdlib sources at
> its build-time path. Point `GNOROOT` at a checkout of the matching tag:
>
> ```sh
> git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git ~/.gno/src/gno
> export GNOROOT="$HOME/.gno/src/gno"
> ```

Run the tests:

```sh
cd arisan-circle
gno test . -v
# 14 tests, all PASS (verified 12 Dec 2026, gno v1.8.1)
```

Run a local devnet with the realm preloaded and open the web UI:

```sh
gnodev local .
# then open http://127.0.0.1:8888/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle
```

Use the Actions tab (or `gnokey maketx call` against `127.0.0.1:26657`,
chain `dev`) to create/join/start/contribute/draw. `gnodev` pre-funds
local accounts, so the full flow works offline.

Example calls with gnokey (local devnet shown; swap `-remote`/`-chainid`
for Onyx):

```sh
gnokey maketx call -pkgpath "gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle" \
  -func CreateCircle -args "Keluarga" -args 1000000 -args 5 \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid dev -remote 127.0.0.1:26657 <key>

gnokey maketx call -pkgpath "gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle" \
  -func Contribute -args 1 -send 1000000ugnot \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid dev -remote 127.0.0.1:26657 <key>
```

## Deployment (Onyx testnet)

Target: chain `onyx-1`, RPC `https://rpc.onyx.testnets.gno.land:443`,
realm path `gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle`,
live page after deploy:
`https://onyx.testnets.gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle`.

Deployer: throwaway testnet-only key `arisan-deployer`,
address `g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d`, balance **0 ugnot**
(verified 12 Dec 2026 via RPC `bank/balances/...`).

**Remaining human step (faucet hCaptcha — cannot be automated):**

1. Open <https://faucet.gno.land/>, choose the **Onyx Faucet** (`onyx-1`).
2. Enter address `g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d`, solve the
   hCaptcha, claim **100 GNOT** (smallest option is plenty: storage
   deposit for ~21 KB of source is ~2.1 GNOT, plus gas and demo funds).
3. Tell the builder it is funded. Then deploy is one command (simulate
   first, then broadcast):

```sh
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src/gno"
cd arisan-circle
# dry-run simulation
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle" \
  -pkgdir . -gas-fee 100000ugnot -gas-wanted 5000000 \
  -simulate only -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 arisan-deployer
# broadcast
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle" \
  -pkgdir . -gas-fee 100000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 arisan-deployer
```

Known environment caveat: from the build VM, `gnokey` cannot reach the
public RPC (its client ignores the egress proxy; TLS handshake fails),
while `curl` reaches the same RPC fine. If that persists at deploy time,
the signed deploy must run from a machine with direct internet (same
commands, key imported there) — or the VM's proxy handling must be fixed
first. This will be re-tested before broadcasting; no tx is sent blind.

If you deploy your own copy, update `RealmPath` in `arisancircle.gno`
and `module` in `gnomod.toml` to your address first.

## Limitations / roadmap

- Deterministic draw order is public after start (see honesty note);
  a commit-reveal or VRF draw is the obvious v2.
- No deadlines per round: a stalled round waits for the organizer to
  cancel+refund. Round deadlines with auto-refund would remove that trust.
- Organizer is trusted to cancel fairly (they cannot take funds — refunds
  go to payers — but they can grief by cancelling).
- Native GNOT only; GRC20 contributions are future work.

## License

MIT — see `LICENSE`.
