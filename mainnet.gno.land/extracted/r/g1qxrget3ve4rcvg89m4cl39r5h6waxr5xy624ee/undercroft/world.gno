// Package undercroft is a dungeon beneath the tavern where every room is a
// realm someone else wrote.
//
// A room realm digs itself into the grid from its init:
//
//	func init(cur realm) {
//		undercroft.Dig(cross(cur), 2, -1, "Echo Cellar", "It repeats you.", &cellar{})
//	}
//
// Visitors walk between rooms with Go and Walk. Each time a visitor looks,
// acts or knocks, the Undercroft calls the room's code and hands it a Visit:
// a capability that lets the room read the visitor, mint its own items and
// speak, and that expires the moment the call returns.
package undercroft

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/atlas"
)

// Limits. They keep the grid fair while it is young and every call bounded.
const (
	MaxRoomsPerOwner = 4  // rooms (living or chambers) one address may dig
	DigCooldown      = 30 // blocks between two digs by the same address
	MaxWalk          = 12 // steps in one Walk
	MaxNameLen       = 40
	MaxBlurbLen      = 140
	MaxChamberLen    = 700
	MaxSayLen        = 240
	MaxSayLines      = 6
	MaxHandleLen     = 24
	InventoryCap     = 99
	journalLen       = 16
	recentLen        = 48
)

var (
	rooms   []*roomRec         // index == room id
	byPos   = avl.NewTree()    // atlas.Pos.Key() -> *roomRec
	byPath  = avl.NewTree()    // realm path -> *roomRec
	items   = avl.NewTree()    // item id -> *itemRec
	players = avl.NewTree()    // address string -> *player
	diggers = avl.NewTree()    // address string -> *digger
	recent  [recentLen]event   // ring buffer of world events
	recentN int                // events ever recorded
	warden  address            // may seal rooms
	busy    bool               // true while room code runs: no re-entry
	selfPath = "gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

type digger struct {
	count int
	last  int64
}

type event struct {
	height int64
	text   string
}

func init(cur realm) {
	warden = unsafe.OriginCaller()
	if cur.PkgPath() != "" {
		selfPath = cur.PkgPath()
	}
	house := &roomRec{
		id:     0,
		pos:    atlas.Origin,
		kind:   KindHouse,
		name:   "The Trapdoor",
		blurb:  "A hatch under the tavern floor. Every tunnel starts here.",
		path:   selfPath,
		owner:  warden,
		impl:   &trapdoor{},
		height: runtime.ChainHeight(),
	}
	register(house)
	defineItem(house, "lantern", "Lantern", "🏮", "A tin lantern from the tavern. Proof you went down the hatch.")
}

// Dig registers the calling realm as a living room at (x, y). Call it from
// the room realm's init so the deployer becomes the owner. The cell must be
// empty, inside the grid, and next to an existing room.
func Dig(cur realm, x, y int, name, blurb string, room Room) int {
	assertNotBusy()
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("undercroft: Dig must be called by a room realm, from its init")
	}
	path := caller.PkgPath()
	if !strings.HasPrefix(path, "gno.land/r/") {
		panic("undercroft: only realms can be rooms")
	}
	if byPath.Has(path) {
		panic("undercroft: " + path + " is already a room")
	}
	if room == nil {
		panic("undercroft: a room needs an implementation")
	}
	owner := unsafe.OriginCaller()
	pos := atlas.Pos{X: x, Y: y}
	assertDiggable(pos, owner)
	r := &roomRec{
		id:     len(rooms),
		pos:    pos,
		kind:   KindLiving,
		name:   cleanLine(name, MaxNameLen, "a room name"),
		blurb:  cleanLine(blurb, MaxBlurbLen, ""),
		path:   path,
		owner:  owner,
		impl:   room,
		height: runtime.ChainHeight(),
	}
	register(r)
	noteDig(owner)
	chain.Emit("Dug", "room", strconv.Itoa(r.id), "path", path, "owner", owner.String(), "cell", pos.String())
	remember(handleOf(owner) + " dug **" + r.name + "** at " + pos.String())
	return r.id
}

// DefineItem lets a room realm declare an item it can later Give.
// Item ids are namespaced by the room's realm path, so a room can only mint
// its own items, while any room may check for items minted elsewhere.
func DefineItem(cur realm, slug, name, glyph, about string) string {
	assertNotBusy()
	caller := cur.Previous()
	v := byPath.Get(caller.PkgPath())
	if v == nil || !caller.IsCode() {
		panic("undercroft: only a room realm can define items")
	}
	return defineItem(v.(*roomRec), slug, name, glyph, about)
}

// Carve digs a text-only chamber at (x, y). No code needed: one transaction
// from a wallet. The text is shown to everyone who enters.
func Carve(cur realm, x, y int, name, text string) int {
	assertNotBusy()
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("undercroft: chambers are carved by people, not code")
	}
	owner := caller.Address()
	pos := atlas.Pos{X: x, Y: y}
	assertDiggable(pos, owner)
	body := cleanBlock(text, MaxChamberLen)
	if body == "" {
		panic("undercroft: a chamber needs a description")
	}
	r := &roomRec{
		id:     len(rooms),
		pos:    pos,
		kind:   KindChamber,
		name:   cleanLine(name, MaxNameLen, "a chamber name"),
		blurb:  firstLine(body, MaxBlurbLen),
		owner:  owner,
		impl:   &chamber{text: body},
		height: runtime.ChainHeight(),
	}
	register(r)
	noteDig(owner)
	chain.Emit("Carved", "room", strconv.Itoa(r.id), "owner", owner.String(), "cell", pos.String())
	remember(handleOf(owner) + " carved **" + r.name + "** at " + pos.String())
	return r.id
}

