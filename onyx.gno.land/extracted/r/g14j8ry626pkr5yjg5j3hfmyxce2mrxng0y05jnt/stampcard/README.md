# StampCard

Loyalty stamp cards for small shops, kept on-chain instead of on paper.

Every café, barbershop, and nail salon knows the paper card: *buy 5, the
6th is free*. Customers lose it, shops cannot verify it, and a stamp is
just ink anyone can copy. StampCard is that card as a Gno.land realm —
the shop awards stamps, the customer watches the card fill up on a public
board, and a full card redeems for the reward. No phone number, no app
to install, no paper to lose.

## How it works

1. **The owner creates a program** — a name, the reward, and how many
   stamps earn it (2–20). Example: "Corner Coffee Club", "Free coffee", 5.
2. **A customer joins once** with a nickname. One address, one card per
   program; joining again never resets an existing card.
3. **The owner awards a stamp** to the customer's address after each
   visit. Only the owner can award stamps, and only to joined members.
4. **A full card becomes redeemable** and takes no more stamps until it
   is redeemed, so stamps are never wasted past the cap.
5. **The customer redeems**, the card resets to zero, and the redemption
   is recorded. Lifetime stamps and rewards claimed stay on the board
   forever — regulars are visible, and so is the shop keeping its word.

The owner can pause a program at any time (`SetActive`). Pausing stops
new joins and new stamps, but a customer holding a full card can still
redeem it — pausing never strands a reward that was already earned.

## Public board

`Render("")` lists every program; `Render("1")` shows one program. Each
program board shows the reward, stamps needed, status, member count,
total stamps awarded, total rewards redeemed, a **Ready to redeem**
list, and a member table with a unicode progress bar per card:

| Member | Card | Progress | Lifetime stamps | Rewards |
| --- | --- | --- | --- | --- |
| Amy (g1mtmrdm…4cp) | ███░░ | 3/5 | 8 | 1 |
| Ben (g1w4ek2u…wpn) | █████ | 5/5 — redeemable | 5 | 0 |

## API

State-changing calls (direct user calls only):

| Function | Who | What |
| --- | --- | --- |
| `CreateProgram(cur, name, reward, stampsNeeded)` | anyone | Create a program, returns its ID. `stampsNeeded` 2–20. |
| `Join(cur, programID, nickname)` | customer | Join once with a nickname, returns member count. |
| `AwardStamp(cur, programID, customer)` | owner only | Give one stamp to a joined member, returns their new count. Rejected when the card is full. |
| `Redeem(cur, programID)` | customer | Claim the reward on a full card, resets it, returns total rewards redeemed. Works while paused. |
| `SetActive(cur, programID, active)` | owner only | Pause or resume joins and stamps. |

Read-only views:

| Function | Returns |
| --- | --- |
| `ProgramCount()` | How many programs exist. |
| `Members(programID)` | How many customers joined. |
| `StampsOf(programID, customer)` | Stamps on the current card (0 if not joined). |
| `IsRedeemable(programID, customer)` | Whether the card is full. |
| `LifetimeStampsOf(programID, customer)` | Every stamp ever earned in the program. |
| `RewardsRedeemedOf(programID, customer)` | Rewards claimed so far. |
| `Render(path)` | Public markdown board; `""` for all programs, `"1"` for one. |

Events: `ProgramCreated`, `ProgramActiveChanged`, `MemberJoined`,
`StampAwarded`, `RewardReady` (the stamp that fills a card), and
`RewardRedeemed` — enough for an indexer or a shop dashboard to follow
along without polling.

## Validation and anti-abuse

- Names, rewards, and nicknames are required, single-line, and length
  capped (48 / 80 / 24 chars); everything user-supplied is
  markdown-escaped on the board, so a nickname cannot break the table
  or inject links.
- Only the program owner can award stamps or pause the program; only
  joined members can receive stamps; only a full card can redeem.
- The owner cannot join their own program, so stamps cannot be
  self-awarded to fake a busy shop.
- A full card rejects further stamps until redeemed — no inflation past
  the cap, no wasted stamps.
- One card per address per program, and a 500-member cap per program
  keeps the board renderable.
- Honest limits: the realm cannot stop an owner from awarding stamps to
  friends or a second address they control, and it cannot force a shop
  to honor a reward off-chain. What it does guarantee is a public,
  tamper-proof record: every stamp and redemption is visible, so a shop
  that stops honoring cards does so in front of all its regulars.

## Module

```
module = "gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/stampcard"
gno = "0.9"
```

Deployer: `g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt`

Testnet board (after deploy):
https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/stampcard

## Tests

`stampcard_test.gno` covers the full loop — create, join, award to the
cap, redeemable state, board rendering (progress bar, redeem list,
single-program path, bad path), redeem reset with lifetime history,
collecting again after redeem, pause totals — plus two independent
programs where one customer holds separate cards.

## Roadmap

- QR-friendly join/award links so the till workflow is one scan.
- Expiring stamps and seasonal programs (e.g. a summer card).
- Multi-staff awarding: owner delegates stamp rights to staff addresses.
- A tiny shop dashboard reading the events, no indexer required to start.

## License

MIT © 2026 Fang Xu
