package orchard

// The reads: what the web app and other realms ask for. None of them changes
// anything, and each returns a bounded amount whatever the orchard holds.

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1kveflkr3w27s26v2ej700lvaka6qqnw8dhzk4a/growth"
)

// Count is the number of trees in the orchard.
func Count() int { return trees.Size() }

// howOf is the way a tree came into the orchard.
func howOf(t *tree) string {
	switch {
	case t.founder:
		return "founder"
	case t.parent == 0:
		return "seedling"
	case t.wish == 0:
		return "cut"
	}
	return "gift"
}

// growthTree is what the growth package needs to draw a tree now: the cuttings
// that are on it, not the pruned ones.
func growthTree(t *tree, height int64) growth.Tree {
	age, elong := growth.AgeAt(height - t.plantedAt)
	gt := growth.Tree{Seed: t.seed, Habit: t.habit, Blossom: t.blossom, Leaf: t.leaf, Age: age, Elong: elong}
	for _, g := range t.live() {
		gt.Grafts = append(gt.Grafts, growth.Graft{On: 0, At: g.at, Bound: g.bound, Seed: g.seed, Habit: g.habit, Blossom: g.blossom, Leaf: g.leaf})
	}
	return gt
}

// treeObj is one tree as a JSON object: the traits and cuttings the growth rules
// need, with the age at the given block height, where its wood came from and the
// cutting it has set aside. Pruned cuttings are listed too, with the block they
// were removed at, so the past can be drawn again.
func treeObj(t *tree, height int64) string {
	age, elong := growth.AgeAt(height - t.plantedAt)
	s := `{"id":` + itoa(t.id) + `,"name":"` + t.name + `","owner":"` + t.owner.String() + `","founder":` + strconv.FormatBool(t.founder) +
		`,"seed":` + u32(t.seed) + `,"habit":` + itoa(t.habit) + `,"blossom":` + itoa(t.blossom) + `,"leaf":` + itoa(t.leaf) +
		`,"plantedAt":` + i64(t.plantedAt) + `,"born":` + i64(t.born) + `,"height":` + i64(height) + `,"age":` + itoa(age) + `,"elong":` + itoa(elong) +
		`,"how":"` + howOf(t) + `","variety":` + itoa(t.variety) + `,"depth":` + itoa(t.depth) + `,"parent":` + itoa(t.parent) + `,"branch":` + itoa(t.branch) +
		`,"giver":"` + t.giver.String() + `","wish":` + itoa(t.wish) + `,"offer":`
	if t.offer == 0 {
		s += "null"
	} else {
		o := getOffer(t.offer)
		s += `{"id":` + itoa(o.id) + `,"to":"` + o.to.String() + `","branch":` + itoa(o.branch) + `,"gen":` + itoa(o.gen) + `,"wish":` + itoa(o.wish) + `,"height":` + i64(o.height) + `}`
	}
	s += `,"grafts":[`
	for i, g := range t.grafts {
		if i > 0 {
			s += ","
		}
		s += `{"on":0,"at":` + itoa(g.at) + `,"bound":` + itoa(g.bound) + `,"seed":` + u32(g.seed) +
			`,"habit":` + itoa(g.habit) + `,"blossom":` + itoa(g.blossom) + `,"leaf":` + itoa(g.leaf) +
			`,"from":` + itoa(g.from) + `,"branch":` + itoa(g.branch) + `,"height":` + i64(g.height) + `,"prunedAt":` + i64(g.pruned) + `}`
	}
	return s + "]}"
}

func u32(n uint32) string { return strconv.FormatUint(uint64(n), 10) }

// TreeJSON is one tree as JSON, for the web app.
func TreeJSON(id int) string { return treeObj(get(id), runtime.ChainHeight()) }

// bounds holds a requested offset and count to their limits.
func bounds(offset, count int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if count < 0 {
		count = 0
	}
	if count > MaxPage {
		count = MaxPage
	}
	return offset, count
}

