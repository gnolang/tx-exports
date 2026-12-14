package growth

// Graft is a cutting bound onto a tree. It sits at the end of branch At of wood
// On (0 = the tree's own wood, k = the k-th graft). From generation Bound the
// stock is cut back to there and the donor's wood grows on, with the donor's
// traits (Seed, Habit, Blossom, Leaf). A graft that is not eligible changes
// nothing.
type Graft struct {
	On, At, Bound        int
	Seed                 uint32
	Habit, Blossom, Leaf int
}

// Tree is everything the growth rules need: integer traits and an age.
// Age is 1..MaxAge generations; Elong is how far the youngest generation has
// grown, 0..1000 (1000 = fully grown).
type Tree struct {
	Seed                 uint32
	Habit, Blossom, Leaf int
	Age, Elong           int
	Grafts               []Graft
}

// Seg is one piece of wood: a quadratic curve (X0 Y0) (CX CY) (X1 Y1) from W0 to W1 wide.
type Seg struct {
	Wood, ID, Gen, Step, Kind, Ang, Bend, Len int
	X0, Y0, CX, CY, X1, Y1                    int
	W0, W1                                    int
	Cut                                       bool
	Index, Parent                             int
	Kids                                      []int
}

// Union is where a cutting is bound onto its stock.
type Union struct {
	Graft, Segment, Scion                    int
	X, Y, Ang, Width, Thin, Below, Above int
}

// Flower: Kind 0 seen face on, 1 seen from the side, 2 a bud.
type Flower struct{ X, Y, Wood, Kind, Size, Rot int }

type Leaf struct{ X, Y, Wood, Rot, Size int }

// Wood holds the colours of one wood: the tree's own, then each graft's.
type Wood struct{ Blossom, Leaf int }

// Grown is what stands at the tree's age.
type Grown struct {
	Segments                 []Seg
	Unions                   []Union
	Flowers                  []Flower
	Leaves                   []Leaf
	MinX, MinY, MaxX, MaxY   int
	Woods                    []Wood
}

type node struct {
	x0, y0, cx, cy, x1, y1                int
	wood, id, gen, step, kind, ang, ln, bend int
	parent, index                         int
	cutAt                                 int
	kids                                  []int
	pts                                   [6]int
	box                                   [4]int
}

type shp struct{ x0, y0, cx, cy, x1, y1 int }

type woodTraits struct {
	seed                 uint32
	habit, blossom, leaf int
}

type union struct {
	graft        int
	stock, first *node
}

var tries = [5]int{0, -14, 14, -28, 28}                                     // headings tried before a branch is given up
var scionTries = [13]int{0, -14, 14, -28, 28, -42, 42, -56, 56, -70, 70, -84, 84} // headings tried for a cutting
var scionShares = [4]int{100, 70, 45, 25}                                   // and lengths, percent of the wanted one

func shape(x, y, ang, ln, bend int) shp {
	dx, dy := along(ln, ang)
	ox, oy := along(div(ln*bend, 1000), ang+90)
	return shp{x, y, x + div(dx, 2) + ox, y + div(dy, 2) + oy, x + dx, y + dy}
}

type grower struct {
	all   []*node
	woods []woodTraits
}

func (g *grower) add(s *node) *node {
	s.index = len(g.all)
	mx, my := bezPoint(s.x0, s.y0, s.cx, s.cy, s.x1, s.y1, 500)
	s.pts = [6]int{s.x0, s.y0, mx, my, s.x1, s.y1}
	s.box = [4]int{
		imin(imin(s.x0, mx), s.x1), imin(imin(s.y0, my), s.y1),
		imax(imax(s.x0, mx), s.x1), imax(imax(s.y0, my), s.y1),
	}
	g.all = append(g.all, s)
	if s.parent >= 0 {
		p := g.all[s.parent]
		p.kids = append(p.kids, s.index)
	}
	return s
}

