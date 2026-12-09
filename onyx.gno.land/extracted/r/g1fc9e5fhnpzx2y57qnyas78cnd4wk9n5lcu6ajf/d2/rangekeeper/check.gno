package rangekeeper

import (
	"time"

	"gno.land/p/nt/ufmt/v0"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/d2/rangemath"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/r/gnoswap/pool"
)

// status is what check found out about one position.
type status struct {
	Ready    bool
	Reason   string
	Spot     int32      // pool tick now
	SqrtSpot *u256.Uint // pool price now
	Side     rm.Side    // where the price is against the range
	Average  int32      // average tick over the owner's wait window
	Recent   int32      // average tick over the last minute
	ReadyAt  int64      // earliest unix time a move could happen, if known
}

// check decides whether a keeper may move g right now. A move needs all of:
//
//   - the price is outside the range;
//   - the owner has not paused moves, and the last move was at least the
//     wait window ago;
//   - GnoSwap's oracle shows the average price over the wait window was
//     outside on the same side, so a short spike cannot trigger a move;
//   - the price is within the owner's slippage of its one-minute average,
//     so it was not pushed in this transaction (GnoSwap's oracle cannot see a
//     same-transaction swap, and refuses to answer when its history is too
//     short).
func check(g *Guard, now int64) status {
	st := status{}
	if !g.Active {
		st.Reason = "withdrawn by its owner"
		return st
	}
	tick, err := pool.GetSlot0Tick(g.PoolKey)
	if err != nil {
		st.Reason = "cannot read the pool: " + err.Error()
		return st
	}
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(g.PoolKey)
	if err != nil {
		st.Reason = "cannot read the pool: " + err.Error()
		return st
	}
	st.Spot = tick
	st.SqrtSpot = u256.MustFromDecimal(sqrtStr)
	st.Side = rm.SideOf(tick, g.Lower, g.Upper)

	if st.Side == rm.Inside {
		st.Reason = "in range and earning fees"
		return st
	}
	if g.Rules.Paused {
		st.Reason = "out of range, but its owner paused moves"
		return st
	}
	wait := int64(g.Rules.WaitMinutes) * 60
	if g.LastMove > 0 && now-g.LastMove < wait {
		st.ReadyAt = g.LastMove + wait
		st.Reason = ufmt.Sprintf("out of range, but it was moved %s ago; the next move can come %s after the last",
			duration(now-g.LastMove), duration(wait))
		return st
	}

	avg, _, err := pool.OracleConsult(g.PoolKey, uint32(wait))
	if err != nil {
		st.Reason = ufmt.Sprintf("out of range, but GnoSwap's oracle cannot show the price stayed out for %s yet (a swap landed in that window, or the pool keeps too little price history)",
			duration(wait))
		return st
	}
	st.Average = avg
	if rm.SideOf(avg, g.Lower, g.Upper) != st.Side {
		st.Reason = ufmt.Sprintf("out of range, but for less than %s on average; waiting", duration(wait))
		return st
	}

	recent, _, err := pool.OracleConsult(g.PoolKey, recentWindow)
	if err != nil {
		st.Reason = "out of range, but the price moved in the last minute; waiting for it to settle"
		return st
	}
	st.Recent = recent
	if gap := rm.TicksApart(tick, recent); gap > int64(g.Rules.SlippageBps) {
		st.Reason = ufmt.Sprintf("out of range, but the price is %d ticks from its one-minute average, more than the owner's %d bps limit; waiting",
			gap, g.Rules.SlippageBps)
		return st
	}

	st.Ready = true
	st.Reason = ufmt.Sprintf("price %s the range for at least %s", sideWords(st.Side), duration(wait))
	return st
}

func sideWords(s rm.Side) string {
	if s == rm.Below {
		return "below"
	}
	return "above"
}

// duration prints seconds as "45 s", "12 min" or "3 h 5 min".
func duration(secs int64) string {
	if secs < 60 {
		return ufmt.Sprintf("%d s", secs)
	}
	mins := secs / 60
	if mins < 60 {
		return ufmt.Sprintf("%d min", mins)
	}
	h := mins / 60
	m := mins % 60
	if m == 0 {
		return ufmt.Sprintf("%d h", h)
	}
	return ufmt.Sprintf("%d h %d min", h, m)
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("Jan 2, 15:04 UTC")
}
