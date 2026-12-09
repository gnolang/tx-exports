package graph

import (
	"errors"
	"sort"
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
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
// key. Preferences derived from one symmetric edge weight cannot cycle: every
// accepted proposal adds an edge that beats the edge it displaces at each end,
// so the multiset of matched edges rises strictly in a fixed total order and
// the process terminates in a stable matching (no pair would both rather have
// each other than their weakest current match). Irving's no-solution
// instances need asymmetric, cyclic preferences, which this model cannot
// express. The bump cap below is therefore not what makes it stable; it bounds
// churn when weights themselves keep moving.

// Outcome is what an accepted proposal changed.
type Outcome struct {
	// Bumped lists who lost a match to make room, in the order displaced.
	Bumped []address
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
func room(s slots, owner, partner address, mu int) (int, bool) {
	if len(s.list) < MatchSlots {
		return -1, true
	}
	w := 0
	for i := 1; i < len(s.list); i++ {
		if stronger(s.list[w].Score, pairKey(owner, s.list[w].Addr), s.list[i].Score, pairKey(owner, s.list[i].Addr)) {
			w = i
		}
	}
	if stronger(mu, pairKey(owner, partner), s.list[w].Score, pairKey(owner, s.list[w].Addr)) {
		return w, true
	}
	return -1, false
}

// work batches every match list one call touches, so a person who appears
// twice (matched to both sides of a proposal) is loaded and saved once.
type work struct {
	g     *Graph
	scope string
	cache map[address]slots
	order []address // first-touch order: saving walks it, never the map
}

func (g *Graph) newWork(scope string) *work {
	return &work{g: g, scope: scope, cache: map[address]slots{}}
}

func (w *work) get(a address) slots {
	if s, ok := w.cache[a]; ok {
		return s
	}
	s := w.g.read().slots(w.scope, a)
	w.cache[a] = s
	w.order = append(w.order, a)
	return s
}

func (w *work) put(a address, s slots) { w.cache[a] = s }

func (w *work) unlink(a, b address) {
	sa := w.get(a)
	if i := indexOf(sa.list, b); i >= 0 {
		sa.list = append(append([]affinity.Match{}, sa.list[:i]...), sa.list[i+1:]...)
	}
	w.put(a, sa)
}

func (w *work) save() error {
	for _, a := range w.order {
		s := w.cache[a]
		k := matchKey(w.scope, a)
		if len(s.list) == 0 && s.bumps == 0 {
			if _, err := w.g.kv.Delete(k); err != nil {
				return err
			}
			continue
		}
		sort.Sort(byScore(s.list))
		if err := w.g.kv.Set(k, encodeSlots(s)); err != nil {
			return err
		}
	}
	return nil
}

// bump charges a lost match to a, refusing past MaxBumps per BumpWindow.
func (w *work) bump(a address, height int64) error {
	s := w.get(a)
	if height >= s.windowStart+BumpWindow {
		s.bumps, s.windowStart = 0, height
	}
	if s.bumps >= MaxBumps {
		return errors.New("graph: " + a.String() + " already lost " + strconv.Itoa(s.bumps) +
			" matches since block " + strconv.FormatInt(s.windowStart, 10) +
			"; their list is protected until block " + strconv.FormatInt(s.windowStart+BumpWindow, 10))
	}
	s.bumps++
	w.put(a, s)
	return nil
}

// Propose asks to match from with to, at block height. It is accepted when
// both have a free slot or a weakest match the pair beats; whoever that
// displaces is unlinked and charged a bump. A refusal is an error naming
// the reason, and changes nothing.
//
// O(MatchSlots) rows touched: at most four match lists.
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
	w := g.newWork(scope)
	sf, st := w.get(from), w.get(to)
	if indexOf(sf.list, to) >= 0 {
		return Outcome{}, errors.New("graph: already matched")
	}
	evictTo, ok := room(st, to, from, mu)
	if !ok {
		return Outcome{}, errors.New("graph: every slot of " + to.String() + " is held by a stronger match")
	}
	evictFrom, ok := room(sf, from, to, mu)
	if !ok {
		return Outcome{}, errors.New("graph: every slot of yours is held by a stronger match; unmatch one first")
	}
	var out Outcome
	if evictTo >= 0 {
		victim := st.list[evictTo].Addr
		if err := w.bump(victim, height); err != nil {
			return Outcome{}, err
		}
		w.unlink(to, victim)
		w.unlink(victim, to)
		out.Bumped = append(out.Bumped, victim)
	}
	if evictFrom >= 0 {
		victim := sf.list[evictFrom].Addr
		if err := w.bump(victim, height); err != nil {
			return Outcome{}, err
		}
		w.unlink(from, victim)
		w.unlink(victim, from)
		out.Bumped = append(out.Bumped, victim)
	}
	sf, st = w.get(from), w.get(to)
	sf.list = append(sf.list, affinity.Match{Addr: to, Score: mu})
	st.list = append(st.list, affinity.Match{Addr: from, Score: mu})
	w.put(from, sf)
	w.put(to, st)
	return out, w.save()
}

// Unmatch dissolves a match from either side. It charges no bump: leaving is
// a choice, being displaced is not.
func (g *Graph) Unmatch(scope string, from, to address) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	w := g.newWork(scope)
	if indexOf(w.get(from).list, to) < 0 {
		return errors.New("graph: not matched")
	}
	w.unlink(from, to)
	w.unlink(to, from)
	return w.save()
}

// rescoreMatch keeps a match in line with the edges under it: a pair whose
// mutual affinity fell to zero (one side lowered it, removed it or vetoed)
// is unmatched, and a changed score is updated at both ends.
func (g *Graph) rescoreMatch(scope string, a, b address, mu int) error {
	w := g.newWork(scope)
	sa := w.get(a)
	i := indexOf(sa.list, b)
	if i < 0 {
		return nil
	}
	if mu == 0 {
		w.unlink(a, b)
		w.unlink(b, a)
		return w.save()
	}
	sb := w.get(b)
	sa.list[i].Score = mu
	if j := indexOf(sb.list, a); j >= 0 {
		sb.list[j].Score = mu
	}
	w.put(a, sa)
	w.put(b, sb)
	return w.save()
}
