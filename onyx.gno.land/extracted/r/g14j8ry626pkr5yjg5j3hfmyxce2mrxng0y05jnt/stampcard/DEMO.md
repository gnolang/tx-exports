# StampCard — demo video script (60–90 seconds)

Setup before recording: two accounts ready (shop owner + customer "Amy"),
realm board open in the browser. Keep each shot short; narrate over the
board refreshing.

## 0:00–0:10 — The problem

*Show a paper stamp card (or just the empty board).*

> "Every small shop has this paper card — buy five coffees, the sixth is
> free. Customers lose it, and a stamp is just ink. StampCard puts that
> card on Gno.land."

## 0:10–0:25 — Owner creates a program

*Owner calls `CreateProgram("Corner Coffee Club", "Free coffee", 5)`.
Refresh the board: the program appears.*

> "The shop creates a program in one call: a name, the reward, and five
> stamps to earn it. It's live on the public board immediately."

## 0:25–0:40 — Customer joins, stamps land

*Amy calls `Join(1, "Amy")`. Owner calls `AwardStamp(1, <Amy>)` three
times. Refresh: Amy's bar reads ███░░, 3/5.*

> "Amy joins once with a nickname — no phone number, no app. After each
> coffee the shop awards a stamp to her address. Only the owner can
> stamp, and only members can collect. Her card fills up in public:
> three of five."

## 0:40–0:55 — Full card, ready to redeem

*Owner awards two more stamps. Refresh: █████, "5/5 — redeemable", Amy
listed under **Ready to redeem**.*

> "At five stamps the card is full. Amy shows up under 'Ready to
> redeem', and the card takes no more stamps until she uses it — nothing
> wasted, nothing inflated."

## 0:55–1:10 — Redeem and start again

*Amy calls `Redeem(1)`. Refresh: card back to ░░░░░, lifetime stamps 5,
rewards 1. Owner awards one stamp: █░░░░.*

> "Amy redeems her free coffee. The card resets, but her lifetime stamps
> and the redemption stay on the board forever. And the next card starts
> right away."

## 1:10–1:25 — Close

*Scroll the board: members, totals, progress bars.*

> "StampCard: the loyalty card customers can't lose and shops can't
> quietly throw away. One realm, no paper, every stamp public."

## Recording notes

- If a call takes a few seconds to land, keep narrating over the board —
  the refresh moment is the payoff, don't cut it.
- Pre-seed a second member (e.g. "Ben", 2/5) so the board looks lived-in,
  but keep Amy's journey as the storyline.
- End on the board URL, readable on screen:
  https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/stampcard
