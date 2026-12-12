package seedsquare

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// GetRoundCount returns the total number of rounds created.
func GetRoundCount() uint64 {
	return nextRoundID
}

// GetUserContribution returns the total ugnot contributed by addr in roundID.
func GetUserContribution(roundID uint64, addr address) int64 {
	r, ok := roundsByID.Get(idKey(roundID)).(*Round)
	if !ok {
		return 0
	}
	return r.ContributorTotals[addr.String()]
}

// IsProjectFunded reports whether a project received positive matching after finalization.
func IsProjectFunded(roundID, projectID uint64) bool {
	r, okR := roundsByID.Get(idKey(roundID)).(*Round)
	p, okP := projectsByID.Get(idKey(projectID)).(*Project)
	if !okR || !okP {
		return false
	}
	if p.RoundID != roundID {
		return false
	}
	if r.Status != StatusFinalized && r.Status != StatusCompleted {
		return false
	}
	return p.MatchedAmount > 0
}

// GetProjectAddresses returns owner and payout addresses for cross-realm verification.
func GetProjectAddresses(roundID, projectID uint64) (owner, payout address, ok bool) {
	p, found := projectsByID.Get(idKey(projectID)).(*Project)
	if !found {
		return "", "", false
	}
	if p.RoundID != roundID {
		return "", "", false
	}
	return p.Owner, p.PayoutAddress, true
}

// GetRoundTitle returns the round title or empty string if missing.
func GetRoundTitle(roundID uint64) string {
	r, ok := roundsByID.Get(idKey(roundID)).(*Round)
	if !ok {
		return ""
	}
	return r.Title
}

// GetRoundJSON serializes full round state, projects, and contribution records for ABCI qeval.
func GetRoundJSON(roundID uint64) string {
	r := mustGetRound(roundID)
	var b strings.Builder

	b.WriteString(`{"id":` + strconv.FormatUint(r.ID, 10))
	b.WriteString(`,"title":"` + escapeJSON(r.Title) + `"`)
	b.WriteString(`,"description":"` + escapeJSON(r.Description) + `"`)
	b.WriteString(`,"organizer":"` + r.Organizer.String() + `"`)
	b.WriteString(`,"mode":` + strconv.Itoa(int(r.Mode)))
	b.WriteString(`,"matchingPool":` + strconv.FormatInt(r.MatchingPool, 10))
	b.WriteString(`,"startBlock":` + strconv.FormatInt(r.StartBlock, 10))
	b.WriteString(`,"endBlock":` + strconv.FormatInt(r.EndBlock, 10))
	b.WriteString(`,"currentBlock":` + strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"convictionMaxBPS":` + strconv.FormatInt(r.ConvictionMaxBPS, 10))
	b.WriteString(`,"pairwiseM":` + strconv.FormatInt(r.PairwiseM, 10))
	b.WriteString(`,"maxCapBPS":` + strconv.FormatInt(r.MaxCapBPS, 10))
	b.WriteString(`,"status":"` + r.Status.String() + `"`)
	b.WriteString(`,"unclaimedRemainder":` + strconv.FormatInt(r.UnclaimedRemainder, 10))
	b.WriteString(`,"remainderClaimed":` + strconv.FormatBool(r.RemainderClaimed))

	b.WriteString(`,"projects":[`)
	for i, pid := range r.ProjectIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		p := mustGetProject(pid)
		b.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10))
		b.WriteString(`,"owner":"` + p.Owner.String() + `"`)
		b.WriteString(`,"payoutAddress":"` + p.PayoutAddress.String() + `"`)
		b.WriteString(`,"title":"` + escapeJSON(p.Title) + `"`)
		b.WriteString(`,"summary":"` + escapeJSON(p.Summary) + `"`)
		b.WriteString(`,"repoURL":"` + escapeJSON(p.RepoURL) + `"`)
		b.WriteString(`,"approved":` + strconv.FormatBool(p.Approved))
		b.WriteString(`,"directTotal":` + strconv.FormatInt(p.DirectTotal, 10))
		b.WriteString(`,"effectiveTotal":` + strconv.FormatInt(p.EffectiveTotal, 10))
		b.WriteString(`,"matchedAmount":` + strconv.FormatInt(p.MatchedAmount, 10))
		b.WriteString(`,"uniqueDonors":` + strconv.Itoa(p.UniqueDonors))
		b.WriteString(`,"score":` + strconv.FormatUint(p.Score, 10))
		b.WriteString(`,"claimed":` + strconv.FormatBool(p.Claimed) + `}`)
	}

	b.WriteString(`],"contributions":[`)
	for i, c := range r.Contributions {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"contributor":"` + escapeJSON(c.Contributor) + `"`)
		b.WriteString(`,"projectId":` + strconv.FormatUint(c.ProjectID, 10))
		b.WriteString(`,"amount":` + strconv.FormatInt(c.Amount, 10))
		b.WriteString(`,"blockHeight":` + strconv.FormatInt(c.BlockHeight, 10) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func escapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\':
			b.WriteString(`\\`)
		case '"':
			b.WriteString(`\"`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c >= 0x20 {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}
