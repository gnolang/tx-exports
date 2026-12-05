# Dead Man's Switch

> An inheritance vault on Gno.land. Keep checking in, and your money stays yours.
> Stop checking in, and it goes to the people you named — not to the void.

**Status:** under construction · [Build plan](docs/PLAN.md) · Gnome Tavern Hackathon 2026

## What it does

Most crypto inheritance solutions are a spreadsheet and a prayer. Dead Man's Switch
makes the promise enforceable by the chain:

1. **You create a vault** and fund it with GNOT (and one GRC20 token).
2. **You check in** — a heartbeat transaction every check-in period (default 90 days).
3. **Miss the window** and the vault enters a grace period (default 14 days), then
   opens to the heirs you registered.
4. **Guardians can confirm** your death during grace — a quorum shortens the clock.
   They can never move a coin.
5. **Heirs claim** their fixed shares during the claim window. Shares nobody claimed
   don't disappear — the window rolls forward.

## Why it's not just a timeout

- The owner can always revive or withdraw while alive — one transaction.
- Guardians attest, they don't control: no guardian can claim, redirect or hold funds.
- Heirs are fixed at registration with fixed shares — a heir can't front-run another.
- Every state transition has a rejection test.

## Repository

| Path | What it is |
|---|---|
| `vault.gno` | The state machine: ping, grace, revive, cancel |
| `heirs.gno` | Beneficiary registry and share arithmetic |
| `guardians.gno` | Guardian quorum attestation |
| `funds.gno` | GNOT + GRC20 custody, deposits, claims |
| `render.gno` | The gnoweb dashboard (`Render()`) |
| `docs/PLAN.md` | Build plan and scope decisions |
| `docs/THREAT-MODEL.md` | Who can do what, and why they can't do worse |

## Development

```sh
gnodev .            # local chain + gnoweb at localhost:8888
```

## License

MIT