// List is a page of the orchard for the web app, newest tree first: {"total":n,"height":h,"trees":[...]}.
// Each tree is the same object TreeJSON gives. Nothing is drawn, so a page costs little gas.
func List(offset, count int) string {
	offset, count = bounds(offset, count)
	height := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(`{"total":` + itoa(trees.Size()) + `,"height":` + i64(height) + `,"trees":[`)
	for i := 0; i < count && offset < trees.Size(); i++ {
		id := nextID - 1 - offset - i
		if id < 1 {
			break
		}
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(treeObj(get(id), height))
	}
	b.WriteString("]}")
	return b.String()
}

// carriers calls visit for the trees that now carry a limb cut from donor,
// oldest tree first, at most limit of them; more reports that there are others.
func carriers(donor, limit int, visit func(*tree)) (n int, more bool) {
	prefix := key(donor) + "/"
	spread.Iterate(prefix, key(donor)+"0", func(k string, _ any) bool {
		if n >= limit {
			more = true
			return true
		}
		n++
		id, _ := strconv.Atoi(k[len(prefix):])
		visit(get(id))
		return false
	})
	return n, more
}

// limbsFrom counts the limbs on t now that were cut from donor.
func limbsFrom(t *tree, donor int) int {
	n := 0
	for _, g := range t.live() {
		if g.from == donor {
			n++
		}
	}
	return n
}

