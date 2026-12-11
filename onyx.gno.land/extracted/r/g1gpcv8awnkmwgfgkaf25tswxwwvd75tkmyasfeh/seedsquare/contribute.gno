package seedsquare

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/qfmath"
)

// Contribute sends ugnot to an approved project inside an active round.
func Contribute(cur realm, roundID, projectID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}

	r := mustGetRound(roundID)
	if r.Status != StatusOpen {
		panic("round is not open")
	}
	height := runtime.ChainHeight()
	if height > r.EndBlock {
		panic("round contribution period has ended")
	}

	p := mustGetProject(projectID)
	if p.RoundID != roundID {
		panic("project does not belong to round")
	}
	if !p.Approved {
		panic("project is not approved")
	}

	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt < MinContributionUgnot {
		panic("minimum contribution is 100000 ugnot")
	}

	donor := cur.Previous().Address().String()
	if _, exists := r.ContributorTotals[donor]; !exists {
		if len(r.ContributorTotals) >= MaxContributorsPerRound {
			panic("max contributors per round reached")
		}
	}

	alreadyContributedToProject := false
	for _, c := range r.Contributions {
		if c.ProjectID == projectID && c.Contributor == donor {
			alreadyContributedToProject = true
			break
		}
	}
	if !alreadyContributedToProject {
		p.UniqueDonors++
	}

	r.ContributorTotals[donor] += amt
	r.Contributions = append(r.Contributions, qfmath.ContributionInput{
		Contributor: donor,
		ProjectID:   projectID,
		Amount:      amt,
		BlockHeight: height,
	})
	p.DirectTotal += amt

	saveProject(p)
	saveRound(r)
}
