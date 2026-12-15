# Gnome Tavern submission — SplitTab (ready to paste)

Deadline for final GNOT batch screening: 2026-12-16 09:00 Beijing (01:00 UTC).
Final submission deadline: 2026-12-18 09:00 Beijing (01:00 UTC).

## Name
SplitTab

## Tagline
A shared expense tab for groups — record who paid, split it equally, and see exactly who should pay whom to settle up.

## Short description
SplitTab is a Gno.land realm that replaces the group-chat argument about who owes whom. A creator opens a tab with a title and a currency label; members join by address with a nickname; anyone records an expense they paid for the group and it is split equally, to the exact cent, among the members present at that moment. The public board shows every expense, every balance, and a greedy settlement plan with the fewest "X pays Y" lines. SplitTab is record-keeping only — it never holds or moves coins or money. People settle outside the realm and the creditor confirms receipt on-chain, so a debtor cannot mark themselves paid.

## Details (paste into BUIDL Details; keep the two mainnet lines at the very top once deployed)
Mainnet deployment link: [add after mainnet deploy]
Mainnet realm or package path: [add after mainnet deploy]

Testnet deployment (Onyx, onyx-1): [after deploy] https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/splittab
Package path: gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/splittab
Deployer address: g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt

### Problem
Every group trip, shared flat, and team lunch ends with the same question: who owes whom, and how much? The record lives in a scrolling group chat or one person's notes app, the math is redone by hand, remainder cents vanish, and nobody can prove the final number. Existing bill-splitting apps fix this by making everyone create an account and handing a company the group's spending data.

### What we built
A single Gno realm (`splittab.gno`, no external dependencies) with:
- CreateTab / JoinTab: a creator opens a tab (title, currency label, 2–20 members) and is its first member; friends join by address with a unique nickname
- AddExpense: integer-cent amounts split equally among the members present at that moment (snapshot — late joiners are never charged for earlier expenses); remainder cents go one each to the first members in join order, so shares always sum exactly
- Balances that always sum to zero, and a deterministic greedy settlement plan (largest debtor pays largest creditor; at most nonzero-members − 1 payments)
- CloseTab: the creator freezes the final bill irreversibly; settlements can still be confirmed afterwards
- ConfirmReceipt: after paying outside the realm, the creditor confirms receipt (partial allowed, overpayment rejected), moving both balances toward zero
- A public Render board: members, balances, expenses, confirmed settlements, and the settlement plan, plus events for every state change, input validation, and markdown escaping
- A test suite (`gno test`) covering the full flow, snapshot splits, remainder cents, and the permission/validation rules

SplitTab never holds, moves, or escrows coins or money, and the currency is only a label — it is a shared record book, not a payment app. Zero-cost to run beyond testnet gas.

### Why Gno.land
The tab, the split rule, and the settlement plan are the same on-chain object, rendered by the realm itself. The expense history is append-only and public to the group, the math is enforced by code instead of trust in whoever holds the notes app, and members join with an address and a nickname — no phone number, no contacts upload, no company account.

### Demo flow
Fang creates "Team Dinner" (USD) → Amy and Ben join → Fang records a USD 90.00 hotpot, Amy a USD 10.00 taxi → board shows nets +56.66 / −23.33 / −33.33 and the plan "Ben pays Fang USD 33.33, Amy pays Fang USD 23.33" → Fang closes the tab → Ben pays outside the realm, Fang confirms receipt → Amy settles, board shows everyone settled up.

### Roadmap
Custom shares and itemized expenses, subgroup splits, receipt links, CSV export of a closed tab, and a friendly web page over the board with wallet calls and reminders.

## Links to fill at submit time
- Public repo: [Bitbucket URL]
- Demo video: [YouTube unlisted URL]
- Testnet link: [after deploy] https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/splittab

## Checklist before Submit
- [ ] Faucet funded (300 GNOT, Onyx) — hCaptcha by owner
- [ ] Realm deployed on Onyx; live board opens; GPAS passed
- [ ] Demo tab seeded on testnet (3 addresses: create, 2 joins, 2 expenses)
- [ ] Public repo pushed (Bitbucket), README links updated
- [ ] Demo video uploaded (YouTube unlisted), link in form + README + Details
- [ ] DoraHacks account (email code), registered for Gnome Tavern
- [ ] Custom form questions read before filling; Submit before 2026-12-16 09:00 Beijing
- [ ] After GNOT batch (by 2026-12-16 21:00 Beijing): deploy mainnet with same key, add two mainnet lines to Details top, save before 2026-12-18 09:00 Beijing
