package rigging

import (
	"gno.land/p/nt/avl/v0"
)

// Rig is a built rigging: the live objects a realm keeps in its state.
//
// A hook is an anchor, not an object: what hangs from hook 0 and hook 1 is
// held by the rig itself in H0 and H1. H0, H1, the ledger, the pocket and the
// ring hold things directly; everything else is held by ropes, so when a rope
// is let go the chain removes whatever nothing holds any more. The rig keeps
// no list of all its things on purpose: such a list would hold every one of
// them for good.
type Rig struct {
	Level   int
	Seed    int64
	Hung    int               // rigs hung under this key on the day in Seed
	CutMask uint64            // bit n set: rope n has been cut
	H0, H1  Thing             // what hangs from the first and the second hook
	Hidden  any               // where hidden holds are kept: a []Thing, an *avl.Tree or a map[string]Thing
}

// Ledger returns the hidden holds kept in a slice, or nil.
func (r *Rig) Ledger() []Thing {
	l, _ := r.Hidden.([]Thing)
	return l
}

// Pocket returns the hidden holds kept in an avl tree, or nil.
func (r *Rig) Pocket() *avl.Tree {
	t, _ := r.Hidden.(*avl.Tree)
	return t
}

// Ring returns the hidden holds kept in a map, or nil.
func (r *Rig) Ring() map[string]Thing {
	m, _ := r.Hidden.(map[string]Thing)
	return m
}

func (r *Rig) hookSlot(k int) *Thing {
	if k == 0 {
		return &r.H0
	}
	return &r.H1
}

// hookIndex gives, for each thing of a shape, its position among the hooks, or
// -1 if it is not a hook. A rigging has at most two hooks.
func hookIndex(s Shape) []int {
	out := make([]int, len(s.Things))
	n := 0
	for i, d := range s.Things {
		out[i] = -1
		if d.Kind == KindHook {
			if n == 2 {
				panic("a rigging has at most two hooks")
			}
			out[i] = n
			n++
		}
	}
	return out
}

// slotCount gives how many slots each thing of a shape needs: one more than
// its highest rope slot, and never fewer than one.
func slotCount(s Shape) []int {
	out := make([]int, len(s.Things))
	for i := range out {
		out[i] = 1
	}
	for _, rp := range s.Ropes {
		if rp.Slot+1 > out[rp.From] {
			out[rp.From] = rp.Slot + 1
		}
	}
	return out
}

// Build creates the live objects for a shape. Rope n of the shape lets thing
// Ropes[n].From hold thing Ropes[n].To in slot Ropes[n].Slot; a hook's rope
// is the slot of its position in the rig.
func Build(s Shape, seed int64) *Rig {
	hooks := hookIndex(s)
	slots := slotCount(s)
	things := make([]Thing, len(s.Things))
	for i := range s.Things {
		if hooks[i] < 0 {
			things[i] = make(Thing, slots[i])
		}
	}
	rg := &Rig{Level: s.Level, Seed: seed}
	for _, rp := range s.Ropes {
		if hooks[rp.From] >= 0 {
			*rg.hookSlot(hooks[rp.From]) = things[rp.To]
		} else {
			things[rp.From][rp.Slot] = things[rp.To]
		}
	}
	for _, h := range s.Hidden {
		if h.Where != s.Hidden[0].Where {
			panic("a rigging keeps its hidden holds in one place")
		}
		t := things[h.Thing]
		switch h.Where {
		case WhereLedger:
			rg.Hidden = append(rg.Ledger(), t)
		case WherePocket:
			tree := rg.Pocket()
			if tree == nil {
				tree = avl.NewTree()
				rg.Hidden = tree
			}
			tree.Set(h.Key, t)
		case WhereRing:
			ring := rg.Ring()
			if ring == nil {
				ring = map[string]Thing{}
				rg.Hidden = ring
			}
			ring[h.Key] = t
		default:
			panic("unknown place for a hidden hold: " + h.Where)
		}
	}
	return rg
}

// Shape returns the shape this rig was built from.
func (r *Rig) Shape() Shape {
	return LevelShape(r.Level, r.Seed)
}

// Live walks the rig in step with its shape and returns, for each thing ID,
// the live object the rig still reaches, or nil. Hooks are never objects, so
// they are nil here. The walk stops on a thing it has seen, so loops are safe.
func (r *Rig) Live(s Shape) []Thing {
	hooks := hookIndex(s)
	live := make([]Thing, len(s.Things))
	var queue []int
	reach := func(id int, t Thing) {
		if len(t) > 0 && live[id] == nil {
			live[id] = t
			queue = append(queue, id)
		}
	}
	for _, rp := range s.Ropes {
		if hooks[rp.From] >= 0 {
			reach(rp.To, *r.hookSlot(hooks[rp.From]))
		}
	}
	nLedger := 0
	for _, h := range s.Hidden {
		switch h.Where {
		case WhereLedger:
			if nLedger < len(r.Ledger()) {
				reach(h.Thing, r.Ledger()[nLedger])
			}
			nLedger++
		case WherePocket:
			if r.Pocket() != nil {
				if v := r.Pocket().Get(h.Key); v != nil {
					reach(h.Thing, v.(Thing))
				}
			}
		case WhereRing:
			reach(h.Thing, r.Ring()[h.Key])
		}
	}
	for len(queue) > 0 {
		id := queue[0]
		queue = queue[1:]
		for _, rp := range s.Ropes {
			if rp.From == id {
				reach(rp.To, live[id][rp.Slot])
			}
		}
	}
	return live
}

// Reached tells, for each thing ID of the shape, whether the rig reaches it.
// Hooks count as reached: the rig holds them.
func (r *Rig) Reached(s Shape) []bool {
	live := r.Live(s)
	out := make([]bool, len(live))
	for i, t := range live {
		out[i] = len(t) > 0 || s.Things[i].Kind == KindHook
	}
	return out
}

// Slot returns the address of the slot that holds rope n, or nil when what
// held the rope has already gone. Letting go of the hold is then one
// assignment: *slot = nil.
func (r *Rig) Slot(s Shape, n int) *Thing {
	rp := s.Ropes[n]
	hooks := hookIndex(s)
	if hooks[rp.From] >= 0 {
		return r.hookSlot(hooks[rp.From])
	}
	holder := r.Live(s)[rp.From]
	if len(holder) == 0 {
		return nil
	}
	return &holder[rp.Slot]
}

// IsCut reports whether rope n has been cut.
func (r *Rig) IsCut(n int) bool {
	return r.CutMask&(uint64(1)<<uint(n)) != 0
}

// MarkCut records that rope n has been cut.
func (r *Rig) MarkCut(n int) {
	r.CutMask |= uint64(1) << uint(n)
}

// Untie lets go of every hold the rig still reaches: the hooks, the hidden
// holds and every slot of every thing it reaches. A loop of things that hold
// each other and that the rig still reaches is broken this way, so the chain
// removes it when the rig goes. Things the rig no longer reaches are not
// touched: nothing holds a way to them.
func (r *Rig) Untie(s Shape) {
	for _, t := range r.Live(s) {
		for i := range t {
			t[i] = nil
		}
	}
	r.H0, r.H1, r.Hidden = nil, nil, nil
}
