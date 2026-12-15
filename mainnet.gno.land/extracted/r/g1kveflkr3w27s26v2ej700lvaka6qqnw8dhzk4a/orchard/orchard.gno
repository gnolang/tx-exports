// Package orchard is Budwood: leave something that keeps growing. A tree grows
// as blocks pass. A cutting taken from it, or left by its grower for someone
// else, grows on as a new tree, and the chain remembers every hand.
//
// There is no money here and no administrator: the realm takes no coins, keeps
// no balance and has no function that changes a tree for anyone but its owner.
// Once a cutting is cut or accepted, nobody can revoke it, delete it or change
// where it came from. What a tree looks like is computed from a few integers by
// the package growth, the same rules the web app runs in the browser.
package orchard

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"

	"gno.land/p/g1kveflkr3w27s26v2ej700lvaka6qqnw8dhzk4a/growth"
	"gno.land/p/nt/avl/v0"
)

// Where this realm lives, for the links on its pages. Set when the realm is deployed.
const RealmPath = "/r/g1kveflkr3w27s26v2ej700lvaka6qqnw8dhzk4a/orchard"

// Hard limits: every call and every page stays within gas.
const (
	MaxTrees    = 2000 // in the whole orchard
	MaxPerOwner = 6    // trees one address holds, at most one of them a seedling
	MaxNameLen  = 24
	MaxRecords  = 12  // cuttings ever bound on one tree, the pruned ones included
	MaxPage     = 24  // trees, offers or journey entries one read returns
	MaxHands    = 12  // hands that Hands walks back and Line walks down
	MaxLine     = 100 // trees one Line read lists
	MaxSpread   = 50  // trees one Spread read lists
	founders    = 8
)

// The start of a tree, in generations. A tree raised from a seed starts at the
// first. A cutting anyone cuts starts at the third. A cutting its grower left
// starts at the grower's own generation, held to the fourth or fifth.
const (
	cutStart     = 3
	giftStartMin = 4
	giftStartMax = 5
)

var (
	blossomNames = [8]string{"white", "blush", "rose", "crimson", "apricot", "butter", "violet", "coral"}
	leafNames    = [4]string{"green", "lime", "deep", "copper"}
	habitNames   = [3]string{"upright", "spreading", "weeping"}

	// The eight wishes a gift can carry, numbered 1 to 8; 0 is no wish. The
	// list is closed: there is no free text anywhere on a cutting.
	wishWords = [9]string{"", "a long spring", "a new start", "a quiet year", "good company", "courage", "patience", "good luck", "a safe road"}
)

// graft is one cutting bound onto a tree as a limb. Its traits are copies of the
// donor's at the moment it was taken: nothing the donor does afterwards can
// change it. A pruned graft stays on record with the block it was removed at.
type graft struct {
	from, branch int // donor tree and the donor's branch the cutting came from
	at, bound    int // branch of this tree it is bound on, and the generation
	seed         uint32
	habit        int
	blossom      int
	leaf         int
	height       int64
	pruned       int64 // 0 while the limb is on the tree
}

type tree struct {
	id        int
	owner     address // empty for a founder tree, which nobody can change
	name      string  // the name of its variety
	seed      uint32
	habit     int
	blossom   int
	leaf      int
	plantedAt int64 // the growth clock: the tree's age is counted from this block
	born      int64 // the block the tree entered the orchard
	founder   bool

	// Where the wood came from. Written once, when the tree is made.
	variety int     // the first tree of this wood: a founder or a seedling
	depth   int     // hands between that first tree and this one
	parent  int     // the tree this one was cut from; 0 for a founder or a seedling
	branch  int     // the branch of the parent
	giver   address // who left the cutting; empty unless it was a gift
	wish    int     // 1 to 8 on a gift, 0 otherwise

	offer  int      // the open offer of a cutting of this tree, 0 for none
	grafts []*graft // every cutting ever bound here, oldest first
}

// offer is a cutting a grower has set aside: for one address, or on the table.
// What will grow from it is fixed when it is made.
type offer struct {
	id, tree, branch int
	seed             uint32
	habit            int
	blossom          int
	leaf             int
	gen              int     // generation the new tree starts at
	to               address // empty: on the table, for a stranger
	wish             int
	height           int64
	state            int // offerOpen, offerAccepted or offerWithdrawn
	closedAt         int64
	taken            int // the tree grown from it, once accepted
}

