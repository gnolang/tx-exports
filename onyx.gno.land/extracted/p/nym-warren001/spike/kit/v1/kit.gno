// Package kit is the spike version of Warren's room kit: the plain data
// types exchanged between the world core and player-deployed rooms.
package kit

// Ctx is what the world core hands to a room's verb handler.
type Ctx struct {
	Actor string // bech32 address of the acting player
	Room  string // pkgpath of the room being invoked (set by the core)
	Verb  string
	Args  []string
}

// Reply is a room's declarative answer. The core validates it and copies
// its primitives into core-owned records; it never keeps the slices.
type Reply struct {
	Lines []string
	Move  string // must be one of the room's own exits
}
