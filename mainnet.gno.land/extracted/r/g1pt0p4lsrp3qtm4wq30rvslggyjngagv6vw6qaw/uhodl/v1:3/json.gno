package uhodl

import (
	"strconv"
	"strings"
	"time"
)

// JSON views for web frontends, served through Render:
//
//	"json/stats"          totals, current block time and rules
//	"json/goal/<id>"      one goal
//	"json/saver/<addr>"   every goal of one saver, newest first
//	"json/latest"         the 20 newest goals
//	"json/proof/<addr>"   one saver's Proof of HODL
//
// Amounts are in ugnot, times are unix seconds.
func renderJSON(parts []string) string {
	switch {
	case len(parts) == 2 && parts[1] == "stats":
		return statsJSON()
	case len(parts) == 2 && parts[1] == "latest":
		var items []string
		goals.ReverseIterate("", "", func(_ string, v any) bool {
			items = append(items, goalJSON(v.(*Goal)))
			return len(items) >= 20
		})
		return `{"goals":[` + strings.Join(items, ",") + `]}`
	case len(parts) == 3 && parts[1] == "goal":
		id, err := strconv.ParseUint(parts[2], 10, 64)
		if err != nil {
			return `{"error":"bad id"}`
		}
		g := getGoal(id)
		if g == nil {
			return `{"error":"not found"}`
		}
		return goalJSON(g)
	case len(parts) == 3 && parts[1] == "proof":
		return proofJSON(address(parts[2]))
	case len(parts) == 3 && parts[1] == "saver":
		ids := ownerGoals(address(parts[2]))
		items := make([]string, 0, len(ids))
		for i := len(ids) - 1; i >= 0; i-- {
			items = append(items, goalJSON(getGoal(ids[i])))
		}
		return `{"goals":[` + strings.Join(items, ",") + `]}`
	}
	return `{"error":"unknown path"}`
}

func statsJSON() string {
	var b strings.Builder
	b.WriteString(`{"now":` + i64(time.Now().Unix()))
	b.WriteString(`,"totalLocked":` + i64(totalShares))
	b.WriteString(`,"activeGoals":` + strconv.Itoa(activeCount))
	b.WriteString(`,"goals":` + strconv.Itoa(goals.Size()))
	b.WriteString(`,"pool":` + i64(PoolSize()))
	b.WriteString(`,"kept":` + strconv.Itoa(keptCount))
	b.WriteString(`,"broken":` + strconv.Itoa(brokenCount))
	b.WriteString(`,"totalSaved":` + i64(totalSaved))
	b.WriteString(`,"totalPenalties":` + i64(totalPenalties))
	b.WriteString(`,"totalBonusPaid":` + i64(totalBonusPaid))
	b.WriteString(`,"penaltyBps":` + i64(PenaltyBps))
	b.WriteString(`,"minDeposit":` + i64(MinDeposit))
	b.WriteString(`,"minLockDays":` + strconv.Itoa(MinLockDays))
	b.WriteString(`,"maxLockDays":` + strconv.Itoa(MaxLockDays))
	b.WriteString(`,"maxNameLen":` + strconv.Itoa(MaxNameLen))
	b.WriteString(`,"admin":` + jsonStr(admin.String()))
	b.WriteString(`,"rewardPool":` + i64(rewardPool))
	b.WriteString(`,"rewardReserved":` + i64(rewardReserved))
	b.WriteString(`,"rewardFunded":` + i64(rewardFunded))
	b.WriteString(`,"rewardPaid":` + i64(rewardPaid))
	b.WriteString(`,"rewardRefilled":` + i64(rewardRefilled))
	b.WriteString(`,"realmDeposits":` + strconv.Itoa(realmDeposits))
	b.WriteString(`,"realmDeposited":` + i64(realmDeposited))
	b.WriteString(`,"address":` + jsonStr(selfAddr.String()))
	b.WriteString(`,"plansPaused":` + strconv.FormatBool(plansPaused))
	b.WriteString(`,"plans":[`)
	for i, d := range planDays {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"days":` + strconv.Itoa(d) + `,"rateBps":` + i64(planRates[d]) + `,"maxDeposit":` + i64(MaxPlanDeposit(d)) + `}`)
	}
	b.WriteString("]")
	b.WriteString("}")
	return b.String()
}

func goalJSON(g *Goal) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(g.ID, 10))
	b.WriteString(`,"owner":` + jsonStr(g.Owner.String()))
	b.WriteString(`,"name":` + jsonStr(g.Name))
	b.WriteString(`,"status":` + jsonStr(g.Status.String()))
	b.WriteString(`,"target":` + i64(g.Target))
	b.WriteString(`,"balance":` + i64(g.Balance))
	b.WriteString(`,"pendingBonus":` + i64(PendingBonus(g.ID)))
	b.WriteString(`,"createdAt":` + i64(g.CreatedAt.Unix()))
	b.WriteString(`,"unlockAt":` + i64(g.UnlockAt.Unix()))
	b.WriteString(`,"deposits":` + strconv.Itoa(g.Deposits))
	b.WriteString(`,"gifts":` + strconv.Itoa(g.Gifts))
	b.WriteString(`,"giftTotal":` + i64(g.GiftTotal))
	b.WriteString(`,"streak":` + strconv.Itoa(g.Streak))
	b.WriteString(`,"bestStreak":` + strconv.Itoa(g.BestStreak))
	closed := int64(0)
	if g.Status != Active {
		closed = g.ClosedAt.Unix()
	}
	b.WriteString(`,"closedAt":` + i64(closed))
	b.WriteString(`,"paidOut":` + i64(g.PaidOut))
	b.WriteString(`,"bonus":` + i64(g.Bonus))
	b.WriteString(`,"penalty":` + i64(g.Penalty))
	b.WriteString(`,"forfeit":` + i64(g.Forfeit))
	b.WriteString(`,"plan":` + strconv.Itoa(g.Plan))
	b.WriteString(`,"rateBps":` + i64(g.RateBps))
	b.WriteString(`,"reward":` + i64(g.Reward))
	b.WriteString(`,"rewardForfeit":` + i64(g.RewardForfeit))
	b.WriteString("}")
	return b.String()
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// jsonStr quotes s as a JSON string.
func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 || r == 0x2028 || r == 0x2029 || r == '<' || r == '>' || r == '&' {
				h := strconv.FormatInt(int64(r), 16)
				b.WriteString(`\u` + strings.Repeat("0", 4-len(h)) + h)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func proofJSON(owner address) string {
	if !owner.IsValid() {
		return `{"error":"bad address"}`
	}
	kept, broken, keptU, brokenU := Record(owner)
	conv := Conviction(owner)
	return `{"address":"` + owner.String() + `","locked":` + i64(LockedFor(owner, 0)) +
		`,"locked30":` + i64(LockedFor(owner, 30)) + `,"conviction":` + i64(conv) +
		`,"tier":"` + tierFor(conv) + `","kept":` + strconv.Itoa(kept) + `,"broken":` + strconv.Itoa(broken) +
		`,"keptUgnot":` + i64(keptU) + `,"brokenUgnot":` + i64(brokenU) + `,"now":` + i64(time.Now().Unix()) + `}`
}