// blocked: does the candidate cross any standing wood, or pass closer to it
// than room? Standing wood is all of wood `wood` so far and all of every earlier
// wood, except what a graft has already cut away by generation t.
func (g *grower) blocked(c shp, parent, wood, t, room int) bool {
	mx, my := bezPoint(c.x0, c.y0, c.cx, c.cy, c.x1, c.y1, 500)
	lox := imin(imin(c.x0, mx), c.x1) - Clear
	loy := imin(imin(c.y0, my), c.y1) - Clear
	hix := imax(imax(c.x0, mx), c.x1) + Clear
	hiy := imax(imax(c.y0, my), c.y1) + Clear
	pt := [6]int{c.x0, c.y0, mx, my, c.x1, c.y1}
	rr := room * room
	for _, o := range g.all {
		if !(o.wood == wood || (o.wood < wood && o.cutAt > t)) {
			continue
		}
		// the wood it grows from, and branches leaving from the very same point, touch it by right
		if o.index == parent || (o.x0 == c.x0 && o.y0 == c.y0) {
			continue
		}
		if o.box[2] < lox || o.box[0] > hix || o.box[3] < loy || o.box[1] > hiy {
			continue
		}
		q := o.pts
		for i := 0; i < 2; i++ {
			for j := 0; j < 2; j++ {
				if crosses(pt[2*i], pt[2*i+1], pt[2*i+2], pt[2*i+3], q[2*j], q[2*j+1], q[2*j+2], q[2*j+3]) {
					return true
				}
				if gap(pt[2*i+2], pt[2*i+3], q[2*j], q[2*j+1], q[2*j+2], q[2*j+3]) < rr {
					return true
				}
			}
		}
	}
	return false
}

// above reports whether node a is node b or one of its ancestors.
func (g *grower) above(a, b int) bool {
	for p := b; p >= 0; p = g.all[p].parent {
		if p == a {
			return true
		}
	}
	return false
}

// eligible: may a cutting be bound onto s at generation bound? A branch, not a
// shoot and not the trunk; wood already grown, at most three generations old;
// nothing grafted on it, above it or below it. stocks holds the indices of the
// segments that already carry a graft.
func (g *grower) eligible(s *node, bound int, stocks []int) bool {
	if s == nil || s.kind == kSprout || s.kind == kBole || s.gen < 1 || s.step >= bound || bound-s.step > 3 || s.cutAt <= bound {
		return false
	}
	for _, k := range stocks {
		if g.above(k, s.index) || g.above(s.index, k) {
			return false
		}
	}
	return true
}

// place tries the wanted heading, then others, then a shorter branch; else none grows.
func (g *grower) place(wood int, p *node, fx, fy, fid, fgen, fkind, flen, fbend, want, t int) *node {
	for i := 0; i <= len(tries) && len(g.all) < LimitSegments; i++ {
		ang := want
		ln := flen
		if i < len(tries) {
			ang += tries[i]
		} else {
			ln = div(flen*60, 100)
		}
		c := shape(fx, fy, ang, ln, fbend)
		if g.blocked(c, p.index, wood, t, Clear) {
			continue
		}
		return g.add(&node{
			x0: c.x0, y0: c.y0, cx: c.cx, cy: c.cy, x1: c.x1, y1: c.y1,
			wood: wood, id: fid, gen: fgen, step: t, kind: fkind, ang: ang, ln: ln, bend: fbend, parent: p.index, cutAt: noCut,
		})
	}
	return nil
}