const (
	offerOpen = iota
	offerAccepted
	offerWithdrawn
)

// grower is what the realm counts for one address.
type grower struct {
	trees        int // trees it holds
	first        int // its first tree
	seedling     int // the tree it raised from a seed, 0 for none
	tableAccepts int // cuttings it accepted from the table
	accepted     int // cuttings it left that others accepted
}

// variety is what the realm counts for one line of wood and its name.
type variety struct {
	trees   int // trees of this wood, the first one included
	keepers int // distinct addresses that hold one of them
	deepest int // the most hands between the first tree and any of them
	limbs   int // limbs of this wood now bound on trees
	steps   int // entries of the journey
}

// step is one entry of a variety's journey: a tree that joined it, or a limb of
// its wood bound onto a tree.
type step struct {
	tree int
	limb int // index into the tree's grafts, -1 for the tree itself
}

var (
	trees     = avl.NewTree() // key(id) -> *tree
	growers   = avl.NewTree() // address -> *grower
	kin       = avl.NewTree() // key(parent)/key(child) -> child id: trees cut or given from a tree
	spread    = avl.NewTree() // key(donor)/key(tree) -> true: trees that now carry a limb from the donor
	offers    = avl.NewTree() // key(offer) -> *offer, kept after it closes
	table     = avl.NewTree() // key(offer) -> *offer: the open offers left for a stranger
	varieties = avl.NewTree() // key(first tree) -> *variety
	names     = avl.NewTree() // lower case variety name -> first tree id
	keepers   = avl.NewTree() // key(variety)/address -> true
	journeys  = avl.NewTree() // key(variety)/key(step) -> step

	nextID    = 1
	nextOffer = 1

	treeLimit = MaxTrees // a variable only so a test can reach it
)

func init() {
	head := int64(growth.GenStart[growth.MaxAge-1] + growth.LastSpan)
	now := runtime.ChainHeight()
	for i := 0; i < founders; i++ {
		add(&tree{
			name:      capital(blossomNames[i]) + " founder",
			seed:      growth.Mix(uint32(1857+i*7919), i+1, 91) | 1,
			habit:     i % 3,
			blossom:   i,
			leaf:      i % 4,
			plantedAt: now - head, // already grown, so there are cuttings to take on the first day
			born:      now,
			founder:   true,
		})
	}
}

func capital(s string) string { return strings.ToUpper(s[:1]) + s[1:] }

func itoa(n int) string { return strconv.Itoa(n) }

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// key pads a number so that keys sort in number order.
func key(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

// add puts a new tree in the orchard: it numbers it and writes every index and
// count. The caller has set where its wood came from.
func add(t *tree) {
	t.id = nextID
	nextID++
	trees.Set(key(t.id), t)
	if t.parent == 0 {
		t.variety = t.id
		varieties.Set(key(t.id), &variety{})
		names.Set(strings.ToLower(t.name), t.id)
	} else {
		kin.Set(key(t.parent)+"/"+key(t.id), t.id)
	}
	v := getVariety(t.variety)
	v.trees++
	if t.depth > v.deepest {
		v.deepest = t.depth
	}
	if t.owner != "" {
		g := growerOf(t.owner)
		g.trees++
		if g.first == 0 {
			g.first = t.id
		}
		if t.parent == 0 {
			g.seedling = t.id
		}
		k := key(t.variety) + "/" + t.owner.String()
		if !keepers.Has(k) {
			keepers.Set(k, true)
			v.keepers++
		}
	}
	record(t.variety, t.id, -1)
}

// record adds one entry to a variety's journey.
func record(varietyID, treeID, limb int) {
	v := getVariety(varietyID)
	v.steps++
	journeys.Set(key(varietyID)+"/"+key(v.steps), step{tree: treeID, limb: limb})
}

func get(id int) *tree {
	v := trees.Get(key(id))
	if v == nil {
		panic("there is no tree " + itoa(id))
	}
	return v.(*tree)
}

func getVariety(id int) *variety { return varieties.Get(key(id)).(*variety) }

func getOffer(id int) *offer {
	v := offers.Get(key(id))
	if v == nil {
		panic("there is no cutting offer " + itoa(id))
	}
	return v.(*offer)
}

// openOffer returns the offer if it can still be accepted or withdrawn.
func openOffer(id int) *offer {
	o := getOffer(id)
	if o.state == offerAccepted {
		panic("this cutting has already been accepted")
	}
	if o.state == offerWithdrawn {
		panic("this cutting was withdrawn")
	}
	return o
}

// lookup returns what is counted for an address, or nil if it holds nothing.
func lookup(a address) *grower {
	v := growers.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*grower)
}