// Spread is where a tree's wood went as limbs, for the web app: {"donor":id,"trees":[{"id","name","owner","cuttings"}],"cutShort":bool}
// for the trees that now carry a cutting grafted from it (at most MaxSpread).
func Spread(donor int) string {
	d := get(donor)
	var b strings.Builder
	b.WriteString(`{"donor":` + itoa(d.id) + `,"trees":[`)
	first := true
	_, more := carriers(d.id, MaxSpread, func(t *tree) {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"id":` + itoa(t.id) + `,"name":"` + t.name + `","owner":"` + t.owner.String() + `","cuttings":` + itoa(limbsFrom(t, d.id)) + `}`)
	})
	b.WriteString(`],"cutShort":` + strconv.FormatBool(more) + "}")
	return b.String()
}

// chainOf is t followed by the trees its wood passed through, newest first, at
// most MaxHands of them; more reports that the wood goes further back.
func chainOf(t *tree) (list []*tree, more bool) {
	list = []*tree{t}
	for t.parent != 0 && len(list) <= MaxHands {
		t = get(t.parent)
		list = append(list, t)
	}
	return list, t.parent != 0
}

// Hands is the hands a tree's wood came through, newest first, at most MaxHands:
// {"tree":id,"height":h,"hands":[{"tree","owner","born","child","passed","how","wish"}],"cutShort":bool}.
// Each entry is one hand: the tree the wood came from ("tree", its "owner", the
// block it was "born") and how it passed on to "child" at block "passed": "gift"
// with a wish, or "cut" with wish 0. The wishes a tree holds are the unbroken run
// of gifts at the start of the list: a cut breaks it.
func Hands(treeID int) string {
	list, more := chainOf(get(treeID))
	var b strings.Builder
	b.WriteString(`{"tree":` + itoa(treeID) + `,"height":` + i64(runtime.ChainHeight()) + `,"hands":[`)
	for i := 1; i < len(list); i++ {
		p, c := list[i], list[i-1]
		if i > 1 {
			b.WriteString(",")
		}
		b.WriteString(`{"tree":` + itoa(p.id) + `,"owner":"` + p.owner.String() + `","born":` + i64(p.born) +
			`,"child":` + itoa(c.id) + `,"passed":` + i64(c.born) + `,"how":"` + howOf(c) + `","wish":` + itoa(c.wish) + `}`)
	}
	b.WriteString(`],"cutShort":` + strconv.FormatBool(more) + "}")
	return b.String()
}

// children calls visit for the trees cut or given from parent, oldest first,
// until visit returns true.
func children(parent int, visit func(*tree) bool) {
	kin.Iterate(key(parent)+"/", key(parent)+"0", func(_ string, v any) bool {
		return visit(get(v.(int)))
	})
}

// lineOf is every tree grown from root by a cut or a gift, breadth first, at
// most MaxLine trees and MaxHands hands down; more reports that the line goes on.
func lineOf(root *tree) (list []*tree, more bool) {
	queue := []*tree{root}
	for i := 0; i < len(queue) && !more; i++ {
		children(queue[i].id, func(c *tree) bool {
			if c.depth-root.depth > MaxHands || len(queue) > MaxLine {
				more = true
				return true
			}
			queue = append(queue, c)
			return false
		})
	}
	return queue[1:], more
}

// deepest is the number of hands from root to the farthest tree of a line.
func deepest(root *tree, line []*tree) int {
	if len(line) == 0 {
		return 0
	}
	return line[len(line)-1].depth - root.depth // breadth first: the last is the farthest
}

// Line is every tree grown from this one by a cut or a gift, at any depth,
// nearest first: {"tree":id,"height":h,"deepest":n,"trees":[{"id","parent","depth","owner","born","plantedAt","how","wish"}],"cutShort":bool}.
// depth counts hands from the tree asked about (its own children are 1). At most
// MaxLine trees and MaxHands hands are listed; cutShort says the line goes on.
// Limbs grafted from the tree are in Spread.
func Line(treeID int) string {
	root := get(treeID)
	list, more := lineOf(root)
	var b strings.Builder
	b.WriteString(`{"tree":` + itoa(root.id) + `,"height":` + i64(runtime.ChainHeight()) + `,"deepest":` + itoa(deepest(root, list)) + `,"trees":[`)
	for i, t := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + itoa(t.id) + `,"parent":` + itoa(t.parent) + `,"depth":` + itoa(t.depth-root.depth) + `,"owner":"` + t.owner.String() +
			`","born":` + i64(t.born) + `,"plantedAt":` + i64(t.plantedAt) + `,"how":"` + howOf(t) + `","wish":` + itoa(t.wish) + `}`)
	}
	b.WriteString(`],"cutShort":` + strconv.FormatBool(more) + "}")
	return b.String()
}

func stateName(state int) string {
	switch state {
	case offerAccepted:
		return "accepted"
	case offerWithdrawn:
		return "withdrawn"
	}
	return "open"
}

// offerObj is one offer as JSON, with all that is needed to draw the tree it
// will grow: that tree starts at generation gen with no cutting.
func offerObj(o *offer) string {
	t := get(o.tree)
	return `{"id":` + itoa(o.id) + `,"tree":` + itoa(t.id) + `,"variety":` + itoa(t.variety) + `,"name":"` + t.name + `","owner":"` + t.owner.String() +
		`","to":"` + o.to.String() + `","branch":` + itoa(o.branch) + `,"seed":` + u32(o.seed) + `,"habit":` + itoa(o.habit) + `,"blossom":` + itoa(o.blossom) + `,"leaf":` + itoa(o.leaf) +
		`,"gen":` + itoa(o.gen) + `,"wish":` + itoa(o.wish) + `,"height":` + i64(o.height) + `,"state":"` + stateName(o.state) + `","closedAt":` + i64(o.closedAt) + `,"taken":` + itoa(o.taken) + `}`
}

// OfferJSON is one offer as JSON, open or closed, for a shared link.
func OfferJSON(offerID int) string { return offerObj(getOffer(offerID)) }

// newestOnTable calls visit for the open offers left for a stranger, newest first.
func newestOnTable(offset, count int, visit func(*offer)) {
	if count < 1 || offset >= table.Size() {
		return
	}
	table.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
		visit(v.(*offer))
		return false
	})
}

// Table is a page of the cuttings left for a stranger, newest first:
// {"total":n,"height":h,"offers":[...]}, at most MaxPage of them. Each is the
// same object OfferJSON gives.
func Table(offset, count int) string {
	offset, count = bounds(offset, count)
	var b strings.Builder
	b.WriteString(`{"total":` + itoa(table.Size()) + `,"height":` + i64(runtime.ChainHeight()) + `,"offers":[`)
	first := true
	newestOnTable(offset, count, func(o *offer) {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(offerObj(o))
	})
	b.WriteString("]}")
	return b.String()
}

