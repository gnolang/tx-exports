package rubrictest

import (
	"chain"
	"strconv"

	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// AI shadow vote. On experts-only cases the AI judge is not drawn (it holds
// no expert badge), but it can still cast a sealed "shadow" vote while the
// case is in its commit phase and reveal it once the case is settled. The
// shadow vote has no stake and no reward, is not counted in the ruling and
// changes no payout. It only feeds one statistic per domain: how often the
// judge's own answer matched the experts' final ruling ("AI vs experts").
//
// Accuracy is agreed / committed, so a judge cannot hide the votes it got
// wrong by not revealing them: an unrevealed shadow vote counts as a miss.
// The judge cannot see the ruling before it commits, and the commit binds
// the vote to the same hash the real votes use.

type shadowVote struct {
	commit   string
	revealed bool
	vote     int
	agreed   bool
}

type shadowStat struct {
	committed, revealed, agreed int
}

var (
	shadowJudge address
	shadows     map[uint64]*shadowVote
	shadowStats map[string]*shadowStat
)

func initShadow() {
	shadowJudge = ""
	shadows = map[uint64]*shadowVote{}
	shadowStats = map[string]*shadowStat{}
}

// SetShadowJudge names the AI judge allowed to cast shadow votes. It must be
// a registered rater labelled AI (MarkAI). An empty address switches shadow
// votes off. Owner only.
func SetShadowJudge(cur realm, who address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if who != "" {
		r := getRater(who)
		if r == nil || !r.ai {
			panic("the shadow judge must be a registered rater labelled AI")
		}
	}
	shadowJudge = who
	chain.Emit("SetShadowJudge", "judge", who.String())
}

// ShadowCommit seals the judge's shadow vote on an experts-only case that is
// in its commit phase. commitment = CommitHash(vote, salt, judge address).
func ShadowCommit(cur realm, id uint64, commitment string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	if shadowJudge == "" || caller != shadowJudge {
		panic("only the shadow judge can do this")
	}
	t := getTaskOrNil(id)
	if t == nil || !t.experts {
		panic("shadow votes are only for experts-only cases")
	}
	ci, ok := court.Case(id)
	if !ok || ci.Phase != jury.PhaseCommit {
		panic("the case is not in its commit phase")
	}
	if shadows[id] != nil {
		panic("already committed")
	}
	if len(commitment) != 64 {
		panic("commitment must be 64 hex characters")
	}
	shadows[id] = &shadowVote{commit: commitment}
	st := shadowStatFor(t.category)
	st.committed++
	chain.Emit("ShadowCommit", "case", u64s(id))
}

// ShadowReveal opens the shadow vote once the case is settled (final) and
// records whether it matched the ruling. For score tasks a vote within one
// point of the ruling matches. Anyone holding the judge's key can reveal.
func ShadowReveal(cur realm, id uint64, vote int, salt string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	if shadowJudge == "" || caller != shadowJudge {
		panic("only the shadow judge can do this")
	}
	sv := shadows[id]
	if sv == nil {
		panic("no shadow vote on this case")
	}
	if sv.revealed {
		panic("already revealed")
	}
	ci, ok := court.Case(id)
	if !ok || ci.Phase != jury.PhaseFinal {
		panic("reveal after the case is settled")
	}
	t := getTask(id)
	if vote < 1 || vote > ci.Options {
		panic("vote out of range")
	}
	if len(salt) < 16 || len(salt) > 128 {
		panic("salt must be 16 to 128 bytes")
	}
	if jury.CommitHash(vote, salt, caller) != sv.commit {
		panic("does not match the committed vote")
	}
	sv.revealed, sv.vote = true, vote
	if t.kind == KindRank {
		d := jury.RankDistance(t.rankCount(), vote, ci.Ruling)
		sv.agreed = d >= 0 && d <= 1 // the same order, or one adjacent swap away
	} else {
		tol := 0
		if t.kind == KindScore {
			tol = scoreTolerance
		}
		d := vote - ci.Ruling
		if d < 0 {
			d = -d
		}
		sv.agreed = d <= tol
	}
	st := shadowStatFor(t.category)
	st.revealed++
	if sv.agreed {
		st.agreed++
	}
	chain.Emit("ShadowReveal", "case", u64s(id), "agreed", strconv.FormatBool(sv.agreed))
}

func shadowStatFor(domain string) *shadowStat {
	st := shadowStats[domain]
	if st == nil {
		st = &shadowStat{}
		shadowStats[domain] = st
	}
	return st
}

// AIvsExperts is the judge's shadow record in one domain.
type AIvsExperts struct {
	Domain    string
	Committed int // shadow votes sealed
	Revealed  int // of those, revealed after settlement
	Agreed    int // of those, matching the experts' ruling
}

// ShadowStats lists the shadow record of every domain that has one. Accuracy
// is Agreed / Committed.
func ShadowStats() []AIvsExperts {
	var out []AIvsExperts
	for _, d := range Domains {
		if st := shadowStats[d]; st != nil {
			out = append(out, AIvsExperts{Domain: d, Committed: st.committed, Revealed: st.revealed, Agreed: st.agreed})
		}
	}
	return out
}

// ShadowJudge returns the address allowed to cast shadow votes ("" if none).
func ShadowJudge() address { return shadowJudge }

// ShadowOf returns the shadow vote state of a case: whether one exists,
// whether it is revealed, and (once revealed) the vote and whether it agreed.
func ShadowOf(id uint64) (committed, revealed bool, vote int, agreed bool) {
	sv := shadows[id]
	if sv == nil {
		return false, false, 0, false
	}
	return true, sv.revealed, sv.vote, sv.agreed
}
