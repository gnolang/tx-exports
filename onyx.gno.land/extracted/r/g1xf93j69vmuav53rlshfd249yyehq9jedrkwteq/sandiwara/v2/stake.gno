package sandiwara

// This file holds the stake: the refundable deposit a seat posts to join, and
// the one rule that can withhold it.
//
// # The stake is a deposit, not a wager
//
// A seat posts StakeAmount to join. It is returned in full when the game ends,
// in every case except one: a seat that was marked Absent forfeits it to the
// realm. There is no pot, no cash prize, and no winner-takes-all. That is a
// deliberate refusal, not an omission:
//
//   - The dealer chooses the role map. A cash prize would make collusion
//     between the dealer and one player profitable, and the realm has no way
//     to detect it — the commitment proves the map did not change, not that it
//     was fair.
//   - Roles are dealt, not earned. Paying the winner would pay luck.
//   - Balances are public. A cash prize is a public target, and moving real
//     value between addresses on a public chain is a licensing question this
//     realm is not the right place to answer.
//
// So the only thing that leaves a seat's balance permanently is the absence
// penalty, which is a refund withheld, not a prize paid.
//
// # Where the banker lives
//
// Every coin movement constructs its banker inside the spending function and
// lets it die there. No banker is ever stored in package state: a stored
// BankerTypeRealmSend banker is an irrevocable grant of spending authority over
// this realm's address, and the brief forbids it for exactly that reason.

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// Join takes the caller's stake and seats them.
//
// The payment is read from the transaction's send envelope, so the guard has to
// be IsUserCall and not IsUser: a `maketx run` ephemeral realm can attach -send
// to the transaction and spend the envelope before calling this function,
// leaving OriginSend describing a payment this realm never received. Only a
// direct user call is a payment.
//
// The amount must be exactly StakeAmount in StakeDenom. A larger send is
// rejected rather than accepted-and-ignored, because a caller who sends the
// wrong amount has misunderstood the contract and should find out now.
func Join(cur realm, gameID int64) {
	if !cur.Previous().IsUserCall() {
		panic("sandiwara: joining must be a direct user call (maketx call -send)")
	}

	g := game(gameID)
	if g.Phase != PhaseLobby {
		panic("sandiwara: joining is only possible in the lobby")
	}
	addr := cur.Previous().Address()
	if seatIndex(g, addr) >= 0 {
		panic("sandiwara: caller is already seated")
	}
	if len(g.Seats) >= g.MaxPlyrs {
		panic("sandiwara: the table is full")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != StakeDenom || sent[0].Amount != StakeAmount {
		panic("sandiwara: joining requires exactly one send of " +
			ufmt.Sprintf("%d%s", StakeAmount, StakeDenom))
	}

	g.Seats = append(g.Seats, Seat{
		Addr:     addr,
		JoinedAt: runtime.ChainHeight(),
		Alive:    true,
		Stake:    sent[0].Amount,
	})
	i := len(g.Seats) - 1
	logf(g, "seat %d taken by %s, stake %d%s", i, shortAddr(addr), sent[0].Amount, StakeDenom)

	chain.Emit("PlayerJoined",
		"gameID", ufmt.Sprintf("%d", gameID),
		"seat", ufmt.Sprintf("%d", i),
		"player", addr.String(),
		"stake", ufmt.Sprintf("%d%s", sent[0].Amount, StakeDenom),
	)
}

// refundSeat returns one seat's stake in full.
//
// The banker is built here and used here; it is never returned, stored, or
// handed to another realm. The amount comes from Seat.Stake, which was written
// from the send envelope at join time, so a refund can never exceed what was
// actually paid in.
func refundSeat(g *Game, i int, rlm realm) {
	s := &g.Seats[i]
	amount := chain.NewCoins(chain.NewCoin(StakeDenom, s.Stake))
	banker.NewBanker(banker.BankerTypeRealmSend, rlm).SendCoins(rlm.Address(), s.Addr, amount)
	logf(g, "seat %d refunded %d%s", i, s.Stake, StakeDenom)

	chain.Emit("StakeReturned",
		"gameID", ufmt.Sprintf("%d", g.ID),
		"seat", ufmt.Sprintf("%d", i),
		"player", s.Addr.String(),
		"amount", ufmt.Sprintf("%d%s", s.Stake, StakeDenom),
	)
}

// forfeitSeat records that one seat's stake stays with the realm. No coin moves:
// the money is already at the realm's address, and "forfeit" means the refund
// that would have moved it out does not happen.
func forfeitSeat(g *Game, i int) {
	s := &g.Seats[i]
	s.StakeForfeited = true
	logf(g, "seat %d was absent; stake of %d%s forfeited to the realm", i, s.Stake, StakeDenom)

	chain.Emit("StakeForfeited",
		"gameID", ufmt.Sprintf("%d", g.ID),
		"seat", ufmt.Sprintf("%d", i),
		"player", s.Addr.String(),
		"amount", ufmt.Sprintf("%d%s", s.Stake, StakeDenom),
	)
}

// settleStakes returns or forfeits every seat's stake, exactly once.
//
// The rules, in order:
//
//  1. A disputed game refunds every seat. The dealer broke the game; nobody's
//     conduct is judged on a record the dealer corrupted.
//  2. Otherwise an Absent seat forfeits. This is the only way a stake is kept.
//  3. Otherwise the stake is returned in full.
//
// StakeSettled makes the function idempotent. Without it a second call would
// pay every seat twice, which is the one way this code could withdraw more than
// was staked.
func settleStakes(g *Game, rlm realm) {
	for i := range g.Seats {
		s := &g.Seats[i]
		if s.StakeSettled {
			continue
		}
		s.StakeSettled = true

		switch {
		case g.Disputed:
			refundSeat(g, i, rlm)
		case s.IsAbsent():
			forfeitSeat(g, i)
		default:
			refundSeat(g, i, rlm)
		}
	}
}
