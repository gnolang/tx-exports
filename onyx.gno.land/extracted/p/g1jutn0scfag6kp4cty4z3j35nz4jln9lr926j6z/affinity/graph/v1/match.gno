package graph

import (
	"errors"
	"sort"
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// Matching: incremental, local deferred acceptance over MatchSlots slots.
//
// Gale-Shapley runs once, globally, over complete strict preference lists of
// a bipartite market. None of that holds here: anybody can match anybody
// (the stable roommates problem, which may have no stable matching at all),
// people want several links (b-matching), lists are sparse and tied, people
// arrive and change their minds, and a transaction must stay bounded.
//
// What makes it tractable is where preferences come from. Both sides rank a
// pair by the SAME number, its mutual affinity, ties broken by the pair's
// key. A proposal is accepted only when the pair beats the weakest match at
// each end that has no free slot, so every accepted proposal adds an edge
// stronger than each edge it displaces: the matched multiset, sorted in that
// one order, rises strictly, and proposals cannot cycle. When no blocking
// pair is left (two people with a mutual tie, unmatched, each with a free
// slot or a weakest match the pair beats), the matching is stable. Nobody is
// forced to propose, so a given state may still hold blocking pairs; the
// claim is that proposing them always terminates. The bump cap below can
// refuse a blocking pair, so stability holds up to the cap. Both are tested
// over random graphs in stable_test.gno.

// Outcome is what an accepted proposal changed.
type Outcome struct {
	// Score is the mutual affinity the match was made at.
	Score int
	// Bumped lists the matches dissolved to make room, in the order
	// displaced: A is who was displaced, B the partner they lost.
	Bumped []Unmatch
}

// pairKey orders a pair the same way from both ends.
func pairKey(a, b address) string {
	if a < b {
		return a.String() + "|" + b.String()
	}
	return b.String() + "|" + a.String()
}

// stronger is the one total order on edges both endpoints agree on.
func stronger(s1 int, p1 string, s2 int, p2 string) bool {
	if s1 != s2 {
		return s1 > s2
	}
	return p1 < p2
}

func indexOf(list []affinity.Match, a address) int {
	for i, m := range list {
		if m.Addr == a {
			return i
		}
	}
	return -1
}

// room says whether owner can take partner at score mu: a free slot (-1,
// true), or the index of the weakest match that the new edge beats.
func room(p person, owner, partner address, mu int) (int, bool) {
	if len(p.list) < MatchSlots {
		return -1, true
	}
	w := 0
	for i := 1; i < len(p.list); i++ {
		if stronger(p.list[w].Score, pairKey(owner, p.list[w].Addr), p.list[i].Score, pairKey(owner, p.list[i].Addr)) {
			w = i
		}
	}
	if stronger(mu, pairKey(owner, partner), p.list[w].Score, pairKey(owner, p.list[w].Addr)) {
		return w, true
	}
	return -1, false
}

func (t *tx) unlink(a, b address) {
	p := t.get(a)
	if i := indexOf(p.list, b); i >= 0 {
		p.list = append(append([]affinity.Match{}, p.list[:i]...), p.list[i+1:]...)
		t.put(a, p)
	}
}

// bump charges a lost match to a, refusing past MaxBumps per BumpWindow.
func (t *tx) bump(a address, height int64) error {
	p := t.get(a)
	if height >= p.windowStart+BumpWindow {
		p.bumps, p.windowStart = 0, height
	}
	if p.bumps >= MaxBumps {
		return errors.New("graph: " + a.String() + " already lost " + strconv.Itoa(p.bumps) +
			" matches since block " + strconv.FormatInt(p.windowStart, 10) +
			"; their list is protected until block " + strconv.FormatInt(p.windowStart+BumpWindow, 10))
	}
	p.bumps++
	t.put(a, p)
	return nil
}

// Propose asks to match from with to, at block height. It is accepted when
// both have a free slot or a weakest match the pair beats; whoever that
// displaces is unlinked and charged a bump. A refusal is an error naming
// the reason, and changes nothing.
//
// O(MatchSlots): at most four person rows read and written.
func (g *Graph) Propose(scope string, from, to address, height int64) (Outcome, error) {
	if err := g.checkScope(scope); err != nil {
		return Outcome{}, err
	}
	if err := checkPair(from, to); err != nil {
		return Outcome{}, err
	}
	mu := g.read().Mutual(scope, from, to)
	if mu == 0 {
		return Outcome{}, errors.New("graph: no mutual affinity: both sides need a positive weight for the other first")
	}
	t := g.begin(scope)
	pf, pt := t.get(from), t.get(to)
	if indexOf(pf.list, to) >= 0 {
		return Outcome{}, errors.New("graph: already matched")
	}
	evictTo, ok := room(pt, to, from, mu)
	if !ok {
		return Outcome{}, errors.New("graph: every slot of " + to.String() + " is held by a stronger match")
	}
	evictFrom, ok := room(pf, from, to, mu)
	if !ok {
		return Outcome{}, errors.New("graph: every slot of yours is held by a stronger match; unmatch one first")
	}
	out := Outcome{Score: mu}
	if evictTo >= 0 {
		victim := pt.list[evictTo].Addr
		if err := t.bump(victim, height); err != nil {
			return Outcome{}, err
		}
		t.unlink(to, victim)
		t.unlink(victim, to)
		out.Bumped = append(out.Bumped, Unmatch{A: victim, B: to})
	}
	if evictFrom >= 0 {
		victim := pf.list[evictFrom].Addr
		if err := t.bump(victim, height); err != nil {
			return Outcome{}, err
		}
		t.unlink(from, victim)
		t.unlink(victim, from)
		out.Bumped = append(out.Bumped, Unmatch{A: victim, B: from})
	}
	pf, pt = t.get(from), t.get(to)
	pf.list = append(pf.list, affinity.Match{Addr: to, Score: mu})
	pt.list = append(pt.list, affinity.Match{Addr: from, Score: mu})
	t.put(from, pf)
	t.put(to, pt)
	return out, t.save()
}

// Unmatch dissolves a match from either side. It charges no bump: leaving is
// a choice, being displaced is not.
func (g *Graph) Unmatch(scope string, from, to address) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	t := g.begin(scope)
	if indexOf(t.get(from).list, to) < 0 {
		return errors.New("graph: not matched")
	}
	t.unlink(from, to)
	t.unlink(to, from)
	return t.save()
}

// rescore keeps a match in line with the edges under it: a pair whose mutual
// affinity fell to zero (one side lowered it, removed it or vetoed) is
// unmatched, and a changed score is updated at both ends.
func (t *tx) rescore(a, b address, mu int) {
	pa := t.get(a)
	i := indexOf(pa.list, b)
	if i < 0 {
		return
	}
	if mu == 0 {
		t.unlink(a, b)
		t.unlink(b, a)
		t.change.Unmatched = append(t.change.Unmatched, Unmatch{A: a, B: b})
		return
	}
	if pa.list[i].Score == mu {
		return
	}
	pb := t.get(b)
	pa.list[i].Score = mu
	if j := indexOf(pb.list, a); j >= 0 {
		pb.list[j].Score = mu
	}
	t.put(a, pa)
	t.put(b, pb)
}

func sortMatches(list []affinity.Match) { sort.Sort(byScore(list)) }
