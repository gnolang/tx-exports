package beacon

import (
	"chain"
	"chain/banker"
)

// escrowed is how much of the realm's ugnot balance is already accounted
// for: bonds and rewards of open requests, plus everything ever burned.
//
// It exists because on real Onyx, GetCoin on an OriginSend banker returns
// the realm's whole balance, not just this message's attached coins. A
// second joiner would otherwise be credited with the first joiner's bond
// too. balance - escrowed is each call's true deposit. This was found and
// fixed live in beacon v4 with two real wallets.
var escrowed int64

// burned is the total of withheld bonds. Burned coins stay in the realm's
// balance forever and are never paid to anyone (so they stay counted in
// escrowed). See settle for why.
var burned int64

// takeDeposit returns the ugnot attached to the current message and marks
// it as escrowed. The self-send of exactly that amount is what tells the
// chain the attached coins were observed (without it, real transactions
// fail with UnobservedSendError, which local tests do not catch).
func takeDeposit(cur realm) int64 {
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	balance := ob.GetCoin(cur.Address(), "ugnot")
	sent := balance - escrowed
	if sent <= 0 {
		return 0
	}
	ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", sent)})
	escrowed += sent
	return sent
}

// settle pays out request req exactly once (Fulfill guards with req.done).
//
// Revealers get their own bond back plus an equal share of the reward.
// Withheld bonds are BURNED, not handed to the revealers. That is what makes
// the guarantee hold against an attacker who runs several of the joiners:
// in v5 a withheld bond was split among the revealers, so an attacker whose
// other wallets revealed got most of its own forfeited bond back. Burning
// means withholding costs the full bond, no matter who else is in the round.
//
// If nobody revealed, the reward goes back to the requester. Any division
// remainder goes to the first revealer in address order, so nothing is
// stranded except what was deliberately burned.
func settle(cur realm, req *request) {
	var withheld int64
	for addr, b := range req.bonds {
		if _, ok := req.reveals[addr]; !ok {
			withheld += b
		}
	}
	burned += withheld
	// burned coins stay in escrowed on purpose: they remain in the balance.

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	revealers := sortedReveals(req)
	if len(revealers) == 0 {
		if req.reward > 0 {
			rb.SendCoins(cur.Address(), req.Requester, chain.Coins{chain.NewCoin("ugnot", req.reward)})
			escrowed -= req.reward
		}
		return
	}

	n := int64(len(revealers))
	share := req.reward / n
	rem := req.reward % n
	var paid int64
	for i, addr := range revealers {
		payout := req.bonds[addr] + share
		if i == 0 {
			payout += rem
		}
		if payout > 0 {
			rb.SendCoins(cur.Address(), address(addr), chain.Coins{chain.NewCoin("ugnot", payout)})
			paid += payout
		}
	}
	escrowed -= paid
}

// Burned is the total ugnot ever burned from withheld bonds.
func Burned() int64 { return burned }
