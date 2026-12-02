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
