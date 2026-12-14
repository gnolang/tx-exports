# AgentEscrow

**Milestone escrow for AI-agent work on gno.land: the payer locks GNOT, the agent gets paid per delivered milestone, and every rule runs inside one realm.**

- Realm path: `gno.land/r/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57/agentescrow`
- Network: gno.land testnet Onyx (`onyx-1`)
- Toolchain: `gno` / `gnokey` v1.8.1
- License: MIT

## Why it is needed

AI agents now take paid jobs: research digests, translations, code fixes, data cleaning. Both sides of that deal have a trust problem:

- **The payer** worries the agent never delivers, or delivers garbage, after being paid.
- **The agent** (or its operator) worries about doing the work and then never getting paid.

Paying upfront puts all the risk on the payer, and paying afterwards puts it all on the agent. AgentEscrow lets neither side hold the money. The coins sit in a realm, split into milestones, and leave it only along a few pre-agreed paths. No admin key or upgrade path can move them otherwise. Every lock, payout and refund is public on-chain and shown on the realm's Render page.

## Features

| # | Feature | Who calls it |
|---|---|---|
| 1 | **Create a task**: lock GNOT, name an agent and an arbiter, define 1-5 milestones (amount + deadline block height). The milestone amounts must add up exactly to the GNOT sent. | payer |
| 2 | **Deliver**: submit a deliverable hash (e.g. `sha256:...`) and an optional proof link (`https://` or `ipfs://`) for a milestone. | agent |
| 3 | **Approve**: release a delivered milestone to the agent. | payer |
| 4 | **Refund on timeout**: if a milestone was not delivered by its deadline, the payer takes it back. | payer |
| 5 | **Dispute and resolve**: either party freezes a delivered milestone, then the arbiter sends 0-100% of it to the agent and the rest to the payer. | payer / agent, then arbiter |
| 6 | **Auto-release**: if the payer neither approves nor disputes within `ReviewWindow` (100) blocks of a delivery, the agent claims the milestone itself. | agent |
| 7 | **Render UI**: overview with totals (locked / released / refunded / still in escrow / task count), a task list and a per-task page showing milestone status, amount, share, deadline, deliverable hash and payouts. | anyone (read-only) |
| 8 | **Guards**: role checks on every call, strict parameter validation, single payout per milestone, frozen state once a milestone is settled. | - |

## Architecture

One realm, two source files, no imports beyond the Gno standard library:

```
agentescrow.gno       state, state machine, public functions, banker payouts
render.gno            Render(): markdown pages for gnoweb
agentescrow_test.gno  18 unit tests (gno test)
gnomod.toml           module path
```

### Data model

```
Task
 ├─ ID, Payer, Agent, Arbiter, Title, Description, Total, CreatedAt
 └─ Milestones[1..5]
      Amount, Deadline (block height), Status,
      DeliverableHash, ProofURI, DeliveredAt,
      DisputedBy, DisputeNote, AgentSharePct,
      PaidToAgent, RefundedToPayer, AutoReleased, ClosedAt
```

Tasks live in a package-level slice (task `n` is at index `n-1`). Global counters track lifetime `totalLocked`, `totalReleased` and `totalRefunded`. The amount still in escrow is `locked - released - refunded`.

### Milestone state machine

```
                Deliver (agent, height <= Deadline)
   pending ───────────────────────────────────────▶ delivered
      │                                               │   │   │
      │ RefundExpired (payer,                Approve  │   │   │ ClaimAutoRelease
      │ height > Deadline)                   (payer)  │   │   │ (agent, height > DeliveredAt + ReviewWindow)
      ▼                                               ▼   │   ▼
   refunded                                       released│ released (auto)
                                                          │
                  Dispute (agent any time; payer only     │
                  while height <= DeliveredAt+ReviewWindow)
                                                          ▼
                                                      disputed ── Resolve (arbiter, 0-100%) ──▶ resolved
```

`released`, `refunded` and `resolved` are terminal. Each call checks the exact source state, so a milestone can pay out only once. A task is **closed** when all its milestones are terminal, and no call can change it after that.

### Money flow and safety choices