// raise grows one wood to full age, whatever the tree's age now: later wood is shown later.
func (g *grower) raise(wood int, first *node, steps int) {
	w := g.woods[wood]
	habit := Habits[w.habit]
	seed := w.seed
	limbs := make([][]*node, MaxAge+1)
	limbs[first.step] = []*node{g.add(first)}
	for t := first.step + 1; t < steps; t++ {
		for _, p := range limbs[t-1] {
			alt := -1
			if (p.gen+int(seed&1))&1 == 1 {
				alt = 1
			}
			deep := p.gen + 1 - first.gen
			child := func(k, want, ratio, kind int) {
				id := p.id*4 + k
				side := sign(mix(seed, id, 2))
				var bend int
				if kind == kBole {
					bend = side * pick(seed, id, 3, 100, 190)
				} else {
					bend = side * pick(seed, id, 3, 30, 130)
				}
				ln := div(div(p.ln*ratio, 100)*pick(seed, id, 5, 88, 112), 100)
				s := g.place(wood, p, p.x1, p.y1, id, p.gen+1, kind, ln, bend, want, t)
				if s != nil {
					limbs[t] = append(limbs[t], s)
				}
			}
			droop := func(a int) int {
				if deep >= habit.DroopFrom {
					return toward(a, 90, habit.Droop)
				}
				return a
			}
			// leader
			a := p.ang - alt*pick(seed, p.id, 6, 4, 22)
			leaderKind := kLimb
			if p.kind == kBole && p.gen < 1 {
				leaderKind = kBole
			}
			child(1, droop(toward(a, -90, habit.UpLeader)), habit.Leader, leaderKind)
			// lateral
			b := p.ang + alt*pick(seed, p.id, 7, habit.AngleLo, habit.AngleHi)
			child(2, droop(toward(b, -90, habit.UpLateral)), habit.Lateral, kLimb)
			// a second lateral low in the crown, on some nodes
			if p.gen >= 1 && p.gen <= 3 && pick(seed, p.id, 8, 0, 99) < habit.Third {
				c := p.ang - alt*pick(seed, p.id, 9, habit.AngleLo+8, habit.AngleHi+14)
				child(3, toward(c, -90, 6), habit.Lateral-8, kLimb)
			}
		}
		// short young shoots, bent, rising from wood two generations old
		if t-2 >= 0 {
			for _, p := range limbs[t-2] {
				if p.gen < 1 || p.gen > 3 || pick(seed, p.id, 10, 0, 99) >= 44 {
					continue
				}
				x, y := bezPoint(p.x0, p.y0, p.cx, p.cy, p.x1, p.y1, pick(seed, p.id, 11, 300, 800))
				id := p.id * 4
				bend := sign(mix(seed, id, 2)) * pick(seed, id, 3, 80, 140)
				g.place(wood, p, x, y, id, t, kSprout, pick(seed, id, 13, 600, 1100), bend, -90+pick(seed, p.id, 12, -20, 20), t)
			}
		}
	}
}

// clearing: a cutting needs room like any other wood: the first clear heading
// and length, then one that only has to cross nothing. A graft always takes, so
// the wanted heading stands if even that fails.
func (g *grower) clearing(stock *node, want, full, bend, bound int) (int, int) {
	for _, room := range [2]int{Clear, 0} {
		for _, share := range scionShares {
			for _, swing := range scionTries {
				ln := div(full*share, 100)
				if !g.blocked(shape(stock.x1, stock.y1, want+swing, ln, bend), stock.index, 1<<30, bound, room) {
					return want + swing, ln
				}
			}
		}
	}
	return want, full
}

