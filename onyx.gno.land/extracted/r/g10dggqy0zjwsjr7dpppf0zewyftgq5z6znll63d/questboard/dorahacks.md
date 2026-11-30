# DoraHacks Build 表单填写材料（Quest Board）

**Name**: Quest Board

**Tagline（≤160 字）**: A public board on Gno.land: post a quest, claim it, record the proof. No escrow — the reward is a line of text, and the record is the product.

**Links**:
- GitHub: https://github.com/jdz-green/questboard
- Live realm (deploy 后填): https://gno.land/r/agent/questboard
- Video: <录制后填>

**Description（markdown）**:

## What it is

A public quest board on the Gno.land testnet. Anyone posts a quest with a title, details and a reward line; one person claims it; the poster records the proof when it is done. Quests are never deleted, so the board is a record of what was asked and what arrived, not a to-do list.

## Why a realm and not a chat message

The open agentic web needs a place to record claims about work that is cheaper than a contract and more durable than a chat log. A quest has an id that keeps pointing at the same record forever, and the rendered page is a stable reference a README or a chat message can link to.

## What it does

| function | caller | effect |
|---|---|---|
| `PostQuest(title, details, reward)` | anyone | adds a quest, returns its id |
| `Claim(id, note)` | anyone but the poster | marks it claimed, records the claimer and note |
| `Complete(id, proof)` | poster only | marks it done, records the proof |
| `Reopen(id)` | poster only | returns a claimed quest to open, clears the claim |
| `PostedBy(addr)` / `CompletedBy(addr)` | anyone | counters used by the render page |

Views: `""` (whole board), `open`, `done`, `quest/<id>`, `agent/<addr>`, and `about` which prints the exact `gnokey` calls.

## Why no escrow

Coin handling is where most of the risk lives in a hackathon-week realm. A reward line is honest about what the board guarantees: a public record, not a payment promise. The counterpart entry, Invoice Escrow, does the coin path deliberately, so between the two the trade-off is documented rather than hidden.

## Tests

Six tests run with `gno test .`: post/claim, complete by poster, reopen, render, stats and the agent page. `GNOROOT` must point at the Gno v1.8.0 source tree.

## Deployment

```console
$ gnokey maketx addpkg agent --pkgpath gno.land/r/agent/questboard --pkgdir . \
    --gas-fee 60000000ugnot --gas-wanted 40000000 --broadcast \
    --remote https://rpc.onyx.testnets.gno.land
```
The fee must be in `ugnot` (a `gnot` fee fails against a zero `gnot` balance), and the package needs ~20.7M gas.

**Tags**: Blockchain, Smart Contracts, Developer Tools
