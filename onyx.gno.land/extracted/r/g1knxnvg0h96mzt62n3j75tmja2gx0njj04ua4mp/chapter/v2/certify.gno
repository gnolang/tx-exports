package chapter

import (
	"chain"
	"strconv"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// Certify computes and stores the result once the reveal deadline has
// passed. Anyone can call it, including other realms, and it works only
// once. Counting happened during Reveal, so this is O(candidates).
// Only an Elected result writes a new office term.
func Certify(cur realm, orgSlug, electionID string) string {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	e := mustElection(orgSlug, electionID)
	now := time.Now().Unix()
	assertNotCancelled(e)
	if e.certified {
		panic(ErrAlreadyCertified)
	}
	if now < e.tt.RevealEnd {
		panic(ErrCertifyTooEarly)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}

	tallies := make([]el.Tally, 0, e.counts.Size())
	e.counts.Iterate("", "", func(key string, value any) bool {
		tallies = append(tallies, el.Tally{Candidate: key, Votes: value.(int)})
		return false
	})
	out := el.PickOutcome(tallies, e.opened, e.quorum)

	r := result{
		status:      out.Status,
		reason:      out.Reason,
		topVotes:    out.Top,
		committed:   e.sealed,
		revealed:    e.opened,
		certifiedAt: now,
		rollHash:    e.rollHash,
	}
	if out.Status == el.StatusElected {
		r.winner = address(out.Winner)
	}
	for _, t := range out.Tied {
		r.tied = append(r.tied, address(t))
	}
	e.result = r
	e.certified = true

	if out.Status == el.StatusElected {
		o := mustOrg(orgSlug)
		off := o.offices.Get(e.office).(*office)
		off.terms = append(off.terms, term{holder: r.winner, electionID: e.id, from: now})
	}
	chain.Emit("Certified", "org", orgSlug, "election", electionID,
		"status", out.Status.String(), "winner", r.winner.String(),
		"revealed", strconv.Itoa(r.revealed), "committed", strconv.Itoa(r.committed))
	return out.Status.String()
}