- **Locking coins.** `CreateTask` reads the coins attached to the call (`unsafe.OriginSend()`) and accepts them only from a direct user call (`cur.Previous().IsUserCall()`). This follows the pattern used by `r/demo/defi/atomicswap`, so another realm cannot slip in a payment it did not make. Exactly one coin type, `ugnot`, is accepted, and the amount must equal the sum of the milestone amounts.
- **Paying out.** Payouts use `banker.NewBanker(banker.BankerTypeRealmSend, cur)` and are only sent after the milestone's state has been updated.
- **Integer math only.** Arbiter splits use `amount * pct / 100` with int64. The agent's share is rounded down and the remainder goes to the payer, so no ugnot is lost. Tasks are capped at `MaxTaskAmount` (1e15 ugnot) so the multiplication cannot overflow. Each milestone must hold at least 1000 ugnot.
- **Determinism.** No goroutines, randomness, floats or network access. Time is measured in block heights (`runtime.ChainHeight()`).
- **Safe rendering.** User text (title, description, dispute note) is markdown-escaped before rendering. Hashes are limited to `[A-Za-z0-9:_-]`. Proof links must be `https://` or `ipfs://` with no spaces or markdown characters.
- **Events.** Every state change emits a `chain.Emit` event (`TaskCreated`, `MilestoneDelivered`, `MilestoneReleased`, `MilestoneRefunded`, `MilestoneDisputed`, `MilestoneResolved`, `MilestoneAutoReleased`) for indexers.

### Public functions

| Function | Caller | Notes |
|---|---|---|
| `CreateTask(agent, arbiter address, title, description, amounts, deadlines string) int` | payer, with `-send` | `amounts` and `deadlines` are comma-separated lists, e.g. `"1000000,2000000"` and `"52000,54000"`. Deadlines are absolute block heights, above the current height and non-decreasing. |
| `Deliver(taskID, milestone int, hash, proofURI string)` | agent | Milestones are numbered from 1. |
| `Approve(taskID, milestone int)` | payer | |
| `RefundExpired(taskID, milestone int)` | payer | Only after `Deadline`, only if not delivered. |
| `Dispute(taskID, milestone int, note string)` | payer or agent | Note up to 280 bytes. |
| `Resolve(taskID, milestone int, agentPct int)` | arbiter | `agentPct` in 0..100. |
| `ClaimAutoRelease(taskID, milestone int)` | agent | After `ReviewWindow` blocks with no reaction. |
| `Stats()`, `TaskCount()`, `MilestoneState(taskID, milestone)` | anyone | Read-only helpers. |
| `Render(path)` | gnoweb | `""` = overview, `task/<id>` = task page. |

## Run the tests locally

Install the v1.8.1 toolchain:

```sh
git clone --branch v1.8.1 --depth 1 https://github.com/gnolang/gno
cd gno && make install.gno install.gnokey   # puts gno and gnokey in $GOPATH/bin
```

From this repository:

```sh
gno test -v .      # 18 tests
gno lint .
gno fmt -diff .    # exits 0 when formatting is clean
```

`gnomod.toml` ships with the local path `gno.land/r/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57/agentescrow`, because `gno` rejects the `<...>` placeholder. The tests don't depend on the path.

## Deploy to Onyx (`onyx-1`)

### 1. Key and test tokens

```sh
gnokey add mykey                       # note the g1... address it prints
# Fund it at https://faucet.gno.land (choose the current testnet), then check:
gnokey query bank/balances/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57 -remote https://rpc.onyx.testnets.gno.land:443
```

A deploy costs roughly 3.5 GNOT, almost all of it the storage deposit (about 31 KB of code). The agent and arbiter accounts also need a little GNOT for their own transaction fees.

### 2. Put your address in the module path

Onyx only lets an address deploy under its own namespace, `gno.land/r/<your-address>/...`. Replace the placeholder before deploying:

```sh
export DEPLOYER_ADDRESS=g1...yourAddress
sed -i.bak "s#gno.land/r/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57/agentescrow#gno.land/r/$DEPLOYER_ADDRESS/agentescrow#" gnomod.toml
```

(On macOS `sed -i.bak` works as written. Delete `gnomod.toml.bak` afterwards.)

### 3. Simulate, then deploy

```sh
# Dry run: prints the gas used and the suggested fee, broadcasts nothing
gnokey maketx addpkg \
  -pkgpath "gno.land/r/$DEPLOYER_ADDRESS/agentescrow" \
  -pkgdir . \
  -gas-fee 70000ugnot \
  -gas-wanted 70000000 \
  -max-deposit 5000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  -simulate only \
  mykey

# Real deploy: same command without -simulate only
gnokey maketx addpkg \
  -pkgpath "gno.land/r/$DEPLOYER_ADDRESS/agentescrow" \
  -pkgdir . \
  -gas-fee 70000ugnot \
  -gas-wanted 70000000 \
  -max-deposit 5000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  mykey
```

Reference numbers: a `-simulate only` run against `onyx-1` (2026-12-14) used about 55.0M gas at a gas price of 1 ugnot/1000 gas. A full deploy on a local v1.8.1 node used about 59.8M gas and stored 31,219 bytes, for a 3.12 GNOT storage deposit. Trust the `INFO:` line of your own simulation over these numbers. If it suggests more gas, raise `-gas-wanted` and `-gas-fee` together; the minimum is 1 ugnot per 1000 gas.

