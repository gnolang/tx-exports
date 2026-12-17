// Package rigging describes the tavern rafters of Cut Loose: things that
// hang from hooks and from each other, the six teaching levels, the nightly
// rigging, and a predictor for what a hold-count sweep removes.
//
// The package never deletes an object. Letting go of a rope is a plain
// assignment; whatever nothing holds any more is removed by the chain when
// the transaction ends.
package rigging

// Kinds of things. A hook is an anchor: the rig itself holds it.
const (
	KindHook       = "hook"
	KindLantern    = "lantern"
	KindBarrel     = "barrel"
	KindKeg        = "keg"
	KindChandelier = "chandelier"
	KindSign       = "sign"
	KindBell       = "bell"
)

// Where a hidden hold lives. Each one is an ordinary reference kept somewhere
// else in the tavern, so the thing counts as held even with no rope above it.
const (
	WhereLedger = "ledger" // a slice: the lost-and-found ledger
	WherePocket = "pocket" // an avl tree: a gnome's pocket
	WhereRing   = "ring"   // a map: the keeper's key ring
)

// Thing is one object in the rafters: a list of slots, each a rope down to
// another thing. A nil slot means the rope is cut. Being a slice of things, it
// is a single stored object and holds nothing else, to keep the bytes locked
// per rig small: its kind and name come from the shape, by the position the
// rig was built in.
type Thing []Thing

// Same reports whether two things are the same object. A nil thing is the
// same as nothing.
func Same(a, b Thing) bool {
	if len(a) == 0 || len(b) == 0 {
		return len(a) == 0 && len(b) == 0
	}
	return &a[0] == &b[0]
}

// Def names a thing in a shape. Its index in Shape.Things is its ID. A hook
// holds exactly one thing, in slot 0; any other thing holds up to two.
type Def struct {
	Kind string
	Name string
}

// Rope says: thing From holds thing To in slot Slot of its Holds.
// A rope's number is its index in Shape.Ropes.
type Rope struct {
	From int
	Slot int
	To   int
}

// Hidden says: thing Thing is also kept in a container outside the ropes.
type Hidden struct {
	Where string
	Key   string
	Thing int
}

// Shape is the plain description of a rigging. It holds no pointers.
type Shape struct {
	Level  int
	Name   string // what the level is called before the answer; says nothing of the rule
	Blurb  string // one line about what hangs in it; says nothing of the rule
	Title  string // the rule the level shows; shown only after a cut
	Lesson string // the rule in a sentence; shown only after a cut
	Things []Def
	Ropes  []Rope
	Hidden []Hidden
}
