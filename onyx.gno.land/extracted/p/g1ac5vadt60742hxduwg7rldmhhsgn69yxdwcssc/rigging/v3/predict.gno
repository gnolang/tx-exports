package rigging

// sweeper replays the hold counts the VM keeps. Every rope, every hidden hold
// and every hook anchor is one hold on a thing. When a thing's holds reach
// zero it is removed, and the ropes it held are let go in turn.
type sweeper struct {
	s        Shape
	count    []int
	ropeLive []bool
	dead     []bool
}

func newSweeper(s Shape, cut uint64) *sweeper {
	w := &sweeper{
		s:        s,
		count:    make([]int, len(s.Things)),
		ropeLive: make([]bool, len(s.Ropes)),
		dead:     make([]bool, len(s.Things)),
	}
	for i, d := range s.Things {
		if d.Kind == KindHook {
			w.count[i]++
		}
	}
	for i, rp := range s.Ropes {
		w.ropeLive[i] = true
		w.count[rp.To]++
	}
	for _, h := range s.Hidden {
		w.count[h.Thing]++
	}
	for i := range s.Ropes {
		if cut&(uint64(1)<<uint(i)) != 0 {
			w.release(i)
		}
	}
	return w
}

// release lets go of rope n and removes everything left with no holds.
func (w *sweeper) release(n int) {
	var queue []int
	w.drop(n, &queue)
	for len(queue) > 0 {
		t := queue[0]
		queue = queue[1:]
		if w.dead[t] {
			continue
		}
		w.dead[t] = true
		for i, rp := range w.s.Ropes {
			if rp.From == t && w.ropeLive[i] {
				w.drop(i, &queue)
			}
		}
	}
}

func (w *sweeper) drop(n int, queue *[]int) {
	if !w.ropeLive[n] {
		return
	}
	w.ropeLive[n] = false
	to := w.s.Ropes[n].To
	w.count[to]--
	if w.count[to] == 0 {
		*queue = append(*queue, to)
	}
}

// Predict says which things an exact hold-count sweep removes when rope
// `rope` is cut after the ropes in `cut` were cut earlier. The answer is the
// IDs in ascending order. When the cut is not possible the reason is returned
// instead. It is a prediction only: the chain's own answer is the object
// lookup after the cut.
func Predict(s Shape, cut uint64, rope int) ([]int, string) {
	if rope < 0 || rope >= len(s.Ropes) {
		return nil, "no such rope"
	}
	if cut&(uint64(1)<<uint(rope)) != 0 {
		return nil, "that rope is already cut"
	}
	w := newSweeper(s, cut)
	if w.dead[s.Ropes[rope].From] {
		return nil, "that rope fell with what held it"
	}
	before := make([]bool, len(w.dead))
	copy(before, w.dead)
	w.release(rope)
	var fall []int
	for i, d := range w.dead {
		if d && !before[i] {
			fall = append(fall, i)
		}
	}
	return fall, ""
}

// Dead says which things are gone after the ropes in `cut` were cut.
func Dead(s Shape, cut uint64) []bool {
	return newSweeper(s, cut).dead
}
