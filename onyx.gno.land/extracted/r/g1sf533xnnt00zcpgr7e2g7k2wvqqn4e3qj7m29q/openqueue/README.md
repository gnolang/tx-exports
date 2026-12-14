# OpenQueue

A public, transparent first-come first-served queue that lives entirely
in a Gno realm on Gno.land. Built for the Gnome Tavern hackathon.

Anyone can join the queue with a display name, see their position, and
cancel. The admin processes the next person in line. Every state change
is an on-chain transaction, so the order can never be quietly
rearranged. No coins are held, moved, or accepted.

## Functions

- `Join(name, note)` — join the back of the queue, returns your position
- `Cancel()` — leave the queue
- `PositionOf(addr)` — 1-based position, 0 if not in line
- `ProcessNext()` — admin only, serve the front of the queue
- `Remove(addr)` — admin only, drop a no-show
- `TransferAdmin(newAdmin)` — admin only
- `Render(path)` — live queue table on gnoweb

## Status

Skeleton with tests (join/position/cancel, admin-only processing,
input validation, render). Deployment to Onyx testnet (`onyx-1`)
pending testnet funding of the deployer key.