// Seal closes a room: nobody can enter or look at it. Warden only.
func Seal(cur realm, id int, reason string) {
	assertWarden(cur)
	seal(id, reason)
}

func seal(id int, reason string) {
	r := mustRoom(id)
	if r.kind == KindHouse {
		panic("undercroft: the Trapdoor cannot be sealed")
	}
	r.sealed = true
	r.sealWhy = cleanLine(reason, MaxBlurbLen, "")
	// anyone standing inside is walked back to the Trapdoor
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*player)
		if p.at == id {
			p.at = 0
			p.note("The warden sealed " + r.name + ". You climb back to the Trapdoor.")
		}
		return false
	})
	chain.Emit("Sealed", "room", strconv.Itoa(id))
	remember("The warden sealed **" + r.name + "**")
}

// Unseal reopens a sealed room. Warden only.
func Unseal(cur realm, id int) {
	assertWarden(cur)
	r := mustRoom(id)
	r.sealed = false
	r.sealWhy = ""
	chain.Emit("Unsealed", "room", strconv.Itoa(id))
}

// SetWarden hands the warden's keys to someone else. Warden only.
func SetWarden(cur realm, next address) {
	assertWarden(cur)
	if !next.IsValid() {
		panic("undercroft: invalid address")
	}
	warden = next
}

// ---- internals ----

func register(r *roomRec) {
	rooms = append(rooms, r)
	byPos.Set(r.pos.Key(), r)
	if r.path != "" {
		byPath.Set(r.path, r)
	}
}

func defineItem(r *roomRec, slug, name, glyph, about string) string {
	if !validSlug(slug) {
		panic("undercroft: item slugs are 1-24 chars of a-z, 0-9 and '-'")
	}
	id := ItemID(r.path, slug)
	if items.Has(id) {
		panic("undercroft: item " + id + " already exists")
	}
	if len(r.items) >= 8 {
		panic("undercroft: a room may define at most 8 items")
	}
	it := &itemRec{
		id:    id,
		slug:  slug,
		name:  cleanLine(name, 32, "an item name"),
		glyph: cleanLine(glyph, 16, ""),
		about: cleanLine(about, MaxBlurbLen, ""),
		room:  r.id,
	}
	items.Set(id, it)
	r.items = append(r.items, id)
	return id
}

func assertDiggable(pos atlas.Pos, owner address) {
	if !pos.In() {
		panic("undercroft: " + pos.String() + " is outside the survey (radius " + strconv.Itoa(atlas.Radius) + ")")
	}
	if byPos.Has(pos.Key()) {
		panic("undercroft: " + pos.String() + " is already dug")
	}
	touching := false
	for _, d := range atlas.Dirs {
		if byPos.Has(pos.Step(d).Key()) {
			touching = true
			break
		}
	}
	if !touching {
		panic("undercroft: " + pos.String() + " must touch an existing room")
	}
	if owner == warden {
		return
	}
	if v := diggers.Get(owner.String()); v != nil {
		d := v.(*digger)
		if d.count >= MaxRoomsPerOwner {
			panic("undercroft: each address may dig " + strconv.Itoa(MaxRoomsPerOwner) + " rooms")
		}
		if wait := d.last + DigCooldown - runtime.ChainHeight(); wait > 0 {
			panic("undercroft: let the dust settle, dig again in " + strconv.FormatInt(wait, 10) + " blocks")
		}
	}
}

func noteDig(owner address) {
	v := diggers.Get(owner.String())
	if v == nil {
		v = &digger{}
		diggers.Set(owner.String(), v)
	}
	d := v.(*digger)
	d.count++
	d.last = runtime.ChainHeight()
}

func assertWarden(cur realm) {
	caller := cur.Previous()
	if !caller.IsUser() || caller.Address() != warden {
		panic("undercroft: warden only")
	}
}

func assertNotBusy() {
	if busy {
		panic("undercroft: room code cannot call back into the Undercroft")
	}
}

func mustRoom(id int) *roomRec {
	if id < 0 || id >= len(rooms) {
		panic("undercroft: no room #" + strconv.Itoa(id))
	}
	return rooms[id]
}

func roomAt(pos atlas.Pos) *roomRec {
	v := byPos.Get(pos.Key())
	if v == nil {
		return nil
	}
	return v.(*roomRec)
}

func remember(text string) {
	recent[recentN%recentLen] = event{height: runtime.ChainHeight(), text: text}
	recentN++
}

// recentEvents returns up to n world events, newest first.
func recentEvents(n int) []event {
	var out []event
	for i := recentN - 1; i >= 0 && i >= recentN-recentLen && len(out) < n; i-- {
		out = append(out, recent[i%recentLen])
	}
	return out
}
