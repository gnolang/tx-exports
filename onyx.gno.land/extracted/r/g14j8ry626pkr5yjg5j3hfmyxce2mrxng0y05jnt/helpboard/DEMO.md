# HelpBoard — 60–90 second demo script

Setup before recording: two wallets/accounts ready (Requester + Helper), board
page open [after deploy]:
https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/helpboard

---

**[0:00–0:15] The problem**
"Every neighborhood runs on favors — groceries, a broken printer, watering
plants. But requests get buried in group chats, and task apps want your
phone number, your home address, and a cut. HelpBoard is the board in
between, and it lives entirely on Gno.land."
*(Show the board: open requests grouped by category, area labels only.)*

**[0:15–0:35] Post a request**
"Posting takes four things: a title, a category, one line, and a rough area
label — 'Riverside Block C', never a street address. Watch: if I try to sneak
a phone number in, the realm rejects it. Privacy isn't a setting here, it's
the schema."
*(Post "Carry groceries upstairs" / groceries / "Two bags, third floor,
elevator is broken" / "Riverside Block C". Refresh: it appears under
Groceries, Open count +1.)*

**[0:35–0:55] Claim it**
"Switching to my neighbor's account: one tap to claim. One claimer at a time,
and I can't claim my own request — so reputation can't be faked solo. If
plans change, the claimer releases it back to the board instead of leaving
it stuck."
*(Claim as Helper. Refresh: request moves to "In progress" with the helper's
short address and helps-so-far.)*

**[0:55–1:20] Confirm and reputation**
"Groceries delivered. Back as the requester, I confirm — and that's the only
way reputation moves: the person who got helped says so. The helper's count
goes up, the request lands in 'Recently done', and the leaderboard updates.
No money changed hands, no personal data was ever posted."
*(ConfirmDone. Refresh: ✅ in Recently done, Top helpers shows 1 confirmed
help.)*

**[1:20–1:30] Close**
"One small realm, zero backend, zero cost — mutual aid as boring
infrastructure. That's HelpBoard."

---

Fallback if a transaction is slow: narrate the state change from the previous
refresh and cut; every step is one call (`PostRequest` → `Claim` →
`ConfirmDone`), so any single step can be re-shot independently.
