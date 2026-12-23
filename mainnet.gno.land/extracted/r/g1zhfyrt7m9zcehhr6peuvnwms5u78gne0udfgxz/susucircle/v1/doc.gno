// Package susucircle runs rotating savings circles on gno.land.
//
// Across West Africa people have saved together for generations in a
// "susu" (Ghana), "esusu" or "ajo" (Nigeria) or "tontine" (Côte d'Ivoire,
// Senegal, Cameroon). A handful of friends, market traders or co-workers
// agree on an amount, everyone pays it in each round, and each round one
// person takes the whole pot. After as many rounds as there are members,
// everyone has paid in and collected exactly the same amount.
//
// The weak point has always been the collector who holds the cash. This
// realm takes that job: it holds each round's contributions, pays the pot
// out the moment the last member has paid, and shows everyone the same
// ledger.
//
// Lifecycle of a circle:
//
//  1. CreateCircle(name, size, contribution). The organiser takes seat 1.
//  2. Join until all seats are taken. Leave frees a seat before the start.
//  3. Deposit, sending exactly the contribution in ugnot, once per round.
//     When every member has paid, the pot goes to the member whose seat
//     matches the round number, and the next round opens.
//  4. After the last round the circle is completed.
//
// The organiser may Cancel any time before the first payout; every coin
// held for the circle is refunded to the member who paid it.
//
// Version 1 adds:
//
//   - Round deadlines. Each round must be funded within the circle's
//     round length. Late payments still count (and are recorded as late);
//     once a round is overdue and short, any member can ResolveRound: the
//     open round is refunded, non-payers are marked as defaulted and the
//     circle closes. See deadline.gno in the pure package for why.
//   - Invite-only circles, with an address allowlist kept by the organiser.
//   - A reliability score per address, built from on-time, late and
//     defaulted payments across every circle, shown on member pages.
//
// The money rules (amount checks, payout order, state machine) live in the
// pure package gno.land/p/<deployer>/susucircle/v1; this realm owns state
// and coins only.
package susucircle
