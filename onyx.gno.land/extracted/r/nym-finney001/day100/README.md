# Day 100

gno.land mainnet launched on September 12, 2026, and turns 100 days old on
December 21, 2026. This realm marks the moment.

- **Claim a badge.** Anyone can claim one free Day 100 badge from their
  wallet. Each badge gets a serial number and keeps the block and the day it
  was claimed on.
- **Vote for an app.** When you claim, you can name the app that made your
  first 100 days. Votes build the "Top apps of the first 100 days" board.
- **The wall.** Every claim is listed on the realm's page, newest first.

The realm's page shows a live countdown to Day 100, the board and the wall.
Each badge has its own page at `:badge/<address or @username>`.

## Claim

Open the realm's page and click **Claim your free Day 100 badge**, or call
`Claim` yourself:

```
Claim("")                            // just the badge
Claim("gno.land/r/gnoswap/pool")     // the badge, plus a vote for GnoSwap
```

It's free apart from the network fee.

## Read

| Function | Returns |
|---|---|
| `HasBadge(addr)` | whether the address has a badge |
| `BadgeOf(addr)` | its serial number and the day it was claimed on |
| `TotalBadges()` | how many badges have been claimed |
| `TopApps(n)` | the n most-voted apps, ties in alphabetical order |
| `VotesFor(path)` | the votes for one app |
| `DayOf(t)`, `Today()` | the gno.land day of a time, or of now |

Days count whole UTC calendar days from launch: September 12, 2026 is Day 0
and December 21, 2026 is Day 100.

## For builders

Any realm can check the badge, for example to welcome early users:

```go
if day100.HasBadge(addr) {
	// an early gno.land user
}
```

The register behind the badges is a separate, reusable package:
`milestone`, next to this realm.

## Rules the code enforces

- One badge per address, claimed directly from a wallet. Calls made through
  other realms are refused, so a contract can't mint badges in bulk.
- A vote must be a realm path (`gno.land/r/...`), and Day 100 can't vote for
  itself.
- The owner can pause claims and set the link to the web app, and nothing
  else. Badges and votes can't be edited or removed by anyone.

## The story

The Day 100 web app turns any address's first 100 days into a short story,
read from public chain data: the first move, transactions, packages shipped,
lines of Gno, favourite realm, busiest hour and a persona. It ends on a
shareable card and a button to claim this badge.

*An independent project made for the Gnome Tavern hackathon. Not affiliated
with gno.land or NewTendermint.*