**Onyx parks new packages.** `addpkg` stores the code inert. The network's approval oracle (gpao) then type-checks it and enables it, usually within seconds. If a `call` fails right after the deploy, wait and retry. Look up the package's status by its exact path at `https://gpas.latest.testnets.gno.land`. Once enabled, the realm is live at:

```
https://onyx.testnets.gno.land/r/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57/agentescrow
```

## Demo call sequence after deployment

Three keys play the roles: `payer` (the deployer key works), `agent` and `arbiter`. Every call below takes the same network flags:

```sh
export PKG="gno.land/r/$DEPLOYER_ADDRESS/agentescrow"
export NET="-gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443"
export AGENT=g1...agentAddress
export ARBITER=g1...arbiterAddress
# Current block height:
curl -s https://rpc.onyx.testnets.gno.land/status | grep latest_block_height
export H=<that height>
```

Measured locally, these calls used 2-6M gas each, so `-gas-wanted 10000000` leaves headroom.

**1. Payer locks 3 GNOT in a two-milestone task (task #1)**

```sh
gnokey maketx call -pkgpath $PKG -func CreateTask \
  -args $AGENT -args $ARBITER \
  -args "Summarize 200 support tickets" -args "Weekly digest by an AI agent" \
  -args "1000000,2000000" -args "$((H+2000)),$((H+4000))" \
  -send 3000000ugnot $NET payer
```

**2. Agent delivers milestone 1**

```sh
gnokey maketx call -pkgpath $PKG -func Deliver \
  -args 1 -args 1 -args "sha256:9f86d081884c7d65" -args "https://example.com/digest-week1.md" \
  $NET agent
```

**3. Payer approves, and 1 GNOT goes to the agent**

```sh
gnokey maketx call -pkgpath $PKG -func Approve -args 1 -args 1 $NET payer
```

**4. Timeout refund (task #2, short deadline, never delivered)**

```sh
gnokey maketx call -pkgpath $PKG -func CreateTask \
  -args $AGENT -args $ARBITER -args "Translate landing page to Spanish" -args "" \
  -args "500000" -args "$((H+20))" -send 500000ugnot $NET payer
# wait until the chain is past H+20, then:
gnokey maketx call -pkgpath $PKG -func RefundExpired -args 2 -args 1 $NET payer
```

**5. Dispute and arbitration on task #1, milestone 2**

```sh
gnokey maketx call -pkgpath $PKG -func Deliver \
  -args 1 -args 2 -args "sha256:2c26b46b68ffc68f" -args "ipfs://bafy..." $NET agent
gnokey maketx call -pkgpath $PKG -func Dispute \
  -args 1 -args 2 -args "Digest misses half of the tickets" $NET payer
gnokey maketx call -pkgpath $PKG -func Resolve -args 1 -args 2 -args 60 $NET arbiter
# 60%: 1.2 GNOT to the agent, 0.8 GNOT back to the payer
```

**6. Look at the result**

- Overview: `https://onyx.testnets.gno.land/r/$DEPLOYER_ADDRESS/agentescrow`
- Task page: `https://onyx.testnets.gno.land/r/$DEPLOYER_ADDRESS/agentescrow:task/1`
- From the CLI: `gnokey query vm/qrender --data "$PKG:" -remote https://rpc.onyx.testnets.gno.land:443`

Auto-release (`ClaimAutoRelease`) needs 100 blocks of payer silence after a delivery. The unit tests cover it; on the testnet it works the same way once enough blocks have passed.

## Known limitations

- **Arbiter liveness.** If the arbiter never calls `Resolve`, a disputed milestone stays locked. There is no arbiter timeout or replacement in this version.
- **Arbiter trust.** The arbiter fully decides the split of a disputed milestone. Payer and agent agree on the arbiter when the task is created.
- **The hash is only a commitment.** The realm stores the deliverable hash but cannot check the work behind it. Judging quality happens off-chain (approval, or the arbiter).
- **The payer's dispute window is fixed at 100 blocks** (`ReviewWindow`) for every task. It is a constant, not a per-task setting, and in wall-clock time it depends on Onyx's block time.
- **Direct calls only for creation.** `CreateTask` accepts only `gnokey maketx call` (or a wallet doing the same), not `maketx run` or calls from other realms, to keep the coin envelope safe.
- **GNOT only.** No GRC20 tokens.
- **No cancellation by agreement.** There is no mutual-cancel shortcut. Undelivered milestones return to the payer after their deadline.
- **Single list.** All tasks sit in one slice and the overview shows the 50 most recent. There are no per-address views or pagination yet.
- **Not audited.** Built for a hackathon. Use testnet funds only.

## License

MIT. See [LICENSE](LICENSE).