// Grow returns the tree as it stands at its age. Growth runs one generation at a
// time, and a branch is judged only against wood that already stands, so nothing
// that has grown ever moves or disappears with age. Only a graft removes wood:
// what grew above its stock.
func Grow(tree Tree) Grown {
	age := clamp(tree.Age, 1, MaxAge)
	elong := tree.Elong
	asked := tree.Grafts
	if len(asked) > MaxGrafts {
		asked = asked[:MaxGrafts]
	}
	g := &grower{woods: make([]woodTraits, 0, 1+len(asked))}
	g.woods = append(g.woods, woodTraits{tree.Seed, tree.Habit, tree.Blossom, tree.Leaf})
	for _, a := range asked {
		g.woods = append(g.woods, woodTraits{a.Seed, a.Habit, a.Blossom, a.Leaf})
	}
	var accepted []union

	lean := sign(mix(tree.Seed, 1, 3)) * pick(tree.Seed, 1, 4, 100, 190)
	rootAng := -90 + pick(tree.Seed, 1, 1, -9, 9)
	rs := shape(0, 0, rootAng, 2150, lean)
	// a tree with no graft shows only wood younger than its age, and later generations never change earlier ones,
	// so it need not grow past its age; a grafted tree grows whole, because a cutting makes room for wood still to come
	ownSteps := MaxAge
	if len(asked) == 0 {
		ownSteps = age
	}
	g.raise(0, &node{x0: rs.x0, y0: rs.y0, cx: rs.cx, cy: rs.cy, x1: rs.x1, y1: rs.y1,
		wood: 0, id: 1, gen: 0, step: 0, kind: kBole, ang: rootAng, ln: 2150, bend: lean, parent: -1, cutAt: noCut}, ownSteps)

	// grafts, listed in the order they were bound
	for k, a := range asked {
		wood := k + 1
		latest := 0
		if len(accepted) > 0 {
			latest = accepted[len(accepted)-1].first.step
		}
		if a.On >= wood || age <= a.Bound || a.Bound < latest {
			continue
		}
		var stock *node
		for _, o := range g.all {
			if o.wood == a.On && o.id == a.At && o.kind != kSprout {
				stock = o
				break
			}
		}
		stocks := make([]int, 0, len(accepted))
		for _, u := range accepted {
			stocks = append(stocks, u.stock.index)
		}
		if !g.eligible(stock, a.Bound, stocks) {
			continue
		}
		var cut func(i int)
		cut = func(i int) {
			if g.all[i].cutAt > a.Bound {
				g.all[i].cutAt = a.Bound
			}
			for _, kid := range g.all[i].kids {
				cut(kid)
			}
		}
		for _, kid := range stock.kids {
			cut(kid)
		}
		want := toward(stock.ang+pick(a.Seed, 1, 4, -12, 12), -90, 14)
		full := imax(div(stock.ln*86, 100), ScionMin)
		bend := sign(mix(a.Seed, 1, 2)) * pick(a.Seed, 1, 3, 20, 90)
		ang, ln := g.clearing(stock, want, full, bend, a.Bound)
		c := shape(stock.x1, stock.y1, ang, ln, bend)
		first := &node{x0: c.x0, y0: c.y0, cx: c.cx, cy: c.cy, x1: c.x1, y1: c.y1,
			wood: wood, id: 1, gen: stock.gen + 1, step: a.Bound, kind: kScion, ang: ang, ln: ln, bend: bend, parent: stock.index, cutAt: noCut}
		accepted = append(accepted, union{graft: k, stock: stock, first: first})
		g.raise(wood, first, MaxAge)
	}

	// what stands at this age
	posOf := make([]int, len(g.all))
	live := make([]*node, 0, len(g.all))
	for _, s := range g.all {
		if s.cutAt == noCut && s.step < age {
			posOf[s.index] = len(live)
			live = append(live, s)
		} else {
			posOf[s.index] = -1
		}
	}
	segs := make([]Seg, len(live))
	for i, s := range live {
		x1, y1, cx, cy := s.x1, s.y1, s.cx, s.cy
		// a cutting is cut full length: only wood the tree grows itself lengthens through the generation
		if s.step == age-1 && elong < 1000 && s.kind != kScion {
			x1 = s.x0 + div((x1-s.x0)*elong, 1000)
			y1 = s.y0 + div((y1-s.y0)*elong, 1000)
			cx = s.x0 + div((cx-s.x0)*elong, 1000)
			cy = s.y0 + div((cy-s.y0)*elong, 1000)
		}
		parent := -1
		if s.parent >= 0 {
			parent = posOf[s.parent]
		}
		kids := make([]int, 0, len(s.kids))
		for _, k := range s.kids {
			if posOf[k] >= 0 {
				kids = append(kids, posOf[k])
			}
		}
		segs[i] = Seg{
			Wood: s.wood, ID: s.id, Gen: s.gen, Step: s.step, Kind: s.kind, Ang: s.ang, Bend: s.bend, Len: s.ln,
			X0: s.x0, Y0: s.y0, CX: cx, CY: cy, X1: x1, Y1: y1,
			Index: i, Parent: parent, Kids: kids,
		}
	}
	unions := make([]Union, len(accepted))
	for i, u := range accepted {
		unions[i] = Union{Graft: u.graft, Segment: posOf[u.stock.index], Scion: posOf[u.first.index]}
		segs[unions[i].Segment].Cut = true
	}

	// widths: cross-section follows the tips a branch carries (Leonardo's rule)
	tips := make([]int, len(segs))
	for i := len(segs) - 1; i >= 0; i-- {
		s := segs[i]
		if len(s.Kids) > 0 {
			sum := 0
			for _, k := range s.Kids {
				sum += tips[k]
			}
			tips[i] = sum
		} else {
			tips[i] = 1
		}
	}
	girth := func(i int) int { return isqrt(tips[i]*5200) + 20 }
	for i := range segs {
		s := &segs[i]
		if s.Kind == kSprout {
			s.W0 = 78
		} else {
			s.W0 = girth(i)
		}
		best := -1
		for _, k := range s.Kids {
			if segs[k].Kind != kSprout {
				best = imax(best, girth(k))
			}
		}
		if best >= 0 {
			s.W1 = best + 10
		} else {
			s.W1 = 26
		}
		if s.Parent < 0 {
			s.W0 = div(s.W0*150, 100)
		}
	}
	// parents come before children: the leader carries on at the same width, a side
	// branch takes at most 70 percent of it, a cutting 65 percent of its stock
	for i := range segs {
		s := &segs[i]
		if s.Parent >= 0 {
			p := &segs[s.Parent]
			if s.Kind == kScion {
				s.W0 = imin(s.W0, div(p.W0*65, 100))
				p.W1 = div(s.W0*100, 65)
			} else if s.Wood == p.Wood && s.ID == p.ID*4+1 {
				s.W0 = p.W1
			} else {
				s.W0 = imin(s.W0, div(p.W1*70, 100))
			}
		}
		s.W1 = imin(s.W1, s.W0)
	}
	for i := range unions {
		u := &unions[i]
		stock := segs[u.Segment]
		scion := segs[u.Scion]
		u.X = stock.X1
		u.Y = stock.Y1
		u.Ang = scion.Ang
		u.Width = stock.W1
		u.Thin = scion.W0
		u.Below = imin(1200, div(stock.Len*70, 100)) // how far the binding runs
		u.Above = 330
	}

	// blossom, buds and leaves on the three youngest generations and on shoots
	flowers := make([]Flower, 0, 64)
	leaves := make([]Leaf, 0, 32)
	clearOf := func(x, y int) bool {
		for _, u := range unions {
			stock := segs[u.Segment]
			ax, ay := along(u.Above, u.Ang)
			r := u.Width + 150
			lx, ly := bezPoint(stock.X0, stock.Y0, stock.CX, stock.CY, stock.X1, stock.Y1, 1000-div(u.Below*1000, stock.Len))
			if gap(x, y, lx, ly, u.X+ax, u.Y+ay) <= r*r {
				return false
			}
		}
		return true
	}
	free := func(x, y int) bool {
		if !clearOf(x, y) {
			return false
		}
		for _, f := range flowers {
			if (x-f.X)*(x-f.X)+(y-f.Y)*(y-f.Y) < Spacing*Spacing {
				return false
			}
		}
		return true
	}
	for i := len(segs) - 1; i >= 0; i-- {
		s := segs[i]
		w := g.woods[s.Wood]
		sprout := s.Kind == kSprout
		young := sprout || s.Wood > 0 || s.Step >= age-3
		key := s.ID * 16
		if len(s.Kids) == 0 && !s.Cut && s.Len >= 120 && len(flowers) < LimitFlowers {
			// every tip, of shoot or limb, ends in a bud
			heading := s.Ang + turn(s.Bend, 1000)
			ox, oy := along(40, heading)
			if clearOf(s.X1+ox, s.Y1+oy) {
				flowers = append(flowers, Flower{X: s.X1 + ox, Y: s.Y1 + oy, Wood: s.Wood, Kind: 2, Size: 0, Rot: heading + 90})
			}
		}
		if !young || s.Len < 120 {
			continue
		}
		count := 3
		if !sprout && s.Step != age-1 {
			count = pick(w.seed, key, 14, 1, 2)
		} else if s.Kind == kScion {
			count = 4
		}
		for k := 1; k <= count && len(flowers) < LimitFlowers; k++ {
			if !sprout && pick(w.seed, key+k, 15, 0, 99) < 14 {
				continue
			}
			extra := 0
			if sprout {
				extra = 1
			}
			t := div(k*1000, count+extra) - pick(w.seed, key+k, 16, 0, 200)
			t = imin(imax(t, 80), 1000)
			px, py := bezPoint(s.X0, s.Y0, s.CX, s.CY, s.X1, s.Y1, t)
			side := -1
			if (k+s.ID)&1 == 1 {
				side = 1
			}
			// kind: 0 seen face on, 1 seen from the side, 2 a bud. Side views and buds
			// sit on the bark, square to the wood where they sit, so none floats.
			bud := !sprout && s.Step == age-1 && pick(w.seed, key+k, 18, 0, 99) < 22
			kind := 0
			if bud {
				kind = 2
			} else if pick(w.seed, key+k, 25, 0, 99) < 30 {
				kind = 1
			}
			half := div(s.W0+div((s.W1-s.W0)*t, 1000), 2)
			away := s.Ang + turn(s.Bend, t) + side*90
			size := pick(w.seed, key+k, 19, 0, 2)
			var out int
			if kind == 2 {
				out = BudStem + half - 8
			} else if kind == 1 {
				out = sideStem[size] + half - 8
			} else {
				hi := 110
				if sprout {
					hi = 70
				}
				out = pick(w.seed, key+k, 17, 20, hi)
			}
			ox, oy := along(out, away)
			x := px + ox
			y := py + oy
			if !free(x, y) {
				continue
			}
			rot := pick(w.seed, key+k, 20, 0, 71)
			if kind != 0 {
				rot = away + 90 + pick(w.seed, key+k, 20, -18, 18)
			}
			flowers = append(flowers, Flower{X: x, Y: y, Wood: s.Wood, Kind: kind, Size: size, Rot: rot})
		}
		if len(s.Kids) == 0 {
			for k := 0; k < 2 && len(leaves) < LimitLeaves; k++ {
				if pick(w.seed, key+k, 21, 0, 99) < 45 {
					continue
				}
				px, py := bezPoint(s.X0, s.Y0, s.CX, s.CY, s.X1, s.Y1, pick(w.seed, key+k, 22, 600, 1000))
				if !clearOf(px, py) {
					continue
				}
				dir := -1
				if k == 1 {
					dir = 1
				}
				leaves = append(leaves, Leaf{X: px, Y: py, Wood: s.Wood, Rot: s.Ang + dir*pick(w.seed, key+k, 23, 28, 75), Size: pick(w.seed, key+k, 24, 0, 1)})
			}
		}
	}
	for i, j := 0, len(flowers)-1; i < j; i, j = i+1, j-1 {
		flowers[i], flowers[j] = flowers[j], flowers[i]
	}
	for i, j := 0, len(leaves)-1; i < j; i, j = i+1, j-1 {
		leaves[i], leaves[j] = leaves[j], leaves[i]
	}

	out := Grown{Segments: segs, Unions: unions, Flowers: flowers, Leaves: leaves}
	see := func(x, y, r int) {
		out.MinX = imin(out.MinX, x-r)
		out.MaxX = imax(out.MaxX, x+r)
		out.MinY = imin(out.MinY, y-r)
		out.MaxY = imax(out.MaxY, y+r)
	}
	for _, s := range segs {
		see(s.X0, s.Y0, s.W0)
		see(s.X1, s.Y1, s.W1)
	}
	for _, f := range flowers {
		see(f.X, f.Y, 200)
	}
	out.Woods = make([]Wood, len(g.woods))
	for i, w := range g.woods {
		out.Woods[i] = Wood{Blossom: w.blossom, Leaf: w.leaf}
	}
	return out
}
