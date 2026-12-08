package beacon

import (
	"chain"
	"chain/banker"
)

// escrowed is how much of the realm's ugnot balance belongs to open
// requests (bonds plus rewards not yet paid out).
//
// It exists because on real Onyx, GetCoin on an OriginSend banker returns
// the realm's whole balance, not just this message's attached coins. A
// second joiner would otherwise be credited with the first joiner's bond
// too. balance - escrowed is each call's true deposit. This was found and
// fixed live in beacon v4 with two real wallets; v5 keeps the same proven
// accounting.
var escrowed int64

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
// Honest revealers get their own bond back plus an equal share of every
// withheld bond and of the reward. Any division remainder goes to the
// first revealer in address order, so not a single ugnot is left stranded.
// If nobody revealed at all, everything goes to the requester as
// compensation for a request that could not be served.
func settle(cur realm, req *request) {
	var total, slashed int64
	for addr, b := range req.bonds {
		total += b
		if _, ok := req.reveals[addr]; !ok {
			slashed += b
		}
	}
	total += req.reward
	if total == 0 {
		return
	}

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	revealers := sortedReveals(req)
	if len(revealers) == 0 {
		rb.SendCoins(cur.Address(), req.Requester, chain.Coins{chain.NewCoin("ugnot", total)})
		escrowed -= total
		return
	}

	pool := slashed + req.reward
	n := int64(len(revealers))
	share := pool / n
	rem := pool % n
	for i, addr := range revealers {
		payout := req.bonds[addr] + share
		if i == 0 {
			payout += rem
		}
		if payout > 0 {
			rb.SendCoins(cur.Address(), address(addr), chain.Coins{chain.NewCoin("ugnot", payout)})
		}
	}
	escrowed -= total
}