// journey calls visit for entries of a variety's journey, oldest first.
func journey(varietyID, offset, count int, visit func(t *tree, g *graft)) {
	if count < 1 || offset >= getVariety(varietyID).steps {
		return
	}
	journeys.Iterate(key(varietyID)+"/"+key(offset+1), key(varietyID)+"/"+key(offset+count+1), func(_ string, v any) bool {
		s := v.(step)
		t := get(s.tree)
		if s.limb < 0 {
			visit(t, nil)
		} else {
			visit(t, t.grafts[s.limb])
		}
		return false
	})
}

// Variety is the line of wood that tree id belongs to, with a page of its
// journey, oldest first: {"variety","name","founder","breeder","height","trees",
// "keepers","deepest","limbs","total","journey":[{"how","tree","owner","from",
// "branch","giver","wish","block","prunedAt"}]}. An entry is a tree of this wood
// ("founder", "seedling", "cut" or "gift") or a limb of it bound onto a tree
// ("graft"). "variety" is the number of the first tree; any tree of the wood may
// be asked about.
func Variety(treeID, offset, count int) string {
	offset, count = bounds(offset, count)
	root := get(get(treeID).variety)
	v := getVariety(root.id)
	var b strings.Builder
	b.WriteString(`{"variety":` + itoa(root.id) + `,"name":"` + root.name + `","founder":` + strconv.FormatBool(root.founder) + `,"breeder":"` + root.owner.String() +
		`","height":` + i64(runtime.ChainHeight()) + `,"trees":` + itoa(v.trees) + `,"keepers":` + itoa(v.keepers) + `,"deepest":` + itoa(v.deepest) +
		`,"limbs":` + itoa(v.limbs) + `,"total":` + itoa(v.steps) + `,"journey":[`)
	first := true
	journey(root.id, offset, count, func(t *tree, g *graft) {
		if !first {
			b.WriteString(",")
		}
		first = false
		how, from, branch, giver, wish, block, pruned := howOf(t), t.parent, t.branch, t.giver, t.wish, t.born, int64(0)
		if g != nil {
			how, from, branch, giver, wish, block, pruned = "graft", g.from, g.branch, address(""), 0, g.height, g.pruned
		}
		b.WriteString(`{"how":"` + how + `","tree":` + itoa(t.id) + `,"owner":"` + t.owner.String() + `","from":` + itoa(from) + `,"branch":` + itoa(branch) +
			`,"giver":"` + giver.String() + `","wish":` + itoa(wish) + `,"block":` + i64(block) + `,"prunedAt":` + i64(pruned) + `}`)
	})
	b.WriteString("]}")
	return b.String()
}

// Grower is what the realm counts for an address: {"owner","trees","first",
// "seedling","tableAccepts","accepted","mayTakeFromTable"}. "accepted" is the
// cuttings of its own that others accepted; mayTakeFromTable is the table rule.
func Grower(who address) string {
	if !who.IsValid() {
		panic("that is not an address")
	}
	g := lookup(who)
	if g == nil {
		g = &grower{}
	}
	return `{"owner":"` + who.String() + `","trees":` + itoa(g.trees) + `,"first":` + itoa(g.first) + `,"seedling":` + itoa(g.seedling) +
		`,"tableAccepts":` + itoa(g.tableAccepts) + `,"accepted":` + itoa(g.accepted) + `,"mayTakeFromTable":` + strconv.FormatBool(g.tableAccepts < 1+g.accepted) + `}`
}

// Mark is the first tree of an address, drawn as it is now, as an SVG image that
// any realm can put on its page. It is empty for an address with no tree.
func Mark(who address) string {
	g := lookup(who)
	if g == nil {
		return ""
	}
	return growth.PictureSVG(growth.Grow(growthTree(get(g.first), runtime.ChainHeight())))
}
