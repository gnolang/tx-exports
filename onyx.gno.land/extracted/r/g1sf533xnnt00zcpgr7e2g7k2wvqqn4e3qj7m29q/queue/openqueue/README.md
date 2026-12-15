# OpenQueue

A public, transparent first-come first-served queue that lives entirely
in a Gno realm on Gno.land. Built for the Gnome Tavern hackathon.

Use cases: small-event check-in lines, community service slots, DAO
proposal / manual-review queues — anywhere the order must be public
and provably un-rearranged, without trusting a private database.

## How it works

1. A user calls `Join(name, note)` and gets a ticket and a position.
2. Anyone can see the live queue and positions via `Render` (gnoweb)
   or `PositionOf(addr)`.
3. A user who no longer wants to wait calls `Cancel()`.
4. The admin calls `ProcessNext()` to serve the front of the queue.
5. Every state change is an on-chain transaction, so anyone can audit
   exactly what happened and in what order.

## Permissions (trust model)

- **Anyone**: `Join`, `Cancel` (own entry only), and the read-only
  queries `PositionOf`, `QueueLength`, `ServedCount`, `Admin`,
  `PendingAdmin`, `Render`.
- **Admin only**: `ProcessNext` (serve the front), `Remove(addr)`
  (drop a specific entry, e.g. a no-show), `TransferAdmin(newAdmin)`
  (nominate the next admin).
- The admin **cannot** insert entries or reorder the queue, and cannot
  act quietly: removals are public on-chain transactions. The admin
  **can** remove any entry — that is an explicit design power, not a
  hidden one.
- Admin handover is two-step: `TransferAdmin` only nominates;
  rights move when the nominee calls `AcceptAdmin()`, proving they
  control the key. A mistyped address can never lock the queue.
- Caller identity is the immediate (previous-realm) caller, never the
  origin caller, so an intermediate realm cannot borrow admin rights.

## Limits and known trade-offs

- One place per **address**, not per person: someone controlling many
  wallets can hold many places (Sybil). The admin can `Remove` abusive
  entries one by one. This is inherent to a permissionless queue.
- Queue capacity: 500 entries. Name ≤ 40 **bytes**, note ≤ 140
  **bytes** (UTF-8; a Chinese character is 3 bytes).
- Names/notes must not contain `|`, newlines, or control / bidi /
  zero-width characters; Markdown metacharacters are escaped in
  `Render`, so entries always display as plain text.
- No coins: the realm has no logic to receive, hold, or send coins,
  and mutating calls that attach coins are rejected.
- If the admin loses their key, the queue can still be joined and
  cancelled but cannot advance. There is no recovery mechanism.

## Functions

- `Join(name, note)` — join the back of the queue, returns position
- `Cancel()` — leave the queue (may rejoin later)
- `PositionOf(addr)` — 1-based position, 0 if not in line
- `QueueLength()` / `ServedCount()` / `Admin()` / `PendingAdmin()`
- `ProcessNext()` — admin only, serve the front of the queue
- `Remove(addr)` — admin only, drop a specific entry
- `TransferAdmin(newAdmin)` — admin only, nominate next admin
- `AcceptAdmin()` — nominee only, complete the handover
- `Render(path)` — live queue table on gnoweb

## Try it (Onyx testnet)

Realm: `gno.land/r/g1sf533xnnt00zcpgr7e2g7k2wvqqn4e3qj7m29q/queue/openqueue`
Live: https://onyx.testnets.gno.land/r/g1sf533xnnt00zcpgr7e2g7k2wvqqn4e3qj7m29q/queue/openqueue

```sh
# Join the queue
gnokey maketx call -pkgpath "gno.land/r/g1sf533xnnt00zcpgr7e2g7k2wvqqn4e3qj7m29q/queue/openqueue" \
  -func Join -args "Alice" -args "window seat" \
  -gas-fee 10000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# Check a position / leave the queue: same command with
# -func PositionOf -args "<address>"  (query)  or  -func Cancel
```

## Status

Deployed on Onyx testnet (`onyx-1`) as `openqueue2` (the reviewed,
hardened version; the earlier `openqueue` deployment is superseded —
Gno realms are immutable, so fixes ship at a new path). Admin is currently the deployer
address above. Mainnet deployment is pending the Gnome Tavern free
mainnet GNOT screening (zero-cost, no coins purchased); this is a
testnet deployment, not mainnet, and the code has had a pre-submission
review by three independent AI reviewers — not a third-party security
audit.

Tests: `gno test` 9/9 PASS (join/position/cancel, admin-only
processing, validation, render, remove permissions, two-step admin
transfer, FIFO order and rejoin, Markdown escaping, control-character
rejection, queue capacity), re-verified 2026-12-15.
