package growth

// The realm checks a graft without growing the whole tree. A tree's own wood
// depends only on its seed and habit, and a generation only on the ones before
// it, so growing the first few generations gives the same branches as growing
// all of them. The work is bounded by MaxAge and is far under a full growth.

// Block counts at which each generation starts (0 = planted), and how long the
// last one takes to reach full length. One block is about 3.6 seconds on Onyx.
var GenStart = [MaxAge]int{0, 3, 8, 24, 100, 700, 4000}

const LastSpan = 20000

// AgeAt gives the age (generations begun, 1..MaxAge) and the elongation of the
// youngest generation (0..1000) of a tree planted blocks ago.
func AgeAt(blocks int64) (int, int) {
	b := int(blocks)
	if blocks < 0 {
		b = 0
	}
	if blocks > 1000000 {
		b = 1000000
	}
	age := 1
	for age < MaxAge && b >= GenStart[age] {
		age++
	}
	t := age - 1
	end := GenStart[MaxAge-1] + LastSpan
	if t < MaxAge-1 {
		end = GenStart[t+1]
	}
	return age, imin(1000, div((b-GenStart[t])*1000, end-GenStart[t]))
}

// CuttingSeed is the seed of the wood grown from a cutting taken at branch id
// of a tree with the given seed.
func CuttingSeed(seed uint32, branch int) uint32 {
	s := mix(seed, branch, 77)
	if s == 0 {
		return 1
	}
	return s
}

func ownWood(seed uint32, habit, steps int) *grower {
	g := &grower{woods: []woodTraits{{seed, habit, 0, 0}}}
	lean := sign(mix(seed, 1, 3)) * pick(seed, 1, 4, 100, 190)
	rootAng := -90 + pick(seed, 1, 1, -9, 9)
	rs := shape(0, 0, rootAng, 2150, lean)
	g.raise(0, &node{x0: rs.x0, y0: rs.y0, cx: rs.cx, cy: rs.cy, x1: rs.x1, y1: rs.y1,
		wood: 0, id: 1, gen: 0, step: 0, kind: kBole, ang: rootAng, ln: 2150, bend: lean, parent: -1, cutAt: noCut}, steps)
	return g
}

func (g *grower) byID(id int) *node {
	for _, o := range g.all {
		if o.id == id && o.kind != kSprout {
			return o
		}
	}
	return nil
}

// HasBranch reports whether the tree's own wood has a branch (not a shoot) with
// this id among its first `steps` generations.
func HasBranch(seed uint32, habit, id, steps int) bool {
	if steps < 1 || steps > MaxAge || habit < 0 || habit >= len(Habits) {
		return false
	}
	return ownWood(seed, habit, steps).byID(id) != nil
}

// StockOK reports whether a cutting may be bound at generation bound on branch
// `at` of the tree's own wood, when the branches in others already carry a
// graft. It is the test Grow applies to a graft on wood 0, on a smaller tree.
func StockOK(seed uint32, habit, at, bound int, others []int) bool {
	if bound < 1 || bound >= MaxAge || habit < 0 || habit >= len(Habits) {
		return false
	}
	g := ownWood(seed, habit, bound)
	stock := g.byID(at)
	if stock == nil {
		return false
	}
	stocks := make([]int, 0, len(others))
	for _, o := range others {
		if n := g.byID(o); n != nil {
			stocks = append(stocks, n.index)
		}
	}
	return g.eligible(stock, bound, stocks)
}
