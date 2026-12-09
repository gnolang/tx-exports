package tankardv3

import "gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"

// Profile is a forecaster's record, computed from the market state so it
// never depends on whether they have claimed yet.
type Profile struct {
	Addr    address
	Markets int
	Staked  int64
	Net     int64 // payouts minus stakes over settled markets
	Won     int
	Lost    int
	Open    int
	Refund  int
}

// HitRatePct is won / (won + lost) in whole percent, or -1 with no settled markets.
func (p Profile) HitRatePct() int {
	if p.Won+p.Lost == 0 {
		return -1
	}
	return p.Won * 100 / (p.Won + p.Lost)
}

// Title is the tavern rank earned by the record.
func (p Profile) Title() string {
	switch {
	case p.Won+p.Lost >= 3 && p.HitRatePct() >= 60 && p.Net > 0:
		return "Sharp"
	case p.Staked >= 10000000:
		return "Whale"
	case p.Markets >= 3:
		return "Regular"
	case p.Markets >= 1:
		return "Newcomer"
	}
	return "Stranger"
}

// ProfileOf computes addr's record.
func ProfileOf(addr address) Profile {
	p := Profile{Addr: addr}
	for _, mid := range participated[addr] {
		m := markets[mid]
		st := stakeTotals[stakeKeyOf(mid, addr)]
		p.Markets++
		p.Staked += st
		switch m.Status {
		case pm.Resolved:
			ws := positions[posKeyOf(mid, addr, m.WinningOutcome)]
			if ws > 0 {
				p.Won++
				p.Net += m.Payout(ws) - st
			} else {
				p.Lost++
				p.Net -= st
			}
		case pm.Void:
			p.Refund++
		default:
			p.Open++
		}
	}
	return p
}

// Leaderboard returns up to n profiles ranked by net winnings.
func Leaderboard(n int) []Profile {
	out := make([]Profile, 0, len(allBettors))
	for _, a := range allBettors {
		out = append(out, ProfileOf(a))
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && better(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	if n > 0 && len(out) > n {
		out = out[:n]
	}
	return out
}

func better(a, b Profile) bool {
	if a.Net != b.Net {
		return a.Net > b.Net
	}
	return a.Addr.String() < b.Addr.String()
}

// Public read helpers.
func GetMarket(mid uint64) *pm.Market { return markets[mid] }
func GetSettle(mid uint64) *Settle    { return settles[mid] }
func MarketCount() int                { return len(marketIDs) }
func TreasuryTotal() int64            { return treasuryTotal }
func AdminAddress() address           { return admin }
func PositionOf(mid uint64, a address, outcome int) int64 {
	return positions[posKeyOf(mid, a, outcome)]
}
func StakeTotalOf(mid uint64, a address) int64 { return stakeTotals[stakeKeyOf(mid, a)] }
func HasClaimed(mid uint64, a address) bool    { return claimed[stakeKeyOf(mid, a)] }

// PhaseName is the human phase of a market right now.
func PhaseName(m *pm.Market, s *Settle) string {
	switch m.Status {
	case pm.Resolved:
		return "resolved"
	case pm.Void:
		return "void"
	}
	switch s.Phase {
	case PhaseClaims:
		last := s.Claims[len(s.Claims)-1]
		if nowUnix() >= last.At+s.ChallengeSecs {
			return "finalizable"
		}
		if len(s.Claims) == 1 {
			return "proposed"
		}
		return "disputed"
	case PhaseCourt:
		return "court"
	}
	if m.IsAcceptingBets(now()) {
		return "betting"
	}
	return "awaiting"
}
