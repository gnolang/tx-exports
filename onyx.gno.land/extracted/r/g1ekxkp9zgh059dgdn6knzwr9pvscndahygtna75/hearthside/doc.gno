// Package hearthside is Hearthside, an on-chain tavern for Gno.land.
//
// A tavern runs on three things: rounds, regulars, and the keeper.
// Hearthside puts all three on-chain in a single realm:
//
//   - Rounds: a host opens a round with a target amount and a payee
//     (the keeper, a band, a friend who fronted the bill). Friends chip
//     in GNOT, which the realm holds in escrow. Overpayments are
//     refunded on the spot, so a round can never collect more than its
//     target. Once funded, the host settles and the payee is paid
//     exactly the target. If a round misses its deadline, or the host
//     cancels, or a funded round sits unsettled past a grace period,
//     every contributor pulls their own contribution back. No one can
//     take anyone else's money: refunds are pull-only and every payout
//     follows checks-effects-interactions order.
//   - The guestbook: anyone can sign the tavern wall. Entries are
//     rate-limited per address by block height, and other guests can
//     cheer an entry once each (never their own), building a public
//     reputation count.
//   - The tip jar: anyone can tip the keeper. Tips are forwarded to
//     the keeper immediately once a keeper is set; until then they are
//     held by the realm and can be withdrawn by the keeper. Lifetime
//     totals and a top-tippers board are public.
//
// Everything is verifiable in a browser: Render draws the tavern board
// (open rounds, the guestbook wall, top tippers, and the realm's own
// bank balance next to its accounted escrow) with no wallet needed.
//
// Money safety follows the Gno security guide and the disperse/wugnot
// examples: every mutator requires a direct user call
// (cur.Previous().IsUserCall()), payable functions additionally call
// runtime.AssertOriginCall() before trusting unsafe.OriginSend(), and
// non-payable functions reject attached coins so nothing can get stuck
// in the realm by accident. Amounts are ugnot throughout
// (1 GNOT = 1,000,000 ugnot).
//
// Flow:
//
//	roundID := OpenRound("Friday stew night", keeperAddr, 10_000_000, 5000) // host may attach a first chip
//	ChipIn(roundID)        // friends chip in; excess over target is refunded immediately
//	SettleRound(roundID)   // host, once funded: payee receives the target
//	Refund(roundID)        // contributors, if the round expired, was cancelled, or outlived its grace period
//	SignGuestbook("Great stew, will return") // sign the wall
//	Cheer(entryID)         // cheer someone else's entry, once each
//	TipKeeper()            // tip the keeper
package hearthside
