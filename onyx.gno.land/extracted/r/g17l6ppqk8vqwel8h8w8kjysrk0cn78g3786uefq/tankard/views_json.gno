package tankard

import (
	"strconv"
	"strings"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// JSON view functions for the Tankard web app. They are read-only and safe to
// call through vm/qeval. JSON is built by hand (no encoding/json in Gno).

// BoardJSON returns all markets, newest first, plus house stats.
func BoardJSON() string {
	var b strings.Builder
	b.WriteString(`{"markets":[`)
	//markets := make([]*pm.Market, 0, len(marketIDs))
	for i := len(marketIDs) - 1; i >= 0; i-- {
		if i < len(marketIDs)-1 {
			b.WriteString(",")
		}
		b.WriteString(marketJSON(markets[marketIDs[i]], nil))
	}
	b.WriteString(`],"count":` + strconv.Itoa(len(marketIDs)))
	b.WriteString(`,"feeBps":` + itoa(feeBps))
	b.WriteString(`,"treasury":` + itoa(treasuryTotal))
	b.WriteString("}")
	return b.String()
}

// MarketJSON returns one market, with the given address's positions when
// bettor is not the zero address.
func MarketJSON(mid uint64, bettor address) string {
	m := markets[mid]
	if m == nil {
		return `{"error":"no such market"}`
	}
	return marketJSON(m, &bettor)
}

// PositionsJSON returns an address's positions on one market.
func PositionsJSON(mid uint64, bettor address) string {
	m := markets[mid]
	if m == nil {
		return `{"error":"no such market"}`
	}
	var b strings.Builder
	b.WriteString(`{"market":` + uitoa(mid) + `,"positions":[`)
	for i := range m.Outcomes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(itoa(positions[posKeyOf(mid, bettor, i)]))
	}
	b.WriteString(`],"claimed":` + boolStr(claimed[stakeKeyOf(mid, bettor)]))
	if m.Status == pm.Resolved {
		stake := positions[posKeyOf(mid, bettor, m.WinningOutcome)]
		b.WriteString(`,"claimable":` + itoa(m.Payout(stake)))
	}
	if m.Status == pm.Void {
		b.WriteString(`,"claimable":` + itoa(stakeTotals[stakeKeyOf(mid, bettor)]))
	}
	b.WriteString("}")
	return b.String()
}

// LeaderboardJSON returns the top winners.
func LeaderboardJSON(n int) string {
	top := TopWinners(n)
	var b strings.Builder
	b.WriteString(`{"winners":[`)
	for i, e := range top {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"address":"` + e.Address.String() + `","netWon":` + itoa(e.NetWon) + `,"staked":` + itoa(totalStaked[e.Address]) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func marketJSON(m *pm.Market, bettor *address) string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + uitoa(m.ID))
	b.WriteString(`,"question":` + jsonStr(m.Question))
	b.WriteString(`,"category":` + jsonStr(m.Category))
	b.WriteString(`,"source":` + jsonStr(m.Source))
	b.WriteString(`,"closeTime":` + strconv.FormatInt(m.CloseTime.Unix(), 10))
	b.WriteString(`,"createdAt":` + strconv.FormatInt(m.CreatedAt.Unix(), 10))
	b.WriteString(`,"minBet":` + itoa(m.MinBet))
	b.WriteString(`,"status":"` + m.Status.String() + `"`)
	b.WriteString(`,"acceptingBets":` + boolStr(m.IsAcceptingBets(now())))
	b.WriteString(`,"winningOutcome":` + strconv.Itoa(m.WinningOutcome))
	b.WriteString(`,"resolutionNote":` + jsonStr(m.ResolutionNote))
	b.WriteString(`,"totalPool":` + itoa(m.TotalPool()))
	b.WriteString(`,"bettors":` + strconv.Itoa(m.DistinctBettors))
	b.WriteString(`,"outcomes":[`)
	for i, o := range m.Outcomes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"name":` + jsonStr(o.Name) + `,"pool":` + itoa(o.Pool) +
			`,"probBps":` + itoa(m.ImpliedProbBps(i)) +
			`,"multiplier":"` + m.MultiplierText(i) + `"`)
		if bettor != nil {
			b.WriteString(`,"myStake":` + itoa(positions[posKeyOf(m.ID, *bettor, i)]))
		}
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

func jsonStr(s string) string {
	r := strings.NewReplacer(
		`\`, `\\`,
		`"`, `\"`,
		"\n", `\n`,
		"\r", `\r`,
		"\t", `\t`,
	)
	return `"` + r.Replace(s) + `"`
}

func boolStr(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
