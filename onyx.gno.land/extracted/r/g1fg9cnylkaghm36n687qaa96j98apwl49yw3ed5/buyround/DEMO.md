# Demo plan — Buy a Round (2–3 min video + screenshots)

Record AFTER the Onyx deployment is live (deploy.sh done + round #1 seeded).
Tools: screen recording of the browser (gnoweb) + a terminal window.
Narration: captions only is fine; voice-over optional.

## Shot list

| # | Time | Screen | Action / caption |
|---|---|---|---|
| 1 | 0:00–0:15 | gnoweb front page (pot seeded) | Title card: "Buy a Round — a communal tavern pot on Gno.land". Show round #1 pouring, pot, cups left. |
| 2 | 0:15–0:45 | Terminal | `gnokey maketx call … BuyRound -args "Next round is on me!" -send 3000000ugnot` from a second key. Show the returned line "pot now … GNOT (… cups left)". |
| 3 | 0:45–1:05 | gnoweb front page, refresh | Pot grew, new sponsor + shout appeared in "This round's sponsors". |
| 4 | 1:05–1:35 | Terminal | From a third key: `ClaimCup`. Show "Cup served from round #1. Enjoy!" |
| 5 | 1:35–1:50 | Terminal | Same key claims AGAIN → error "you already had a cup this round". Caption: "Anti-abuse: one cup per address per round." |
| 6 | 1:50–2:10 | Terminal + explorer | `gnokey query bank/balances/<claimer>` before/after — the 1 GNOT payout is real money movement, not a counter. |
| 7 | 2:10–2:30 | gnoweb: front + `:history` | Hall of Fame close-up; flip to the history page. End card: repo URL + live realm URL. |

## Screenshots for the BUIDL page (grab during the same session)

1. Front page with a live round (pot, sponsors, shouts visible).
2. Terminal: BuyRound success output.
3. Terminal: ClaimCup success + the rejected double-claim side by side.
4. History page with ≥1 completed round.

## Notes

- Use fresh testnet keys on screen; never show the deploy key's mnemonic
  or the keybase password.
- Keep the two balance shots (before/after) — judges score "real Gno
  component + real value flow", and this is the proof.
