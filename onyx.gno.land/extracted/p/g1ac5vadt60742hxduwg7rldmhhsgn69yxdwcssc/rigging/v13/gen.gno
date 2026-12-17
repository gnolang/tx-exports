package rigging

import "strconv"

// Options choose which features a generated rigging may use.
type Options struct {
	Ghost  bool // add one ghost pair
	Hidden bool // add one or two hidden holds
	Shared bool // always gives at least one thing hanging from two ropes
	Plain  bool // keep at least two things in a place
}

// rng is a small deterministic generator, so the same seed always gives the
// same rigging on every node and in every test.
type rng struct {
	s uint64
}

func newRng(seed int64) *rng {
	r := &rng{s: uint64(seed)*2862933555777941757 + 3037000493}
	r.next()
	r.next()
	return r
}

func (r *rng) next() uint64 {
	r.s = r.s*6364136223846793005 + 1442695040888963407
	x := r.s
	x ^= x >> 33
	return x
}

// n returns a number in [0, n).
func (r *rng) n(n int) int {
	return int((r.next() >> 11) % uint64(n))
}

var adjectives = []string{
	"Brass", "Tin", "Oak", "Copper", "Pewter", "Iron", "Plain", "Dusty",
	"Gilded", "Old", "Little", "Big", "Crooked", "Round", "Smoky", "Painted",
	"Cracked", "Velvet", "Mossy", "Tarred", "Silver", "Rusty", "Lucky", "Odd",
}

var bodyKinds = []string{KindLantern, KindBarrel, KindKeg, KindChandelier, KindSign, KindBell}

// maxSlots is how many ropes any one thing can hold; a hook holds one.
const maxSlots = 2

// Generate builds a rigging from a seed. The result is a valid shape: every
// thing has at least one holder, and without Options.Ghost there are no loops.
func Generate(seed int64, opts Options) Shape {
	r := newRng(seed)
	hooks := 2           // every rigging has two hooks
	bodies := 4 + r.n(3) // 4 to 6

	s := Shape{Level: 0, Title: "Generated rigging", Lesson: "A generated rigging."}
	used := []int{} // ropes used per thing

	add := func(kind, name string) int {
		s.Things = append(s.Things, Def{kind, name})
		used = append(used, 0)
		return len(s.Things) - 1
	}
	rope := func(from, to int) {
		s.Ropes = append(s.Ropes, Rope{from, used[from], to})
		used[from]++
	}
	// freeHolders lists things with a free slot among ids [0, below).
	freeHolders := func(below int) []int {
		var out []int
		for i := 0; i < below; i++ {
			if used[i] < maxSlots && s.Things[i].Kind != KindHook {
				out = append(out, i)
			}
		}
		return out
	}

	hookNames := []string{"Beam hook", "Lintel hook"}
	for i := 0; i < hooks; i++ {
		add(KindHook, hookNames[i])
	}
	nameFor := func(id int, kind string) string {
		return adjectives[(id*5+r.n(3))%len(adjectives)] + " " + kind
	}
	taken := map[string]bool{}
	body := func() int {
		id := len(s.Things)
		kind := bodyKinds[r.n(len(bodyKinds))]
		name := nameFor(id, kind)
		for taken[firstWord(name)] {
			name = adjectives[r.n(len(adjectives))] + " " + kind
		}
		taken[firstWord(name)] = true
		return add(kind, name)
	}

	// The first bodies each take one hook, so every hook holds something.
	for i := 0; i < bodies; i++ {
		var parent int
		if i < hooks {
			parent = i
		} else {
			c := freeHolders(len(s.Things))
			parent = c[r.n(len(c))]
		}
		child := body()
		rope(parent, child)
	}

	// Shared holds: a second rope into a thing from an earlier one. Parents
	// always come before children, so this never makes a loop.
	extra := r.n(3)
	if opts.Shared && extra == 0 {
		extra = 1
	}
	for ; extra > 0; extra-- {
		child := hooks + 1 + r.n(bodies-1)
		var c []int
		for _, p := range freeHolders(child) {
			if s.holds(p, child) {
				continue
			}
			c = append(c, p)
		}
		if len(c) == 0 {
			continue
		}
		rope(c[r.n(len(c))], child)
	}
	// The random draws above can leave every extra rope unplaced. When a shared
	// hold is asked for, take the first place that fits, without drawing again, so
	// every other part of the rigging stays as it was and the result is the same everywhere.
	if opts.Shared && !s.hasSharedHold() {
		for child := hooks + 1; child < len(s.Things); child++ {
			placed := false
			for _, p := range freeHolders(child) {
				if s.holds(p, child) {
					continue
				}
				rope(p, child)
				placed = true
				break
			}
			if placed {
				break
			}
		}
	}

	if opts.Ghost {
		c := freeHolders(len(s.Things))
		// two lanterns like any others: nothing in the names says they hold each other
		pick := func() string {
			name := adjectives[r.n(len(adjectives))] + " " + KindLantern
			for taken[firstWord(name)] {
				name = adjectives[r.n(len(adjectives))] + " " + KindLantern
			}
			taken[firstWord(name)] = true
			return name
		}
		nameA := pick()
		nameB := pick()
		a := add(KindLantern, nameA)
		b := add(KindLantern, nameB)
		rope(c[r.n(len(c))], a)
		rope(a, b)
		rope(b, a)
	}

	if opts.Hidden {
		// one place keeps every hidden hold of a rigging
		where := []string{WhereLedger, WherePocket, WhereRing}[r.n(3)]
		picked := map[int]bool{}
		want := 1 + r.n(2)
		tries := want // a plain rigging draws exactly as many times as it wants things kept
		if opts.Plain {
			if want < 2 {
				want = 2 // at least two things are kept somewhere other than a rope
			}
			tries = 50
		}
		for ; tries > 0 && (!opts.Plain || len(picked) < want); tries-- {
			id := hooks + r.n(bodies)
			if picked[id] {
				continue
			}
			picked[id] = true
			key := ""
			switch where {
			case WherePocket:
				key = "p" + pad2(id)
			case WhereRing:
				key = "k" + pad2(id)
			}
			s.Hidden = append(s.Hidden, Hidden{where, key, id})
		}
	}
	return s
}

// firstWord is the adjective of a name: no two things in a rigging share one,
// so a short tag never reads the same as another.
func firstWord(name string) string {
	for i := 0; i < len(name); i++ {
		if name[i] == ' ' {
			return name[:i]
		}
	}
	return name
}

// hasSharedHold reports whether some thing hangs from two ropes.
func (s Shape) hasSharedHold() bool {
	into := map[int]int{}
	for _, r := range s.Ropes {
		into[r.To]++
		if into[r.To] > 1 {
			return true
		}
	}
	return false
}

// holds reports whether a rope from p to child already exists.
func (s Shape) holds(p, child int) bool {
	for _, r := range s.Ropes {
		if r.From == p && r.To == child {
			return true
		}
	}
	return false
}

func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}
