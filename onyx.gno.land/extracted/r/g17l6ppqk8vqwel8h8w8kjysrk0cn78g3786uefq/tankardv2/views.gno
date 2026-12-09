package tankardv2

import (
	"strconv"
	"strings"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

func jsonStr(s string) string {
	r := strings.NewReplacer(`\`, `\\`, `"`, `\"`, "\n", `\n`, "\r", `\r`, "\t", `\t`)
	return `"` + r.Replace(s) + `"`
}

func boolStr(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// BoardJSON lists every market, newest first, with house stats.
func BoardJSON() string {
	var b strings.Builder
	b.WriteString(`{"markets":[`)
	for i := len(marketIDs) - 1; i >= 0; i-- {
		if i < len(marketIDs)-1 {
			b.WriteString(",")
		}
		b.WriteString(marketJSON(marketIDs[i], nil, false))
	}
	b.WriteString(`],"count":` + strconv.Itoa(len(marketIDs)))
	b.WriteString(`,"treasury":` + itoa(treasuryTotal))
	b.WriteString(`,"bettors":` + strconv.Itoa(len(allBettors)))
	b.WriteString(`,"creatorBond":` + itoa(CreatorBond) + `,"proposeBond":` + itoa(ProposeBond))
	b.WriteString(`,"admin":"` + admin.String() + `"}`)
	return b.String()
}

// MarketJSON returns one market with settlement state and odds history; when
// bettor is non-empty it includes that address's positions.
func MarketJSON(mid uint64, bettor address) string {
	if markets[mid] == nil {
		return `{"error":"no such market"}`
	}
	return marketJSON(mid, &bettor, true)
}

func marketJSON(mid uint64, bettor *address, withHistory bool) string {
	m := markets[mid]
	s := settles[mid]
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + uitoa(m.ID))
	b.WriteString(`,"question":` + jsonStr(m.Question))
	b.WriteString(`,"category":` + jsonStr(m.Category))
	b.WriteString(`,"source":` + jsonStr(m.Source))
	b.WriteString(`,"closeTime":` + itoa(m.CloseTime.Unix()))
	b.WriteString(`,"createdAt":` + itoa(m.CreatedAt.Unix()))
	b.WriteString(`,"minBet":` + itoa(m.MinBet))
	b.WriteString(`,"status":"` + m.Status.String() + `"`)
	b.WriteString(`,"phase":"` + PhaseName(m, s) + `"`)
	b.WriteString(`,"acceptingBets":` + boolStr(m.IsAcceptingBets(now())))
	b.WriteString(`,"winningOutcome":` + strconv.Itoa(m.WinningOutcome))
	b.WriteString(`,"resolutionNote":` + jsonStr(m.ResolutionNote))
	b.WriteString(`,"totalPool":` + itoa(m.TotalPool()))
	b.WriteString(`,"bettors":` + strconv.Itoa(m.DistinctBettors))
	b.WriteString(`,"creator":"` + s.Creator.String() + `"`)
	b.WriteString(`,"challengeSecs":` + itoa(s.ChallengeSecs))
	b.WriteString(`,"proposal":`)
	if s.Phase >= PhaseProposed && s.ProposedAt > 0 {
		b.WriteString(`{"by":"` + s.Proposer.String() + `","outcome":` + strconv.Itoa(s.ProposedOutcome) +
			`,"at":` + itoa(s.ProposedAt) + `,"endsAt":` + itoa(s.ProposedAt+s.ChallengeSecs) +
			`,"bond":` + itoa(s.ProposerBond) + `,"note":` + jsonStr(s.ProposeNote) + `}`)
	} else {
		b.WriteString("null")
	}
	b.WriteString(`,"dispute":`)
	if s.DisputedAt > 0 {
		b.WriteString(`{"by":"` + s.Disputer.String() + `","outcome":` + strconv.Itoa(s.DisputedOutcome) +
			`,"at":` + itoa(s.DisputedAt) + `,"bond":` + itoa(s.DisputerBond) +
			`,"note":` + jsonStr(s.DisputeNote) + `,"ruling":` + jsonStr(s.Ruling) + `}`)
	} else {
		b.WriteString("null")
	}
	b.WriteString(`,"outcomes":[`)
	for i, o := range m.Outcomes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"name":` + jsonStr(o.Name) + `,"pool":` + itoa(o.Pool) +
			`,"probBps":` + itoa(m.ImpliedProbBps(i)) + `,"multiplier":"` + m.MultiplierText(i) + `"`)
		if bettor != nil {
			b.WriteString(`,"myStake":` + itoa(positions[posKeyOf(m.ID, *bettor, i)]))
		}
		b.WriteString("}")
	}
	b.WriteString("]")
	if bettor != nil {
		b.WriteString(`,"claimed":` + boolStr(claimed[stakeKeyOf(m.ID, *bettor)]))
		switch m.Status {
		case pm.Resolved:
			b.WriteString(`,"claimable":` + itoa(m.Payout(positions[posKeyOf(m.ID, *bettor, m.WinningOutcome)])))
		case pm.Void:
			b.WriteString(`,"claimable":` + itoa(stakeTotals[stakeKeyOf(m.ID, *bettor)]))
		}
	}
	if withHistory {
		b.WriteString(`,"history":[`)
		for i, h := range history[mid] {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"t":` + itoa(h.T) + `,"p":[`)
			for j, p := range h.Pools {
				if j > 0 {
					b.WriteString(",")
				}
				b.WriteString(itoa(p))
			}
			b.WriteString("]}")
		}
		b.WriteString("]")
	}
	b.WriteString("}")
	return b.String()
}

func profileJSON(p Profile) string {
	return `{"address":"` + p.Addr.String() + `","markets":` + strconv.Itoa(p.Markets) +
		`,"staked":` + itoa(p.Staked) + `,"net":` + itoa(p.Net) +
		`,"won":` + strconv.Itoa(p.Won) + `,"lost":` + strconv.Itoa(p.Lost) +
		`,"open":` + strconv.Itoa(p.Open) + `,"refunded":` + strconv.Itoa(p.Refund) +
		`,"hitRate":` + strconv.Itoa(p.HitRatePct()) + `,"title":"` + p.Title() + `"}`
}

// ProfileJSON returns one forecaster's record and the markets they joined.
func ProfileJSON(addr address) string {
	p := ProfileOf(addr)
	var b strings.Builder
	b.WriteString(`{"profile":` + profileJSON(p) + `,"marketIds":[`)
	for i, mid := range participated[addr] {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(uitoa(mid))
	}
	b.WriteString("]}")
	return b.String()
}

// LeaderboardJSON returns the top forecasters by net winnings.
func LeaderboardJSON(n int) string {
	var b strings.Builder
	b.WriteString(`{"leaders":[`)
	for i, p := range Leaderboard(n) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(profileJSON(p))
	}
	b.WriteString("]}")
	return b.String()
}

// ActivityJSON returns the recent activity feed, newest first.
func ActivityJSON() string {
	var b strings.Builder
	b.WriteString(`{"events":[`)
	for i := len(activity) - 1; i >= 0; i-- {
		e := activity[i]
		if i < len(activity)-1 {
			b.WriteString(",")
		}
		b.WriteString(`{"t":` + itoa(e.T) + `,"kind":"` + e.Kind + `","market":` + uitoa(e.Mid) +
			`,"who":"` + e.Who.String() + `","text":` + jsonStr(e.Text) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}
