# HelpBoard — DoraHacks submission (paste-ready)

> Internal note (delete before pasting): screening deadline 2026-12-16 09:00
> Beijing, final deadline 2026-12-18 09:00 Beijing. Replace the testnet link
> marker once deployed; do not submit claiming deployment before it happens.

---

## Project name

HelpBoard

## Tagline

A neighborhood mutual-aid board on Gno.land: post a small request, a neighbor
claims it, you confirm — and their helper reputation grows. No money, no
phone numbers, no exact addresses.

## Description

Every neighborhood already runs on favors — carry the groceries upstairs, fix
the printer, water the plants, walk someone to the clinic. The hard part is
coordination and trust: who needs help, who is free, and who actually shows
up. Group chats bury requests within an hour. Commercial task platforms take
a cut and demand real names, phone numbers, and home addresses before anyone
can ask for anything.

HelpBoard is that missing board, as a single Gno.land realm. Anyone posts a
request with a title, a category from a fixed set (errands, groceries, tech,
moving, repairs, tutoring, companionship, other), one short description line,
and a coarse area label like "Riverside Block C". A neighbor claims it — one
claimer at a time, and never your own request. If life gets in the way, the
claimer releases it back to the open board. When the help is done, the
requester confirms, and the helper's public reputation count increments. The
board's `Render` view shows open requests grouped by category, work in
progress, recently confirmed helps, and a top-helpers leaderboard.

Reputation here is one honest number: confirmed helps. It cannot be bought,
rated into existence, or self-minted — it only moves when the person you
helped says "yes, they showed up." That is exactly the signal a neighborhood
needs and no platform currently gives it for free.

Privacy is a design rule, not a settings page. There is no field for a phone
number, street address, or real name; the area is a coarse label only, and
posting text that contains a phone-number-shaped digit run is rejected
on-chain. Neighbors arrange the details off-board, the way they already do.
Gentle anti-spam caps (3 active requests per address, 3 claimed helps per
helper, strict length limits) keep the board readable without accounts,
moderation queues, or fees.

Zero cost, zero backend: no token, no database, no server to keep alive. The
realm is the board, its events (`RequestPosted`, `RequestClaimed`,
`RequestReleased`, `RequestDone`, `RequestCancelled`) let any client or
indexer follow along, and the whole thing is small enough to read in one
sitting — which is the point. Mutual aid should be boring infrastructure.

## How it works

1. `PostRequest(title, category, description, area)` — request goes up as **open**.
2. `Claim(requestID)` — a neighbor takes it; status **claimed**.
3. `Release(requestID)` — claimer puts it back if plans change.
4. `ConfirmDone(requestID)` — requester confirms; status **done**, helper
   reputation +1, requester thanks +1.
5. `Cancel(requestID)` — requester withdraws an open request.

Views: `RequestCount()`, `OpenCount()`, `HelpedCount(address)`,
`ThanksCount(address)`, `StatusOf(requestID)`, plus the public `Render("")`
board with category groups and the helper leaderboard.

## Links

- Testnet realm [after deploy]: https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard
- Realm path: `gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard`
- Source: `helpboard.gno` + `helpboard_test.gno` (MIT, see repository)

## Tech

Gno (gno 0.9) realm, standard library only (`strconv`, `strings`, `chain`
events). Deterministic leaderboard ordering, markdown-escaped rendering,
input validation and privacy checks enforced in the realm itself.

## What's next

Per-neighborhood board instances, stale-request expiry, optional one-line
thanks notes at confirmation, and a thin wallet-signed web front end reading
the same `Render` board.
