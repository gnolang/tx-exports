package tavern

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Read-only JSON views for the web frontend and the orchestrator, read over
// RPC with vm/qeval (no transaction, no gas for the caller). Every string
// that reaches these views is ASCII (addresses, hex, validated client seeds
// and wager kinds), so strconv.Quote yields valid JSON strings.

// StateJSON returns the table: height, bank, parameters and current round.
func StateJSON() string {
	h := runtime.ChainHeight()
	o := newObj()
	o.num("height", h)
	o.str("house", house.String())
	o.num("epoch", epoch)
	o.num("bank", bank)
	o.num("reserved", reserved)
	o.unum("currentRound", currentRound)
	o.unum("lastRevealed", lastRevealed)
	o.raw("params", paramsJSON())
	if r := getRound(currentRound); r != nil {
		o.raw("round", roundJSON(r, h, false))
	} else {
		o.raw("round", "null")
	}
	return o.done()
}

// RoundJSON returns one round with all its bets (and, once revealed, the
// seed and each player's number), or "null" if unknown or pruned.
func RoundJSON(roundID uint64) string {
	r := getRound(roundID)
	if r == nil {
		return "null"
	}
	return roundJSON(r, runtime.ChainHeight(), true)
}

// PlayerJSON returns a player's balance, faucet status and recent bets.
func PlayerJSON(addr address) string {
	h := runtime.ChainHeight()
	o := newObj()
	o.str("address", addr.String())
	p := getPlayer(addr)
	if p == nil {
		p = &Player{}
	}
	o.num("balance", p.Balance)
	next := int64(0)
	if p.LastFaucet != 0 {
		next = p.LastFaucet + FaucetCooldown
	}
	o.num("nextFaucetAt", next)
	var bets []string
	for i := len(p.Rounds) - 1; i >= 0; i-- {
		r := getRound(p.Rounds[i])
		if r == nil {
			continue // pruned
		}
		if b := r.betOf(addr); b != nil {
			bo := newObj()
			bo.unum("round", r.ID)
			bo.str("phase", r.Phase(h))
			bo.raw("bet", betJSON(b))
			bets = append(bets, bo.done())
		}
	}
	o.raw("bets", "["+strings.Join(bets, ",")+"]")
	return o.done()
}

// StatsJSON returns how many times each number came out and the totals.
func StatsJSON() string {
	o := newObj()
	o.num("spins", totalSpins)
	o.num("staked", totalStaked)
	o.num("paid", totalPaid)
	counts := make([]string, len(numberCounts))
	for i, c := range numberCounts {
		counts[i] = strconv.FormatInt(c, 10)
	}
	o.raw("counts", "["+strings.Join(counts, ",")+"]")
	return o.done()
}

func paramsJSON() string {
	o := newObj()
	o.num("bettingBlocks", BettingBlocks)
	o.num("revealTimeout", RevealTimeout)
	o.num("minWager", MinWager)
	o.num("maxStake", MaxStake)
	o.num("maxWagers", MaxWagers)
	o.num("maxBetsPerRound", MaxBetsPerRound)
	o.num("faucetAmount", FaucetAmount)
	o.num("faucetCooldown", FaucetCooldown)
	return o.done()
}

func roundJSON(r *Round, h int64, withBets bool) string {
	o := newObj()
	o.unum("id", r.ID)
	o.str("phase", r.Phase(h))
	o.str("commit", r.Commit)
	o.num("openedAt", r.OpenedAt)
	o.num("closesAt", r.ClosesAt)
	timeoutAt := int64(0)
	if r.ClosesAt != 0 {
		timeoutAt = r.ClosesAt + RevealTimeout
	}
	o.num("timeoutAt", timeoutAt)
	if r.Revealed() {
		o.str("seed", r.Seed)
	} else {
		o.raw("seed", "null")
	}
	o.num("betCount", len(r.Bets))
	if withBets {
		bets := make([]string, len(r.Bets))
		for i, b := range r.Bets {
			bets[i] = betJSON(b)
		}
		o.raw("bets", "["+strings.Join(bets, ",")+"]")
	}
	return o.done()
}

func betJSON(b *Bet) string {
	o := newObj()
	o.str("player", b.Player.String())
	o.str("clientSeed", b.ClientSeed)
	o.str("wagers", b.Wagers)
	o.num("stake", b.Stake)
	o.num("maxPayout", b.MaxPayout)
	o.num("result", b.Result)
	o.num("payout", b.Payout)
	o.str("status", b.Status.String())
	return o.done()
}

