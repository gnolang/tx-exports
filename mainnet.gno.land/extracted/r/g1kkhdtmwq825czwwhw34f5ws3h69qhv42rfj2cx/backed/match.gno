package backed

// Sponsor matching: one sponsor per campaign funds a budget up front. Every
// contribution made afterwards is matched one for one until the budget runs
// out. The sponsor gets back what was not used, and everything when a goal
// campaign fails.

import (
	"chain"
	"time"
)

type matching struct {
	sponsor  address
	name     string
	budget   int64
	used     int64
	returned int64
}

// FundMatch adds the attached ugnot to a campaign's matching budget.
func FundMatch(cur realm, campaignID uint64, name string) {
	sponsor := userCaller(cur)
	c := mustCampaign(campaignID)
	assertOpen(c)
	amount := sentCoins()
	if amount < MinPrice || amount > MaxPrice {
		panic("send between 1 and 1,000,000 GNOT")
	}
	if c.match == nil {
		c.match = &matching{sponsor: sponsor, name: cleanLine(name, "sponsor name", MaxTierName)}
	} else if c.match.sponsor != sponsor {
		panic("this campaign already has a sponsor")
	}
	c.match.budget += amount
	held += amount
	chain.Emit("MatchFunded", "campaign", num(c.id), "sponsor", sponsor.String(), "amount", i64(amount))
}

// ReclaimMatch returns the sponsor's unused budget once the campaign is over.
// When a goal campaign failed, the matched amount comes back too.
func ReclaimMatch(cur realm, campaignID uint64) int64 {
	refuseCoins(cur)
	c := mustCampaign(campaignID)
	c.settle()
	m := c.match
	if m == nil {
		panic("this campaign has no sponsor")
	}
	if cur.Previous().Address() != m.sponsor {
		panic("only the sponsor can reclaim the budget")
	}
	over := time.Now().Unix() >= c.deadline
	if !over {
		panic("the campaign is still open")
	}
	amount := m.budget - m.used - m.returned
	if c.model == ModelGoal && c.status == StatusFailed {
		amount = m.budget - m.returned
	}
	if amount <= 0 {
		panic("nothing left to reclaim")
	}
	m.returned += amount
	held -= amount
	pay(cur, m.sponsor, amount)
	chain.Emit("MatchReturned", "campaign", num(c.id), "sponsor", m.sponsor.String(), "amount", i64(amount))
	return amount
}

// takeMatch consumes matching budget for a contribution and returns the part
// the sponsor adds to it.
func (c *campaign) takeMatch(amount int64) int64 {
	m := c.match
	if m == nil {
		return 0
	}
	left := m.budget - m.used - m.returned
	if left < amount {
		amount = left
	}
	if amount <= 0 {
		return 0
	}
	m.used += amount
	c.matched += amount
	return amount
}
