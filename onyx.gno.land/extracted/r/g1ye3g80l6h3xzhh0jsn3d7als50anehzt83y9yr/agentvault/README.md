# AgentVault

An on-chain **spending guard for AI agents** on Gno.land. Deploy an AgentVault realm, fund it, and hand its address to your AI agent. The agent can pay for APIs, compute, and services on-chain — but a `CapGuard` policy mathematically caps its blast radius.

**Live deployments**

- Testnet (onyx-1): `gno.land/r/<your-address>/agentvault`
- Mainnet (gnoland-1): `gno.land/r/<your-address>/agentvault`

## The problem

Giving an AI agent a wallet key means trusting it not to spiral — a prompt injection, a loop bug, or a hallucinated merchant can drain the wallet in seconds. AgentVault moves the guardrails on-chain, where the agent itself cannot change them.

## Design (first principles)

The contract is ~120 lines, zero external dependencies, native ugnot only:

| Mechanism | What it does |
| :--- | :--- |
| **O(1) continuous token bucket** | The daily budget refills linearly by the second (`capacity / 86400` per tick). No 24h-window boundary exploit (spending 100% at 23:59 and 100% at 00:01), no timestamp arrays, constant gas regardless of history. |
| **Per-tx hard cap** | A single transaction above `maxPerTx` aborts before any state changes. |
| **Kill switch** | `SetPaused(true)` freezes all agent spending in one call. |
| **Owner-only config** | Only the deployer can change limits, pause, or withdraw. The agent can never touch its own policy. |
| **`chain.Emit` audit trail** | Every spend, deposit, pause, and config change emits an on-chain event — zero state bloat, indexable by explorers. |
| **Checks-Effects-Interactions** | Limits are deducted *before* the transfer executes. |

The bucket fields (`capacity`, `available`, `lastUpdate`) merge per-tx rate limiting and the daily budget into two integers. Worst-case loss is exactly one bucket's capacity, even under total agent compromise.

## Functions

- `Configure(cur, agent, perTxLimit, dailyCap)` — owner binds the agent address and limits. Attach ugnot to fund the vault.
- `Deposit(cur)` — anyone can fund the vault by attaching ugnot to this call.
- `Spend(cur, to, amount, memo)` — agent-only. Validates against the bucket, transfers native ugnot, emits `AgentSpend`.
- `SetPaused(cur, state)` — owner kill switch.
- `Withdraw(cur, amount)` — owner pulls funds out at any time.
- `Render(cur, path)` — live on-chain dashboard: balance, agent status, remaining bucket. Viewable directly on gnoweb.

## Try it

```bash
# Run the unit tests locally (gno v1.9.0)
gno test -v .

# Configure the agent (1 GNOT max/tx, 5 GNOT daily bucket) and fund with 10 GNOT
gnokey maketx call \
  --pkgpath "gno.land/r/<your-address>/agentvault" \
  --func "Configure" \
  --args "<agent-address>" --args "1000000" --args "5000000" \
  --send "10000000ugnot" \
  --gas-fee 1000000ugnot --gas-wanted 2000000 \
  --chainid gnoland-1 --remote https://rpc.gno.land \
  --broadcast <your-key>

# Agent spends within limits
gnokey maketx call \
  --pkgpath "gno.land/r/<your-address>/agentvault" \
  --func "Spend" \
  --args "<vendor-address>" --args "250000" --args "api-credits" \
  --gas-fee 1000000ugnot --gas-wanted 2000000 \
  --chainid gnoland-1 --remote https://rpc.gno.land \
  --broadcast <agent-key>

# View the dashboard on gnoweb
# https://gno.land/r/<your-address>/agentvault
```

## Repository layout

```
agentvault/
├── gnomod.toml          # module path + gno version
├── agentvault.gno       # the realm (~120 lines)
└── agentvault_test.gno  # unit tests: auth, per-tx cap, bucket drain,
                         # linear refill, kill switch, withdraw, render
```

## Test coverage

- Owner-only authorization (Configure / SetPaused / Withdraw reject non-owners)
- Agent-only Spend (non-agents abort)
- Bucket drains to exactly 0 and blocks further spends
- Per-tx cap enforced even with a full bucket
- Linear time-based refill (rewind `lastUpdate`, spend resumes)
- Kill switch blocks spends; resume restores them
- Owner withdrawal
- Deposit with and without attached ugnot
- Render output integrity

## License

MIT