// obj is a tiny JSON object builder (Gno has no encoding/json).
type obj struct{ parts []string }

func newObj() *obj { return &obj{} }

func (o *obj) raw(k, v string) { o.parts = append(o.parts, strconv.Quote(k)+":"+v) }
func (o *obj) str(k, v string) { o.raw(k, strconv.Quote(v)) }

func (o *obj) num(k string, v any) {
	switch n := v.(type) {
	case int:
		o.raw(k, strconv.Itoa(n))
	case int64:
		o.raw(k, strconv.FormatInt(n, 10))
	default:
		panic("obj.num: unsupported type")
	}
}

func (o *obj) unum(k string, v uint64) { o.raw(k, strconv.FormatUint(v, 10)) }
func (o *obj) done() string            { return "{" + strings.Join(o.parts, ",") + "}" }

// BlackjackJSON returns the blackjack table: parameters, the committed chain
// pool and the hands waiting for the house (what the croupier must reveal).
func BlackjackJSON() string {
	h := runtime.ChainHeight()
	o := newObj()
	o.num("height", h)
	o.num("epoch", epoch)
	o.num("pool", len(bjPool))
	o.num("active", bjActive.Size())
	o.unum("nextChainId", bjNextChainID)
	p := newObj()
	p.num("minBet", BJMinBet)
	p.num("maxBet", BJMaxBet)
	p.num("chainLength", BJChainLength)
	p.num("maxPool", BJMaxPool)
	p.num("revealTimeout", BJRevealTimeout)
	p.num("playerTimeout", BJPlayerTimeout)
	o.raw("params", p.done())
	var pending []string
	bjActive.Iterate("", "", func(_ string, v any) bool {
		hand := mustHand(v.(uint64))
		if hand.Phase == BJDeal || hand.Phase == BJHit || hand.Phase == BJDealer {
			pending = append(pending, handJSON(hand))
		}
		return false
	})
	o.raw("pending", "["+strings.Join(pending, ",")+"]")
	return o.done()
}

// HandJSON returns one hand with its cards and revealed links, or "null".
func HandJSON(handID uint64) string {
	hand := getHand(handID)
	if hand == nil {
		return "null"
	}
	return handJSON(hand)
}

// PlayerHandsJSON returns the player's open hand (or null) and recent hands.
func PlayerHandsJSON(addr address) string {
	o := newObj()
	if v := bjActive.Get(addr.String()); v != nil {
		o.raw("active", handJSON(mustHand(v.(uint64))))
	} else {
		o.raw("active", "null")
	}
	var recent []string
	hist := bjHistoryOf(addr)
	for i := len(hist) - 1; i >= 0; i-- {
		if hand := getHand(hist[i]); hand != nil {
			recent = append(recent, handJSON(hand))
		}
	}
	o.raw("recent", "["+strings.Join(recent, ",")+"]")
	return o.done()
}

func handJSON(h *Hand) string {
	o := newObj()
	o.unum("id", h.ID)
	o.str("player", h.Player.String())
	o.str("clientSeed", h.ClientSeed)
	o.num("bet", h.Bet)
	o.raw("doubled", strconv.FormatBool(h.Doubled))
	o.unum("chainId", h.ChainID)
	o.str("anchor", h.Anchor)
	links := make([]string, len(h.Links))
	for i, l := range h.Links {
		links[i] = strconv.Quote(l)
	}
	o.raw("links", "["+strings.Join(links, ",")+"]")
	o.raw("playerCards", intsJSON(h.PCards))
	o.raw("dealerCards", intsJSON(h.DCards))
	pt, ps := HandValue(h.PCards)
	dt, _ := HandValue(h.DCards)
	o.num("playerTotal", pt)
	o.raw("playerSoft", strconv.FormatBool(ps))
	o.num("dealerTotal", dt)
	o.str("phase", h.Phase)
	o.num("since", h.Since)
	o.str("outcome", h.Outcome)
	o.num("payout", h.Payout)
	o.num("maxPayout", h.MaxPayout)
	return o.done()
}

func intsJSON(xs []int) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.Itoa(x)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// CroupierJSON returns everything the house orchestrator needs in one
// query: the roulette table and the blackjack table.
func CroupierJSON() string {
	return `{"table":` + StateJSON() + `,"blackjack":` + BlackjackJSON() + `}`
}
