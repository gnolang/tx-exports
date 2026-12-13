# GnoSec — On-Chain Audit-Finding Board for Gno Realms

**Status: scaffold — code + unit tests complete, NOT yet deployed, NOT yet submitted.**
Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land). Target network: testnet only (Onyx, `onyx-1`).

A public board where anyone can post an audit finding against a Gno realm — title,
severity, affected realm, description — and the reporter can move it through its
lifecycle on-chain: `open → acknowledged → fixed` (or `dismissed`). Every finding,
every status change, is checkable on-chain. No coin custody: v1 never holds or
moves GNOT.

## The problem

Gno realms are immutable and public, but audit findings about them live in
Discord threads, DMs, and screenshots. When a finding is fixed, there is no
public record tying the fix to the original report. GnoSec puts the finding
itself on-chain, next to the code it is about.

## What it does

| Function | What happens |
|---|---|
| `PostFinding(realmPath, title, severity, description)` | Records a finding, returns its ID. Severity must be `Critical`, `High`, `Medium`, `Low` or `Info`. |
| `Acknowledge(id)` | Marks a finding `acknowledged` (someone has seen it). |
| `MarkFixed(id)` | Marks a finding `fixed`. Reporter only. |
| `Dismiss(id)` | Marks a finding `dismissed` (not valid / won't fix). Reporter only. |
| `GetFinding(id)` | Returns one finding. |
| `ListFindings()` | Returns all findings, oldest first. |
| `CountBySeverity(severity)` | How many findings carry a severity. |
| `CountByStatus(status)` | How many findings carry a status. |
| `Render(path)` | gnoweb page: the board, with severity badges. |

## Try it locally (5 minutes)

Requires the Gno toolchain (v1.8.0). See `DEPLOY.md` for install.

```bash
gno test -v .   # unit tests — must be green before any deploy
gnodev .        # local devnet on http://localhost:8888, hot reload
```

Then open the realm page and use the Actions tab, or call from the CLI:

```bash
gnokey maketx call -pkgpath "gno.land/r/<YOUR-G1-ADDRESS>/gnosec" \
  -func PostFinding -args "gno.land/r/alice/demo" -args "Reentrancy in Withdraw" \
  -args "High" -args "Withdraw updates the balance after the external call." \
  -gas-fee 2000000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

## Deploy to Onyx testnet

Full commands in `DEPLOY.md`. Short version: set the module path to your own
`g1…` address, fund the deploy key from the Onyx faucet, simulate gas first
(the fee you offer is deducted in full and never refunded), then
`gnokey maketx addpkg -broadcast`.

## Honest limitations (v1)

- **Auth is reporter-based, not realm-owner-based.** Anyone can `Acknowledge` a
  finding; only the reporter can `MarkFixed`/`Dismiss`. A future version would
  let the realm owner acknowledge via an admin list on the realm.
- **No coin custody, no bounties in-realm.** Paying for findings is deliberately
  out of scope for v1 — that is a different product (and a bigger audit surface).
- **No edit/delete.** Findings are append-only; a wrong finding is `dismissed`,
  never erased. That is a feature for an audit trail.
- **No timestamps.** v1 does not record block height/time; ordering is by ID.

## Files

```
gnomod.toml       module gno.land/r/<YOUR-G1-ADDRESS>/gnosec
gnosec.gno        realm logic + storage
render.gno        gnoweb page
gnosec_test.gno   unit tests (run with `gno test -v .`)
DEPLOY.md         toolchain, local test, Onyx deploy commands
VIDEO-PLAN.md     2-minute demo video outline
```

## License

MIT.
