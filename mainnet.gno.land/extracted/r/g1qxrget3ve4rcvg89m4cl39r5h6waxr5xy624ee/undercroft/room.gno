package undercroft

import "gno.land/p/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/atlas"

// Room is what a realm hands to the Undercroft when it digs itself in.
// Look describes the room to the visitor in markdown. It runs with the
// room's own storage, so a room may keep and change its own state.
type Room interface {
	Look(v *Visit) string
}

// Actor is optional. Rooms that implement it answer custom verbs:
// "pull lever", "answer ember", "shout hello". The verb "use" is sent when
// a visitor offers an item; Visit.Offered tells which one.
type Actor interface {
	Act(v *Visit, verb, arg string) string
}

// Gate is optional. Rooms that implement it decide who may enter.
// A refusal keeps the visitor where they were and shows the reason.
type Gate interface {
	Admit(v *Visit) (ok bool, reason string)
}

// Hints is optional. Verbs lists the custom verbs a room understands, so
// clients can offer them as buttons.
type Hints interface {
	Verbs() []string
}

// Kinds of rooms.
const (
	KindHouse   = atlas.KindHouse   // built into the Undercroft itself
	KindLiving  = atlas.KindLiving  // a room backed by its own realm
	KindChamber = atlas.KindChamber // text carved by a visitor, no code
)

// roomRec is the Undercroft's record of one room.
type roomRec struct {
	id       int
	pos      atlas.Pos
	kind     byte
	name     string
	blurb    string
	path     string // realm package path; "" for chambers
	owner    address
	impl     Room
	sealed   bool
	sealWhy  string
	height   int64
	visits   int
	visitors int
	items    []string // item ids defined by this room
}

func (r *roomRec) kindName() string {
	switch {
	case r.sealed:
		return "sealed"
	case r.kind == KindHouse:
		return "house"
	case r.kind == KindChamber:
		return "chamber"
	}
	return "living"
}

func (r *roomRec) cell() atlas.Cell {
	k := r.kind
	if r.sealed {
		k = atlas.KindSealed
	}
	return atlas.Cell{Pos: r.pos, Kind: k, ID: r.id}
}

// itemRec describes an item a room can mint.
type itemRec struct {
	id     string // "<room realm path>:<slug>"
	slug   string
	name   string
	glyph  string
	about  string
	room   int
	minted int
}

// ItemID is the global id of the item `slug` defined by the room realm at `path`.
// Rooms use it to recognise items minted by other rooms.
func ItemID(path, slug string) string { return path + ":" + slug }
