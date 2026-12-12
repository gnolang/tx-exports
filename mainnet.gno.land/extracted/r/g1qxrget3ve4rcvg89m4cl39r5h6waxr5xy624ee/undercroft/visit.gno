package undercroft

import (
	"chain"
	"chain/runtime"
	"strconv"
)

// Visit is the capability a room receives each time the Undercroft calls
// it. It is created for one call and dies when that call returns: a room
// that keeps a Visit and uses it later gets a panic, not a free mint.
//
// Visit is declared in this realm, so rooms cannot build one, and its
// methods run with this realm's storage (interrealm borrow rule #1). That is
// what lets a room mint its own items without being able to touch anything
// else here.
type Visit struct {
	live    bool
	room    *roomRec
	p       *player
	first   bool
	offered string
	lines   []string
}

func newVisit(r *roomRec, p *player, offered string) *Visit {
	return &Visit{live: true, room: r, p: p, first: p.visitsTo(r.id) <= 1, offered: offered}
}

// end kills the visit and returns what the room said.
func (v *Visit) end() []string {
	v.live = false
	return v.lines
}

func (v *Visit) check() {
	if !v.live {
		panic("undercroft: this visit has ended")
	}
}

// Player is the visitor's address.
func (v *Visit) Player() address { v.check(); return v.p.addr }

// Handle is the visitor's display name.
func (v *Visit) Handle() string { v.check(); return v.p.handle }

// Room is this room's id on the survey.
func (v *Visit) Room() int { v.check(); return v.room.id }

// Visits counts how many times this visitor has entered this room,
// including now.
func (v *Visit) Visits() int { v.check(); return v.p.visitsTo(v.room.id) }

// First reports whether this is the visitor's first time here.
func (v *Visit) First() bool { v.check(); return v.first }

// Height is the current block height.
func (v *Visit) Height() int64 { v.check(); return runtime.ChainHeight() }

// Seed is a number that changes with the block, the visitor, the room and
// the visit count. Good for flavour, not for stakes: validators can see it.
func (v *Visit) Seed() uint64 {
	v.check()
	s := strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + v.p.addr.String() + "|" +
		strconv.Itoa(v.room.id) + "|" + strconv.Itoa(v.p.visitsTo(v.room.id)) + "|" + strconv.Itoa(v.p.steps)
	var h uint64 = 14695981039346656037
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

// Ghost is true when nobody is really there: the room is being previewed
// on its web page. Rooms should skip side effects (carving names, counting
// visitors) for ghosts; nothing a ghost changes is ever saved.
func (v *Visit) Ghost() bool { v.check(); return v.p.addr == address("") }

// Has reports whether the visitor carries at least one of item id
// (see ItemID). Any room may check any item.
func (v *Visit) Has(id string) bool { v.check(); return v.p.count(id) > 0 }

// Count is how many of item id the visitor carries.
func (v *Visit) Count(id string) int { v.check(); return v.p.count(id) }

// Item returns the full id of this room's item slug.
func (v *Visit) Item(slug string) string { v.check(); return ItemID(v.room.path, slug) }

// Give mints n of this room's own item slug to the visitor and returns
// their new count (capped at InventoryCap). A room can only mint items it
// defined with DefineItem.
func (v *Visit) Give(slug string, n int) int {
	v.check()
	if n < 1 || n > 10 {
		panic("undercroft: give between 1 and 10 at a time")
	}
	id := ItemID(v.room.path, slug)
	it := items.Get(id)
	if it == nil || it.(*itemRec).room != v.room.id {
		panic("undercroft: " + v.room.name + " has no item " + strconv.Quote(slug))
	}
	rec := it.(*itemRec)
	before := v.p.count(id)
	after := v.p.add(id, n)
	if gained := after - before; gained > 0 {
		rec.minted += gained
		v.p.note("Received " + rec.glyph + " " + rec.name + " in " + v.room.name)
		chain.Emit("Gave", "room", strconv.Itoa(v.room.id), "item", id, "player", v.p.addr.String(), "n", strconv.Itoa(gained))
	}
	return after
}

// Take removes n of item id from the visitor. A room may take its own items
// at any time, and another room's item only when the visitor offered it
// with Use. Returns false (taking nothing) if the visitor has fewer than n.
func (v *Visit) Take(id string, n int) bool {
	v.check()
	if n < 1 {
		panic("undercroft: take at least one")
	}
	it := items.Get(id)
	own := it != nil && it.(*itemRec).room == v.room.id
	if !own && id != v.offered {
		panic("undercroft: a room can only take its own items, or the one offered to it")
	}
	if v.p.count(id) < n {
		return false
	}
	v.p.add(id, -n)
	name := id
	if it != nil {
		name = it.(*itemRec).glyph + " " + it.(*itemRec).name
	}
	v.p.note("Gave up " + name + " in " + v.room.name)
	return true
}

// Offered is the item id the visitor is offering with Use, or "".
func (v *Visit) Offered() string { v.check(); return v.offered }

// Say adds a line to what the visitor reads after this call.
func (v *Visit) Say(line string) {
	v.check()
	if len(v.lines) >= MaxSayLines {
		return
	}
	line = cleanLine(line, MaxSayLen, "")
	if line != "" {
		v.lines = append(v.lines, line)
	}
}
