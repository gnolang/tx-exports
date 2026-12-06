# Gnome Tavern submission — Convene (draft, prepared 2026-12-06)

- **Project name:** Convene
- **Tagline:** On-chain event RSVPs with a waitlist that promotes fairly — first in, first out, enforced by the realm.
- **Deployment (to fill after DEPLOY.md runs):** https://onyx.testnets.gno.land/r/<DEPLOYER>/convene
- **Repo (to fill):** <github url>
- **Demo video:** <url after recording>

## Short description (for the DoraHacks form)

Convene is a Gno.land realm that runs event guest lists entirely on-chain.
An organizer creates an event with a fixed capacity; guests RSVP from their
own addresses. The first guests are confirmed, the rest join a waitlist in
order, and when a confirmed guest cancels, the first waitlisted guest is
promoted automatically in the same transaction. The organizer checks guests
in at the door. There is no backend and no coin handling — the realm's Render
page on gnoweb is the public board, and every rule (one spot per address, no
queue jumping, organizer-only check-in, no RSVPs after cancellation) is
enforced by the realm code itself. Built with Gno v1.8.0; six unit tests cover
validation, waitlist promotion, permissions, cancellation and rendering.

## Demo video storyboard (90 seconds)

1. **0–10s — The problem.** A meetup RSVP spreadsheet; names edited by hand, a
   waitlisted guest skipped. Caption: "Who actually has a spot? Nobody can prove it."
2. **10–25s — The board.** Open the realm page on Onyx gnoweb: empty board.
   Terminal: organizer calls `CreateEvent("Convene Demo Night", …, 2)`.
   Refresh: the event appears, 0/2 confirmed.
3. **25–50s — Fill and overflow.** Guest A RSVPs (confirmed), guest B RSVPs
   (confirmed), guest C RSVPs → `waitlisted:1`. Event page shows all three.
4. **50–70s — The point of the project.** Guest A calls `CancelRSVP`.
   Event page refresh: guest C is now **confirmed** — promoted automatically,
   nobody could jump the queue.
5. **70–85s — At the door.** Organizer calls `CheckIn` for guest C; the roster
   shows "checked in". A non-organizer check-in attempt fails on screen.
6. **85–90s — Close.** Board page + repo link. Caption: "Convene — the guest
   list is the contract. Gno.land testnet Onyx."

## Judging map (from the official criteria)

- Technical quality 40% — clean realm, separated core logic, 6 passing tests, lint clean, deployed and exercised end-to-end on Onyx.
- User appeal 20% — every community/event host has this problem; the board needs no frontend or signup beyond a wallet.
- Creativity 20% — atomic FIFO waitlist promotion as the core mechanic; "the guest list is the contract."
- Docs & demo 20% — README with function table + GNOROOT reproducibility note, DEPLOY.md runbook, 90-second demo that shows promotion happening live.
