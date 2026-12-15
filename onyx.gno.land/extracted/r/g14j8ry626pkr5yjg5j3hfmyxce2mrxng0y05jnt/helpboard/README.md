# HelpBoard

A neighborhood mutual-aid board that lives on-chain as a
[Gno.land](https://gno.land) realm. Anyone posts a small request, a neighbor
claims it, the requester confirms when it's done — and the helper's public
reputation count goes up by one. No money, no star ratings, no phone numbers.

Built for the **Gnome Tavern** hackathon. Zero cost to run: no token, no fees,
no backend, no database — the realm *is* the board.

- **Realm:** `gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard`
- **Testnet board** [after deploy]: https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard
- **License:** MIT

## Why

Every neighborhood already runs on favors: carry the groceries, fix the
printer, water the plants, walk someone to the clinic. The problem is
coordination and trust — who needs help, who's free, and who actually shows
up. Group chats bury requests; commercial platforms take a cut and demand
real names, phone numbers, and exact addresses.

HelpBoard keeps it small and public: a request is a title, a category, one
short line, and a coarse area label ("Riverside Block C"). Reputation is a
single honest number — confirmed helps — earned only when the person you
helped says so.

## How it works

| Step | Call | Who | What happens |
|------|------|-----|--------------|
| 1 | `PostRequest(title, category, description, area)` | anyone | Request appears as **open**, grouped by category |
| 2 | `Claim(requestID)` | a neighbor | Request becomes **claimed**; one claimer only, never your own |
| 3 | `Release(requestID)` | the claimer | Back to **open** if life gets in the way |
| 4 | `ConfirmDone(requestID)` | the requester | **done**; helper's reputation +1, requester's thanks +1 |
| — | `Cancel(requestID)` | the requester | Withdraw an **open** request |

Categories are a fixed set — `errands`, `groceries`, `tech`, `moving`,
`repairs`, `tutoring`, `companionship`, `other` — so the board stays
scannable and free-text tag spam can't happen.

Views: `RequestCount()`, `OpenCount()`, `HelpedCount(address)`,
`ThanksCount(address)`, `StatusOf(requestID)`, and `Render("")` for the
public board: open requests grouped by category with area labels, work in
progress, recently done, and the top-helpers leaderboard.

Every state change emits an event (`RequestPosted`, `RequestClaimed`,
`RequestReleased`, `RequestDone`, `RequestCancelled`) so clients and indexers
can follow the board without polling.

## Privacy by design

- **No field exists** for a phone number, exact address, or real name — only a
  coarse area label.
- Text containing a phone-number-shaped digit run (7+ digits in a row) is
  rejected at posting time.
- Addresses on the board are shown shortened; neighbors arrange details
  off-board, however they already talk.

## Anti-spam, gently

- Max 3 active requests per address, max 3 claimed helps per helper.
- Length caps: title 60, description 160, area label 32 characters, one line each.
- You can't claim your own request, so reputation can't be self-minted —
  it takes a second person confirming.

## Project layout

```
helpboard.gno       the realm: requests, claiming, reputation, Render board
helpboard_test.gno  end-to-end flow test (post → claim → release → claim → confirm, cancel)
gnomod.toml         module gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard, gno 0.9
DEMO.md             60–90 second demo script
SUBMISSION.md       paste-ready DoraHacks submission text
LICENSE             MIT
```

## Roadmap ideas

- Per-area boards (one realm instance per neighborhood) and category filters in `Render` paths.
- Expiry for stale open requests, so the board never fills with ghosts.
- Optional "thanks note" attached at confirmation, still one line, still no contact details.
- A thin web front end that reads `Render` and signs calls from a wallet.

## Status

Hackathon build, written for testnet deployment. The board link above goes
live once the realm is deployed; until then this repository is the source of
truth.