func growerOf(a address) *grower {
	if g := lookup(a); g != nil {
		return g
	}
	g := &grower{}
	growers.Set(a.String(), g)
	return g
}

// caller is the wallet that signed the call, once the call is known to be a
// plain wallet call that sends no coins.
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this from a wallet, not from another realm")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("this realm takes no coins")
	}
	return prev.Address()
}

// mine returns the tree if the caller owns it.
func mine(owner address, id int) *tree {
	t := get(id)
	if t.founder || t.owner != owner {
		panic("this tree is not yours")
	}
	return t
}

// room stops the call if the orchard or the address cannot hold one more tree.
func room(owner address) {
	if trees.Size() >= treeLimit {
		panic("the orchard is full")
	}
	if g := lookup(owner); g != nil && g.trees >= MaxPerOwner {
		panic("one address holds at most " + itoa(MaxPerOwner) + " trees")
	}
}

// grownBranch stops the call unless branch is wood of t that has finished a
// generation, and returns the generation t is in.
func grownBranch(t *tree, branch int, now int64) int {
	age, _ := growth.AgeAt(now - t.plantedAt)
	if age < 2 || !growth.HasBranch(t.seed, t.habit, branch, age-1) {
		panic("that branch has not grown yet")
	}
	return age
}

func cleanName(name string) string {
	if len(name) < 1 || len(name) > MaxNameLen {
		panic("the name takes 1 to " + itoa(MaxNameLen) + " characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '\''
		if !ok {
			panic("the name takes letters, digits, spaces, hyphens and apostrophes")
		}
	}
	if name[0] == ' ' || name[len(name)-1] == ' ' || strings.Contains(name, "  ") {
		panic("the name cannot start or end with a space or hold two in a row")
	}
	return name
}

func seedFor(owner address, id int, height int64) uint32 {
	sum := sha256.Sum256([]byte("budwood/seed/" + owner.String() + "/" + itoa(id) + "/" + i64(height)))
	s := uint32(sum[0])<<24 | uint32(sum[1])<<16 | uint32(sum[2])<<8 | uint32(sum[3])
	if s == 0 {
		return 1
	}
	return s
}

// tell emits the one event of an act. Every event names the tree it made or
// changed, that tree's parent (0 for none) and its owner.
func tell(act string, t *tree, more ...string) {
	attrs := []string{"tree", itoa(t.id), "parent", itoa(t.parent), "owner", t.owner.String()}
	chain.Emit(act, append(attrs, more...)...)
}

// Plant raises a seedling, the only way a new variety enters the orchard, and
// returns the tree's number. An address raises one, and its name must not be
// taken (letter case does not count); every tree cut or given from it keeps the
// name. The tree starts at its first generation: its form comes from its traits
// and from where the planter's address, the tree's number and the block height
// put its seed. habit is 0 upright, 1 spreading, 2 weeping; blossom 0 to 7;
// leaf 0 to 3.
func Plant(cur realm, name string, habit, blossom, leaf int) int {
	owner := caller(cur)
	name = cleanName(name)
	if habit < 0 || habit >= len(habitNames) || blossom < 0 || blossom >= len(blossomNames) || leaf < 0 || leaf >= len(leafNames) {
		panic("habit is 0 to 2, blossom 0 to 7 and leaf 0 to 3")
	}
	if g := lookup(owner); g != nil && g.seedling != 0 {
		panic("this address has raised its seedling; take or accept a cutting instead")
	}
	if names.Has(strings.ToLower(name)) {
		panic("a variety already has that name")
	}
	room(owner)
	now := runtime.ChainHeight()
	t := &tree{owner: owner, name: name, seed: seedFor(owner, nextID, now), habit: habit, blossom: blossom, leaf: leaf, plantedAt: now, born: now}
	add(t)
	tell("Plant", t)
	return t.id
}

// sprout is the new tree a branch of from grows into, starting at generation gen.
func sprout(owner address, from *tree, branch int, seed uint32, habit, blossom, leaf, gen int) *tree {
	now := runtime.ChainHeight()
	return &tree{
		owner: owner, name: from.name, seed: seed, habit: habit, blossom: blossom, leaf: leaf,
		plantedAt: now - int64(growth.GenStart[gen-1]), born: now,
		variety: from.variety, depth: from.depth + 1, parent: from.id, branch: branch,
	}
}

// Take cuts a grown branch of any tree, founders included, and returns the
// number of the new tree it grows into. The new tree is that branch's wood, with
// the donor's traits and name, and starts at its third generation. A cut carries
// no wish. The same branch always grows the same tree.
func Take(cur realm, donorID, donorBranch int) int {
	owner := caller(cur)
	d := get(donorID)
	grownBranch(d, donorBranch, runtime.ChainHeight())
	room(owner)
	t := sprout(owner, d, donorBranch, growth.CuttingSeed(d.seed, donorBranch), d.habit, d.blossom, d.leaf, cutStart)
	add(t)
	tell("Take", t, "branch", itoa(donorBranch))
	return t.id
}

// Offer sets a cutting of a grown branch of your tree aside, with one wish (1 to
// 8), for the address `to`, or on the table for a stranger when `to` is empty.
// It returns the number of the offer. The branch, the wood and the generation
// the new tree will start at (yours now, held to 4 or 5) are fixed here. A tree
// has one open offer at a time; founders never give.
func Offer(cur realm, treeID, branch int, to address, wish int) int {
	owner := caller(cur)
	t := mine(owner, treeID)
	if wish < 1 || wish >= len(wishWords) {
		panic("a cutting left for someone carries one wish, 1 to 8")
	}
	if to != "" && !to.IsValid() {
		panic("that is not an address")
	}
	if to == owner {
		panic("you cannot leave a cutting for yourself")
	}
	if t.offer != 0 {
		panic("this tree already has a cutting set aside; withdraw it first")
	}
	now := runtime.ChainHeight()
	gen := grownBranch(t, branch, now)
	if gen < giftStartMin {
		gen = giftStartMin
	}
	if gen > giftStartMax {
		gen = giftStartMax
	}
	o := &offer{
		id: nextOffer, tree: t.id, branch: branch,
		seed: growth.CuttingSeed(t.seed, branch), habit: t.habit, blossom: t.blossom, leaf: t.leaf,
		gen: gen, to: to, wish: wish, height: now,
	}
	nextOffer++
	offers.Set(key(o.id), o)
	if to == "" {
		table.Set(key(o.id), o)
	}
	t.offer = o.id
	tell("Offer", t, "offer", itoa(o.id), "branch", itoa(branch), "to", to.String(), "wish", itoa(wish))
	return o.id
}

// Accept grows the cutting of an open offer into a new tree of yours and returns
// its number. The tree keeps, for good, the tree it was left from, who left it
// and the wish. Nobody accepts their own offer, or one left for someone else.
// The table keeps itself: an address may accept from it while its accepts from
// the table are fewer than one plus the cuttings of its own that others have
// accepted.
func Accept(cur realm, offerID int) int {
	owner := caller(cur)
	o := openOffer(offerID)
	from := get(o.tree)
	if from.owner == owner {
		panic("this is your own cutting")
	}
	if o.to != "" && o.to != owner {
		panic("this cutting was left for someone else")
	}
	if g := lookup(owner); o.to == "" && g != nil && g.tableAccepts >= 1+g.accepted {
		panic("take one, leave one: you can accept from the table again once someone accepts a cutting of yours")
	}
	room(owner)
	t := sprout(owner, from, o.branch, o.seed, o.habit, o.blossom, o.leaf, o.gen)
	t.giver = from.owner
	t.wish = o.wish
	add(t)
	if o.to == "" {
		growerOf(owner).tableAccepts++
	}
	growerOf(from.owner).accepted++
	closeOffer(o, from, offerAccepted)
	o.taken = t.id
	tell("Accept", t, "offer", itoa(o.id), "branch", itoa(o.branch), "giver", from.owner.String(), "wish", itoa(o.wish))
	return t.id
}

// Withdraw takes back an offer of yours that nobody has accepted. An accepted
// cutting cannot be taken back by anyone.
func Withdraw(cur realm, offerID int) {
	owner := caller(cur)
	o := openOffer(offerID)
	t := mine(owner, o.tree)
	closeOffer(o, t, offerWithdrawn)
	tell("Withdraw", t, "offer", itoa(o.id))
}

func closeOffer(o *offer, from *tree, state int) {
	o.state = state
	o.closedAt = runtime.ChainHeight()
	if o.to == "" {
		table.Remove(key(o.id))
	}
	from.offer = 0
}

// live are the cuttings that are on the tree now, oldest first.
func (t *tree) live() []*graft {
	out := make([]*graft, 0, len(t.grafts))
	for _, g := range t.grafts {
		if g.pruned == 0 {
			out = append(out, g)
		}
	}
	return out
}

// Graft binds a cutting onto your tree as a limb. The cutting is a branch of
// another tree that has already grown (not the one still lengthening); you bind
// it on one of your own branches, at most three generations old and with no
// other cutting on it, above it or below it. Your branch is cut back to the
// union and the donor's wood grows on from there, in the donor's blossom and
// leaf. The donor is recorded with the graft and nothing the donor does later
// changes it. A tree carries four cuttings at a time and twelve in its life.
func Graft(cur realm, treeID, stock, donorID, donorBranch int) {
	owner := caller(cur)
	t := mine(owner, treeID)
	live := t.live()
	if len(live) >= growth.MaxGrafts {
		panic("a tree carries at most " + itoa(growth.MaxGrafts) + " cuttings; prune one first")
	}
	if len(t.grafts) >= MaxRecords {
		panic("this tree has had its " + itoa(MaxRecords) + " cuttings; no more can be bound")
	}
	if donorID == treeID {
		panic("a tree cannot give a cutting to itself")
	}
	d := get(donorID)
	now := runtime.ChainHeight()
	age, _ := growth.AgeAt(now - t.plantedAt)
	bound := age - 1 // the cutting seats at once, in the generation that is growing now
	if bound < 2 {
		panic("your tree is too young to graft: wait for its third generation")
	}
	others := make([]int, 0, len(live))
	for _, g := range live {
		others = append(others, g.at)
	}
	if !growth.StockOK(t.seed, t.habit, stock, bound, others) {
		panic("a cutting cannot be bound on that branch now")
	}
	grownBranch(d, donorBranch, now)
	t.grafts = append(t.grafts, &graft{
		from: donorID, branch: donorBranch, at: stock, bound: bound,
		seed: growth.CuttingSeed(d.seed, donorBranch), habit: d.habit, blossom: d.blossom, leaf: d.leaf, height: now,
	})
	spread.Set(key(donorID)+"/"+key(treeID), true)
	getVariety(d.variety).limbs++
	record(d.variety, t.id, len(t.grafts)-1)
	tell("Graft", t, "donor", itoa(donorID), "branch", itoa(donorBranch), "at", itoa(stock))
}

// Prune removes the newest cutting that is on your tree; the branch it was bound
// on grows back as it would have. Older cuttings stay exactly as they are. The
// removed one stays on record with the block it was removed at.
func Prune(cur realm, treeID int) {
	owner := caller(cur)
	t := mine(owner, treeID)
	live := t.live()
	if len(live) == 0 {
		panic("there is no cutting on this tree")
	}
	last := live[len(live)-1]
	last.pruned = runtime.ChainHeight()
	still := false
	for _, g := range live[:len(live)-1] {
		if g.from == last.from {
			still = true
		}
	}
	if !still {
		spread.Remove(key(last.from) + "/" + key(treeID))
	}
	getVariety(get(last.from).variety).limbs--
	tell("Prune", t, "donor", itoa(last.from), "at", itoa(last.at))
}
