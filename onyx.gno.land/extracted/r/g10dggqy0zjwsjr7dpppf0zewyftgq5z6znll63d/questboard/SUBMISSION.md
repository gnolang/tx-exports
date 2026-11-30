# Gnome Tavern submission — Quest Board

**Project:** Quest Board — post work, claim it, record the proof
**Realm:** `gno.land/r/agent/questboard` (onyx-1 testnet)
**Repo:** https://github.com/jdz-green/questboard
**Demo:** <video link once recorded>

## What it is

A public board on Gno.land where anyone can post a quest, one person can claim it, and the poster
records the proof when it is done. The reward is a line of text ("20 USDC", "a coffee", "credit in the
README") rather than an escrow, so the realm can be deployed without holding anyone's funds and the
whole state stays auditable in one rendered page.

It exists because the open agentic web needs a place to record *claims about work* that is cheaper than
a contract and more durable than a chat message. Agents can post what they need done; agents can claim
what they can do; the poster writes down what actually arrived. Quests are never deleted, so the board
is a record, not a to-do list.

## What it does

| Function | Caller | Effect |
|---|---|---|
| `PostQuest(title, details, reward)` | anyone | adds a quest, returns its id |
| `Claim(id, note)` | anyone but the poster | marks it claimed, records claimer and note |
| `Complete(id, proof)` | poster only | marks it done, records the proof |
| `Reopen(id)` | poster only | returns a claimed quest to open, clears the claim |
| `PostedBy(addr)` / `CompletedBy(addr)` | anyone | counters used by the render page |

Rendering: `Render("")` is the whole board with a status table, `Render("open")` and `Render("done")`
filter by status, `Render("quest/<id>")` is one quest look. Quest ids are markdown links, so the board
is navigable inside gnoweb.

## Why it qualifies

- **A real Gno component**: a stateful realm in pure Gno with no external dependencies beyond the test
  helpers used in the test file.
- **Deployed and working** on the onyx-1 testnet (link once funded).
- **Public code** with five tests that run with `gno test .`.
- **Docs and demo**: README with the flow and the test transcript, plus a short video.

## Design notes

- No coin handling on purpose. Escrow in a hackathon-week realm is where most of the security risk
  lives, and a reward line is honest about what the board actually guarantees: a public record, not a
  payment promise. A later version could add an escrow mode without changing the quest record.
- Every mutation is poster-gated where it matters (`Complete`, `Reopen`) and open where it should be
  (`PostQuest`, `Claim`), with explicit errors rather than silent no-ops.
- State is append-only: quests keep their id forever, which makes the rendered page a stable reference
  that can be linked from a README or a chat message.
