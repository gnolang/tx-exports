# StampCard — DoraHacks submission (paste-ready)

## Project name

StampCard

## Tagline

The paper loyalty card by the till, kept on-chain: shops award stamps, customers watch their card fill up, a full card redeems for the reward.

## Description

Every café, barbershop, and nail salon knows the paper stamp card — *buy
5, the 6th is free*. Customers lose it in a coat pocket, shops can't
verify it, and a stamp is just ink anyone can copy. StampCard is that
card as a Gno.land realm.

A shop owner creates a loyalty program in one call: a name, the reward,
and how many stamps earn it (2–20). A customer joins once with a
nickname — no phone number, no app. After each visit the owner awards a
stamp to the customer's address. When the card fills up it becomes
redeemable and takes no more stamps until the customer redeems it, which
resets the card and records the reward. Lifetime stamps and rewards
claimed stay public forever.

Everything is visible on the realm's public board: every program, its
members, a unicode progress bar per card (███░░), who is ready to redeem
right now, and program totals. Regulars can see their progress, and a
shop that stops honoring its cards does so in front of all of them.

## Details

**How it works**

1. `CreateProgram(name, reward, stampsNeeded)` — owner opens a program,
   e.g. "Corner Coffee Club", "Free coffee", 5. Returns the program ID.
2. `Join(programID, nickname)` — customer joins once; one address, one
   card per program, rejoining never resets a card.
3. `AwardStamp(programID, customer)` — owner only, joined members only.
   A full card rejects further stamps until redeemed, so nothing is
   wasted past the cap and a redeemable card can't be inflated.
4. `Redeem(programID)` — customer claims the reward on a full card; the
   card resets and the redemption is counted. Works even while the
   program is paused, so pausing never strands an earned reward.
5. `SetActive(programID, active)` — owner pauses/resumes joins and
   stamps.

**Views:** `ProgramCount`, `Members`, `StampsOf`, `IsRedeemable`,
`LifetimeStampsOf`, `RewardsRedeemedOf`, and `Render(path)` — `""` for
all programs, `"1"` for a single program board.

**Events:** `ProgramCreated`, `ProgramActiveChanged`, `MemberJoined`,
`StampAwarded`, `RewardReady`, `RewardRedeemed` — enough for a shop
dashboard or indexer to follow without polling.

**Validation & anti-abuse:** required, single-line, length-capped inputs;
all user text markdown-escaped on the board; owner-only awarding and
pausing; joined-members-only stamps; full-card-only redeeming; the owner
cannot join their own program (no self-awarded stamps); 500-member cap
per program keeps the board renderable. Honest limit: the realm can't
force a shop to honor a reward off-chain — it makes every stamp and
redemption public and tamper-proof, which is exactly the trust paper
cards lack.

**Tech:** single Gno realm (`stampcard.gno`, gno 0.9), no external
dependencies, plus `stampcard_test.gno` covering the full
create → join → award-to-cap → redeem → collect-again loop, board
rendering, pausing, and independent programs.

Module: `gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/stampcard`
Deployer: `g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt`

## Demo

Live realm board [after deploy]:
https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/stampcard

Demo video: 60–90s walkthrough — create "Corner Coffee Club" (free
coffee at 5 stamps), a customer joins as "Amy", the owner awards stamps
until the bar reads █████ and Amy appears under **Ready to redeem**,
then Amy redeems and the card resets with her lifetime history intact.
Script in `DEMO.md`.

## Roadmap

- QR-friendly join/award links so the till workflow is one scan.
- Expiring stamps and seasonal programs (e.g. a summer card).
- Multi-staff awarding: owner delegates stamp rights to staff addresses.
- A tiny shop dashboard reading the realm events.

## Submission checklist

- [ ] Deploy realm to testnet and confirm the board renders
- [ ] Replace the [after deploy] demo link above with the live link (same URL)
- [ ] Create one demo program and seed 2–3 members with stamps, one redeemable
- [ ] Record the 60–90s demo video from `DEMO.md` and paste its link
- [ ] Paste name / tagline / description / details / roadmap into DoraHacks
- [ ] Attach source files: `stampcard.gno`, `stampcard_test.gno`, `gnomod.toml`, `README.md`, `LICENSE`
- [ ] Submit before the screening deadline 2026-12-16 09:00 (Beijing); final deadline 2026-12-18 09:00 (Beijing)
