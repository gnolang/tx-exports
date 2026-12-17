
package proposal_inspector

import "strconv"

// Check compares a supplied GovDAO roster with the current and proposed MsgRun
// lists. It does not vote, change access, or claim the supplied lists are live.
type Review struct {
	AlreadyMember bool
	CoveredNow bool
	CoveredByProposal bool
	CurrentTierOneCovered int
	ProjectedTierOneCovered int
	OtherNewListed []address
	KnownLosingAccess []address
	OpensGate bool
	RestrictsOpenGate bool
}

func table(xs []address) (map[address]bool, bool) {
	if len(xs) > 128 {
		return nil, false
	}
	m := make(map[address]bool)
	for _, x := range xs {
		if !x.IsValid() || m[x] {
			return nil, false
		}
		m[x] = true
	}
	return m, true
}

func passes(m map[address]bool, a address) bool {
	return len(m) == 0 || m[a]
}

// Check is a read-only comparison for applications that already obtained trusted lists.
// Empty submission lists mean the gate is open, not that nobody can submit.
func Check(candidate address, roster, current, proposed []address) (Review, string) {
	r, rok := table(roster)
	c, cok := table(current)
	p, pok := table(proposed)
	if !candidate.IsValid() || !rok || !cok || !pok || len(r) == 0 {
		return Review{}, "invalid candidate or incomplete evidence"
	}
	out := Review{
		AlreadyMember: r[candidate],
		CoveredNow: passes(c, candidate),
		CoveredByProposal: passes(p, candidate),
		OpensGate: len(c) != 0 && len(p) == 0,
		RestrictsOpenGate: len(c) == 0 && len(p) != 0,
	}
	for _, a := range roster {
		if passes(c,a) { out.CurrentTierOneCovered++ }
		if passes(p,a) { out.ProjectedTierOneCovered++ }
	}
	for _, a := range proposed {
		if a != candidate && !c[a] { out.OtherNewListed = append(out.OtherNewListed,a) }
	}
	seen := make(map[address]bool)
	for _, a := range roster { seen[a] = true; if passes(c,a) && !passes(p,a) { out.KnownLosingAccess = append(out.KnownLosingAccess,a) } }
	for _, a := range current { if !seen[a] && !passes(p,a) { out.KnownLosingAccess = append(out.KnownLosingAccess,a) }; seen[a]=true }
	if !seen[candidate] && passes(c,candidate) && !passes(p,candidate) { out.KnownLosingAccess = append(out.KnownLosingAccess,candidate) }
	return out,""
}

func resultText(a address) string {
	r,why := Check(a,exampleRoster,exampleCurrent,exampleProposed)
	if why!="" { return "Can't verify: "+why+"\n" }
	s := "Known Tier 1 coverage: "+strconv.Itoa(r.CurrentTierOneCovered)+" now; "+strconv.Itoa(r.ProjectedTierOneCovered)+" if #21 executes.\n\n"
	if r.AlreadyMember { s += "This address is already a Tier 1 member. " } else { s += "This address is not in the recorded Tier 1 roster. " }
	if r.CoveredByProposal { s += "The proposed list would let it pass the submission gate." } else { s += "The proposed list would still miss this address. If intended, add it without dropping existing entries." }
	return s+"\n\n"
}

// Render replays a recorded public mainnet snapshot on the Onyx testnet. The
// example is not a lookup of current Onyx or mainnet membership.
func Render(path string) string {
	head := "# Proposal Inspector\n\nAdmission and submission access are separate. This Onyx realm runs the reusable check over a recorded mainnet case: [GovDAO proposal #21](https://gno.land/r/gov/dao:21), block "+exampleHeight+". No contract permission is changed.\n\n"
	if path!="" && path!="covered" && path!="missed" { return head+"Use :covered or :missed for an example.\n" }
	if path=="covered" { return head+"## Existing member the fix covers\n\n"+resultText(exampleCovered) }
	if path=="missed" { return head+"## Candidate the fix misses\n\n"+resultText(exampleMissed) }
	return head+"## Existing member the fix covers\n\n"+resultText(exampleCovered)+"## Candidate the fix misses\n\n"+resultText(exampleMissed)+"The exported Check function can be reused from another Gno realm or package.\n"
}

