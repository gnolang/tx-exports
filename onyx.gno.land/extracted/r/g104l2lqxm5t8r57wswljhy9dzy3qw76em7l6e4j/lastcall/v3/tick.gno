package lastcall

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"math"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/nt/avl/v0"
)

// Tick rings the bell: it reveals the next link of the hash chain, moves ALE
// one step, settles the series that expire now and lists new ones. Anyone
// may call it, but only the true preimage of the last reveal is accepted, so
// the whole price path was fixed before the first trade.
func Tick(cur realm, revealHex string) {
	requireNoCoins()
	if abandoned {
		panic("the market was abandoned")
	}
	height := runtime.ChainHeight()
	if height < nextTickHeight() {
		panic("the bell rings at block " + itoa(nextTickHeight()))
	}
	reveal, err := hex.DecodeString(revealHex)
	if err != nil || len(reveal) != 32 {
		panic("reveal must be 32 bytes in hex")
	}
	prev, _ := hex.DecodeString(lastReveal)
	if h := sha256.Sum256(reveal); hex.EncodeToString(h[:]) != hex.EncodeToString(prev) {
		panic("wrong reveal: sha256(reveal) must equal the last reveal")
	}

	// Price step. Floats stay inside this computation; the stored price is
	// the integer micro-ALE, and the next step starts from it.
	draw := sha256.Sum256(append(reveal, []byte("ALE")...))
	u := optmath.UniformFromHash(draw)
	z := optmath.ZFromHash(draw)
	next := int64(math.Round(optmath.GBMStep(spotALE(), sigma, z) * microPerALE))
	if next < 1 {
		next = 1
	}

	currentTick++
	priceMicro = next
	lastTickHeight = height
	lastReveal = hex.EncodeToString(reveal)
	history.Set(padTick(currentTick), TickRecord{
		Index: currentTick, Height: height, Reveal: lastReveal, U: u, Z: z, PriceMicro: next,
		PremiumsIn: premiumsIn, PaidOut: paidOut,
	})

	settleExpiring()
	if !retired && currentTick%shortEvery == 0 {
		listSeries(shortExpiry)
	}
	if !retired && currentTick%longEvery == 0 {
		listSeries(longExpiry)
	}
	chain.Emit("Tick", "tick", itoa(currentTick), "price", itoa(priceMicro))
}

// settleExpiring fixes the payout of every series that expires at the
// current tick. What is owed stays reserved until claimed; the rest of the
// reserve is released.
func settleExpiring() {
	for _, id := range seriesExpiringAt(currentTick) {
		s := getSeries(id)
		s.Settled = true
		s.SettlePx = priceMicro
		s.PayoutPer = intrinsicPayout(s, priceMicro)
		totalReserved -= s.OpenQty * (s.MaxPayout() - s.PayoutPer)
	}
}

// Abandon can be called by anyone once the keeper has missed enough bells.
// Every unexpired series becomes refundable: holders get their premium back
// with Claim. Series that already settled still pay their result.
func Abandon(cur realm) {
	requireNoCoins()
	if abandoned {
		panic("already abandoned")
	}
	if !isHalted() {
		panic("the market is alive: Abandon works only after " + itoa(haltAfterTicksMissed) + " missed bells")
	}
	abandoned = true
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			getSeries(id).Refundable = true
			return false
		})
		return false
	})
	chain.Emit("Abandon", "tick", itoa(currentTick))
}

// Claim pays the caller for every settled position and refunds every
// position in a refundable series, in a single transfer.
func Claim(cur realm) {
	requireNoCoins()
	trader := cur.Previous().Address()
	v := traderIndex.Get(trader.String())
	if v == nil {
		panic("nothing to claim")
	}
	var claimable []string
	v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
		s := getSeries(id)
		if s.Settled || s.Refundable {
			claimable = append(claimable, id)
		}
		return false
	})
	if len(claimable) == 0 {
		panic("nothing to claim")
	}

	// Effects.
	st := getStats(trader)
	var total int64
	for _, id := range claimable {
		s := getSeries(id)
		p := getPosition(trader, id)
		amount := p.Qty * s.PayoutPer
		release := amount
		if s.Refundable {
			amount = p.CostBasis
			release = p.Qty * s.MaxPayout()
		}
		total += amount
		totalReserved -= release
		s.OpenQty -= p.Qty
		st.Paid += p.CostBasis
		st.Received += amount
		removePosition(trader, id)
	}
	paidOut += total

	// Interaction.
	pay(banker.NewBanker(banker.BankerTypeRealmSend, cur), trader, total)
	assertSolvent()
	chain.Emit("Claim", "trader", trader.String(), "amount", itoa(total))
}
