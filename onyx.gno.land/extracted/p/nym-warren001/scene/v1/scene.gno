// Package scene draws Warren's rooms: 12×8 tiles of original 16-pixel art,
// described by a short spec a room hands the world when it registers
// (docs/design-core.md §5).
//
// Scenes are data, never code. The world validates a spec once, stores it,
// and draws it on every look without calling the room:
//
//	bg=brick;floor=carpet;prop=bookshelf@0,0;prop=lever@3,2;light=candle@7,3
//
// SVG is deterministic and never panics, whatever it is given.
// web/src/scene/scene.ts is a line-for-line port of this file that produces
// the same bytes; the generated parity test holds the two together.
//
// The art and the vocabulary (sprites_gen.gno) are generated from the sprite
// grids in tools/tiles/ by tools/tiles/gen.mjs.
//
// Gas and storage notes. A package-level table (an array, a map, a struct)
// is a stored object: it is charged storage deposit when the package is
// added and costs ~59k gas plus ~20 a byte to load in every transaction
// that reads it, and every package variable adds a ~66k heap item on top.
// Code is neither: the chain keeps function bodies with the package's
// source, so the art and the vocabulary are switches in sprites_gen.gno,
// small tables are literals or constants inside the functions that use them,
// and this package declares no variables at all. The GnoVM also charges for
// every interpreted step but next to nothing per byte of string
// concatenation, so this file builds strings with + (strings.Builder and
// []byte appends are interpreted, and cost about 250 gas a byte) and keeps
// per-character loops down to one comparison.
package scene

import "strings"

// The room is Cols × Rows tiles of Tile pixels. Row 0 is the back wall.
const Cols, Rows, Tile = 12, 8, 16

const (
	MaxSpec    = 512 // bytes in a spec
	MaxClauses = 24  // clauses in a spec
	MaxName    = 12  // bytes in a prop name
	MaxPairs   = 24  // name=state pairs in a scene state
	MaxPeople  = 8   // avatars drawn; the rest show as a "+N" badge
)

// exitCells marks, row by row, every cell an exit may be drawn on (§5.3):
// the arches at x = 1, 3, 8, 10 and the north doorway at 5–6 in the back
// wall, the ladder (up), the west and east edges, the trapdoor (down) and
// the south edge. A spec cannot know which exits its room will get, so no
// prop may stand on any of them.
const exitCells = ".x.x.xx.x.x." +
	".x.........." +
	"............" +
	"............" +
	"x..........x" +
	"............" +
	"..........x." +
	".....xx....."

// ---------------------------------------------------------------------------
// API

// Validate returns "" if spec is a valid scene spec, or the reason it is not.
func Validate(spec string) string {
	var r room
	return r.parse(spec)
}

// Props returns the names of the props and lights of spec, in spec order,
// or nil if spec is invalid.
func Props(spec string) []string {
	var r room
	if r.parse(spec) != "" {
		return nil
	}
	names := make([]string, len(r.pieces))
	for i := range r.pieces {
		names[i] = r.pieces[i].name
	}
	return names
}

// ValidState reports whether spec is valid and places a prop or light named
// prop whose sprite has the given state.
func ValidState(spec, prop, state string) bool {
	var r room
	if r.parse(spec) != "" {
		return false
	}
	i, ok := r.names[prop]
	return ok && r.stateOf(i, state, len(state)) >= 0
}

// States returns the states of a prop or light sprite, the default first,
// or nil if it has none or is not in the vocabulary.
func States(sprite string) []string {
	art, _, states := find(sprite, len(sprite))
	if art < artProps || states == "" || strings.IndexByte(sprite, '.') >= 0 {
		return nil
	}
	return strings.Split(states, ", ")
}

// Sprites returns, sorted, every sprite a prop= or light= clause can place.
func Sprites() []string { return strings.Split(pieceList, ", ") }

// Walls returns the bg= choices; the first is the default.
func Walls() []string { return strings.Split(wallList, ", ") }

// Floors returns the floor= choices; the first is the default.
func Floors() []string { return strings.Split(floorList, ", ") }

// SVG draws a room as a standalone SVG document. spec is the room's scene
// spec (an invalid one draws as the bare default room), state its scene
// state ("name=state;..."; pairs that name no piece or no state of it are
// ignored), exits its exit names, and people the display names of the
// players present, of whom the first MaxPeople are drawn.
func SVG(spec, state string, exits []string, people []string) string {
	var r room
	if r.parse(spec) != "" {
		r.parse("") // an invalid spec draws as the bare default room
	}
	r.apply(state)
	c := &canvas{}
	c.exits(exits)
	c.pieces(&r)
	c.people(people, &r)

	// The document: the definitions the drawing used, the wall and floor,
	// the body, and the labels.
	const (
		head     = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 192 128" width="576" height="384" shape-rendering="crispEdges"><defs>`
		ground   = `</defs><rect width="192" height="16" fill="url(#bg)"/><rect y="16" width="192" height="112" fill="url(#floor)"/>`
		warmGlow = `<radialGradient id="warm"><stop offset="0" stop-color="#f2b84b" stop-opacity=".45"/><stop offset="1" stop-color="#f2b84b" stop-opacity="0"/></radialGradient>`
		coolGlow = `<radialGradient id="cool"><stop offset="0" stop-color="#7fb8d8" stop-opacity=".4"/><stop offset="1" stop-color="#7fb8d8" stop-opacity="0"/></radialGradient>`
	)
	_, wall := artOf(r.wall)
	_, floor := artOf(r.floor)
	s := head + wall + floor
	// Pools of light under lit lamps (warm) and live crystals and portals
	// (cool).
	if c.warm {
		s += warmGlow
	}
	if c.cool {
		s += coolGlow
	}
	s += c.defs + ground + c.body
	if c.pills != "" {
		s += `<path fill="#14101a" fill-opacity=".6" d="` + c.pills + `"/>`
	}
	if c.text != "" {
		s += `<path fill="#d9c9a8" d="` + c.text + `"/>`
	}
	if c.badge != "" {
		s += `<path fill="#f2b84b" d="` + c.badge + `"/>`
	}
	return s + "</svg>"
}

// ---------------------------------------------------------------------------
// Parsing

// A piece is a prop or light the spec places.
type piece struct {
	name, sprite string
	size         int // len(sprite)
	art          int // the art of the sprite's first state (see sprites_gen.gno)
	state        int // the state it is in; 0, the default, if it has none
	cell         int // y*Cols + x
}

// A room is a parsed spec.
type room struct {
	wall, floor int  // art
	bg, fl      bool // set by the spec, rather than defaulted
	pieces      []piece
	count       int               // len(pieces)
	names       map[string]int    // index into pieces, by name
	taken       [Cols * Rows]bool // cells holding a piece
}

// parse makes r the room spec describes. It returns "" if spec is valid,
// otherwise the reason (and r is then whatever the clauses before the bad
// one made it).
//
// The scan spends one comparison on each letter, which is most of a spec,
// and checks nothing else: every byte lands in a token that must match the
// vocabulary exactly, so the lookups in clause reject anything the scan let
// through, and only then is the reason worked out. The separators = : @ and
// the last . are noted, as offsets into the clause.
func (r *room) parse(spec string) string {
	*r = room{wall: wallStone, floor: floorWood, names: map[string]int{}}
	size := len(spec)
	if size > MaxSpec {
		return "longer than 512 bytes"
	}
	if spec == "" {
		return ""
	}
	n, start, eq, colon, at, dot := 1, 0, -1, -1, -1, -1
	for i, c := range spec {
		if c >= 'a' {
			continue
		}
		switch c {
		case ';':
			if why := r.clause(spec[start:i], i-start, eq, colon, at, dot); why != "" {
				return clauseN(n) + why
			}
			if n == MaxClauses {
				return "more than 24 clauses"
			}
			n, start, eq, colon, at, dot = n+1, i+1, -1, -1, -1, -1
		case '=':
			if eq >= 0 {
				return clauseN(n) + `unexpected "="`
			}
			eq = i - start
		case ':':
			if colon >= 0 {
				return clauseN(n) + `unexpected ":"`
			}
			colon = i - start
		case '@':
			if at >= 0 {
				return clauseN(n) + `unexpected "@"`
			}
			at = i - start
		case '.':
			dot = i - start
		}
	}
	if why := r.clause(spec[start:], size-start, eq, colon, at, dot); why != "" {
		return clauseN(n) + why
	}
	return ""
}

// clause applies one clause, s, n bytes long, whose separators are at eq,
// colon, at and dot. A bg= or floor= clause is looked up whole: "bg=brick"
// is in the vocabulary, "bg=lava" is not.
func (r *room) clause(s string, n, eq, colon, at, dot int) string {
	if s == "" {
		return "empty clause"
	}
	if eq < 0 {
		return either(junk(s), "want key=value")
	}
	key, val := s[:eq], s[eq+1:]
	switch key {
	case "bg":
		w, _, _ := find(s, n)
		if w < 0 {
			return either(junk(val), "unknown wall "+quote(val)+" (want "+wallList+")")
		}
		if r.bg {
			return "bg is set twice"
		}
		r.wall, r.bg = w, true
		return ""
	case "floor":
		f, _, _ := find(s, n)
		if f < 0 {
			return either(junk(val), "unknown floor "+quote(val)+" (want "+floorList+")")
		}
		if r.fl {
			return "floor is set twice"
		}
		r.floor, r.fl = f, true
		return ""
	case "prop", "light":
		return r.place(key, s, n, eq, colon, at, dot)
	}
	return either(junk(key), "unknown key "+quote(key)+" (want bg, floor, prop or light)")
}

// place applies a prop= or light= clause: key=[name:]sprite[.state]@x,y.
func (r *room) place(key, s string, n, eq, colon, at, dot int) string {
	if at < 0 || colon > at {
		return either(junk(s), "want "+key+"=[name:]sprite[.state]@x,y")
	}
	from, name := eq+1, ""
	if colon >= 0 {
		name, from = s[eq+1:colon], colon+1
		if !isName(name) {
			return either(junk(name), "bad name "+quote(name)+" (want a letter, then up to 11 letters or digits)")
		}
	}
	tok := s[from:at]
	art, state, _ := find(tok, at-from)
	if art < 0 {
		return unknown(tok)
	}
	sprite, size := tok, at-from // the name of the sprite, without the state
	if dot > from && dot < at {
		sprite, size = s[from:dot], dot-from
	}
	if light := key == "light"; light != (art >= artLights) {
		if light {
			return sprite + " is not a light (write prop=" + sprite + "@x,y)"
		}
		return sprite + " is a light (write light=" + sprite + "@x,y)"
	}
	// The cell is x,y with x in 0..11 and y in 0..7, written without
	// leading zeros: "3,4", "11,7". (A byte below '0' wraps round, so one
	// comparison checks a digit; && costs more than nested ifs.)
	pos := s[at+1:]
	cell := -1
	if n -= at + 1; n == 3 {
		if x, y := s[at+1]-'0', s[at+3]-'0'; x <= 9 {
			if y <= 7 {
				if s[at+2] == ',' {
					cell = int(y)*Cols + int(x)
				}
			}
		}
	} else if n == 4 {
		if x, y := s[at+2]-'0', s[at+4]-'0'; x <= 1 {
			if y <= 7 {
				if s[at+1] == '1' {
					if s[at+3] == ',' {
						cell = int(y)*Cols + 10 + int(x)
					}
				}
			}
		}
	}
	if cell < 0 {
		return either(junk(pos), "cell "+quote(pos)+" is off the 12x8 grid")
	}
	if exitCells[cell] == 'x' {
		return "cell " + pos + " is kept for exits"
	}
	if r.taken[cell] {
		return "cell " + pos + " is already taken"
	}
	if name == "" {
		name = sprite
	}
	if _, dup := r.names[name]; dup {
		return "name " + quote(name) + " is already used (tell them apart with " + key + "=name:" + sprite + "@x,y)"
	}
	r.taken[cell] = true
	r.names[name] = r.count
	r.pieces = append(r.pieces, piece{name: name, sprite: sprite, size: size, art: art, state: state, cell: cell})
	r.count++
	return ""
}

// stateOf returns the index of state, n bytes long, among the states of
// piece i's sprite, or -1 if its sprite has no such state.
func (r *room) stateOf(i int, state string, n int) int {
	p := &r.pieces[i]
	art, st, _ := find(p.sprite+"."+state, p.size+1+n)
	if art < 0 {
		return -1
	}
	return st
}

// unknown says why tok, the sprite[.state] of a clause, names nothing.
func unknown(tok string) string {
	if why := junk(tok); why != "" {
		return why
	}
	what, state := tok, ""
	if i := strings.IndexByte(tok, '.'); i >= 0 {
		what, state = tok[:i], tok[i+1:]
	}
	art, _, states := find(what, len(what))
	if art < 0 {
		return "unknown sprite " + quote(what)
	}
	if states == "" {
		return what + " has no states"
	}
	return what + " has no state " + quote(state) + " (want " + states + ")"
}

// isName reports whether s is a letter followed by up to 11 letters or digits.
func isName(s string) bool {
	if s == "" || len(s) > MaxName || s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for _, c := range s {
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}

// junk returns why tok holds a character no spec may hold, or "".
func junk(tok string) string {
	for _, c := range tok {
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '=' || c == ':' || c == '.' || c == '@' || c == ',' {
			continue
		}
		if c == ' ' {
			return "spaces are not allowed"
		}
		if c > ' ' && c < 0x7f {
			return "unexpected " + quote(string(c))
		}
		return "unexpected character"
	}
	return ""
}

// apply overrides the state of each piece named in state, a "name=state;..."
// list of at most MaxPairs pairs. Pairs that name no piece, or a state its
// sprite lacks, are ignored: the world validates every change it stores.
func (r *room) apply(state string) {
	start, eq, pairs := 0, -1, 0
	for i, c := range state {
		if c >= 'a' {
			continue
		}
		switch c {
		case '=':
			if eq < 0 {
				eq = i
			}
		case ';':
			r.set(state, start, eq, i)
			if pairs++; pairs == MaxPairs {
				return
			}
			start, eq = i+1, -1
		}
	}
	r.set(state, start, eq, len(state))
}

// set applies the pair state[start:end], whose '=' is at eq (or -1).
func (r *room) set(state string, start, eq, end int) {
	if eq < 0 {
		return
	}
	i, ok := r.names[state[start:eq]]
	if !ok {
		return
	}
	if st := r.stateOf(i, state[eq+1:end], end-eq-1); st >= 0 {
		r.pieces[i].state = st
	}
}

// ---------------------------------------------------------------------------
// Drawing

// A canvas collects a drawing. Art is defined once, in <defs>, in the order
// it is first used; body holds the <use>s; the labels are paths drawn last,
// so that they sit on top of everything.
type canvas struct {
	used       [numArt]bool
	ids        [numArt]string // the element ids of the art used
	defs       string         // the definitions of the art used
	body       string
	warm, cool bool
	pills      string            // label backgrounds
	text       string            // label lettering
	badge      string            // the "+N" lettering
	near       [Cols * Rows]bool // cells whose label would hit another
}

// use draws art a in cell. attrs are extra attributes; a non-empty title
// (already escaped) names the element for screen readers and hover.
func (c *canvas) use(a, cell int, attrs, title string) {
	if !c.used[a] {
		c.used[a] = true
		id, def := artOf(a)
		c.ids[a] = id
		c.defs += def
	}
	at := `<use href="#` + c.ids[a] + `" x="` + num(cell%Cols*Tile) + `" y="` + num(cell/Cols*Tile) + `"` + attrs
	if title == "" {
		c.body += at + `/>`
		return
	}
	c.body += at + `><title>` + title + `</title></use>`
}

// exits draws the exits. A compass exit has its own place: north a doorway
// in the back wall, south, east and west openings at the edges, up a ladder
// and down a trapdoor. Every other exit is an arch labelled with its name,
// on the first free slot of: the back-wall arches at x = 1, 3, 8 and 10;
// then the cells of the compass exits the room lacks: west, east, up, down,
// south (two arches) and north (two). Every slot is an exit cell, which no
// prop may take, so an arch never lands on a piece. With more named exits
// than free slots, the last slot is a gold "+N more" arch instead, its title
// naming the N exits not drawn. Repeated names are drawn once.
//
// Labels in one row are lettered within bands cut at the midpoints between
// the arches drawn in that row, so two long names side by side never run
// together; a label too long for its band is cut short (the title keeps the
// whole name). The cells beside an arch on the floor are marked near, so
// that people stand clear of its label.
func (c *canvas) exits(exits []string) {
	// The slots, in the order they fill, and for each the compass exit
	// (north, south, east, west, up, down) whose place it takes, or -1.
	// (len is a native call, dearer than a constant.)
	const nslots = 12
	slots := [nslots]int{1, 3, 8, 10, 4 * Cols, 4*Cols + 11, 1*Cols + 1, 6*Cols + 10, 7*Cols + 5, 7*Cols + 6, 5, 6}
	needs := [nslots]int{-1, -1, -1, -1, 3, 2, 4, 5, 1, 1, 0, 0}
	var done [6]bool // north, south, east, west, up, down
	var named [nslots]string
	k := 0     // named exits kept
	extra := 0 // and named exits beyond them
	for _, e := range exits {
		at := -1
		switch e {
		case "north":
			at = 0
		case "south":
			at = 1
		case "east":
			at = 2
		case "west":
			at = 3
		case "up":
			at = 4
		case "down":
			at = 5
		case "":
			continue
		}
		if at >= 0 {
			if !done[at] {
				done[at] = true
				switch at {
				case 0:
					c.use(artDoorway, 5, "", "")
				case 1:
					c.use(artExitSouth, 7*Cols+5, "", "")
				case 2:
					c.use(artExitEast, 4*Cols+11, "", "")
				case 3:
					c.use(artExitWest, 4*Cols, "", "")
				case 4:
					c.use(artLadder, 1*Cols+1, "", "")
				default:
					c.use(artTrapdoor, 6*Cols+10, "", "")
				}
			}
			continue
		}
		dup := false
		for j := 0; j < k; j++ {
			if named[j] == e {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		if k == nslots {
			extra++
			continue
		}
		named[k] = e
		k++
	}
	// The free slots, and what goes on them.
	var free [nslots]int
	f := 0
	for i := 0; i < nslots; i++ {
		if needs[i] < 0 || !done[needs[i]] {
			free[f] = slots[i]
			f++
		}
	}
	shown := k
	if k+extra > f {
		shown = f - 1
	}
	var arch [Cols * Rows]bool
	for i := 0; i < shown; i++ {
		arch[free[i]] = true
	}
	if shown < k+extra {
		arch[free[shown]] = true
	}
	for i := 0; i <= shown && i < k+extra; i++ {
		cell := free[i]
		x, row := cell%Cols, cell-cell%Cols // row: the row's first cell
		// The band: between the midpoints with the nearest arches drawn to
		// the left and right in this row, less two pixels either side, so
		// that two names never read as one.
		lo, hi := 1, Cols*Tile-1
		for j := x - 1; j >= 0; j-- {
			if arch[row+j] {
				lo = (x+j)*Tile/2 + Tile/2 + 2
				break
			}
		}
		for j := x + 1; j < Cols; j++ {
			if arch[row+j] {
				hi = (x+j)*Tile/2 + Tile/2 - 2
				break
			}
		}
		if row > 0 {
			// An arch on the floor: keep people from its sides.
			if x > 0 {
				c.near[cell-1] = true
			}
			if x < Cols-1 {
				c.near[cell+1] = true
			}
		}
		top := row/Cols*Tile + 2
		if i < shown {
			c.use(artArch, cell, "", esc(named[i], 16))
			c.label(named[i], x*Tile+8, top, lo, hi, false)
			continue
		}
		// The rest, behind one arch.
		more := k + extra - shown
		title := num(more) + " more exits: "
		for j := shown; j < k; j++ {
			if j > shown {
				title += ", "
			}
			title += esc(named[j], 16)
		}
		c.use(artArch, cell, "", title)
		c.label("+"+num(more)+" more", x*Tile+8, top, lo, hi, true)
	}
}

// pieces draws the props and lights in spec order, over pools of light
// under every lit lamp and live portal or crystal. Sprites stay inside
// their own cells, so the order never hides anything.
func (c *canvas) pieces(r *room) {
	// glowDur staggers the breathing of the pools so that two lamps never
	// pulse together.
	glowDur := [...]string{"2.3s", "2.9s", "3.4s", "2.6s"}
	for i := range r.pieces {
		p := &r.pieces[i]
		x, y := p.cell%Cols*Tile, p.cell/Cols*Tile
		// A lamp's flame sits high in its tile; a crystal or portal glows
		// from the middle.
		var pool string
		switch glow[p.art+p.state] {
		case 'w':
			c.warm = true
			pool = `" cy="` + num(y+6) + `" r="22" fill="url(#warm)`
		case 'c':
			c.cool = true
			pool = `" cy="` + num(y+8) + `" r="18" fill="url(#cool)`
		default:
			continue
		}
		c.body += `<circle cx="` + num(x+8) + pool + `"><animate attributeName="opacity" values="1;.7;1" dur="` +
			glowDur[(x+y)/Tile%4] + `" repeatCount="indefinite"/></circle>`
	}
	for i := range r.pieces {
		c.use(r.pieces[i].art+r.pieces[i].state, r.pieces[i].cell, "", "")
	}
}

// people draws an avatar for each of the first MaxPeople names, and a "+N"
// badge for the rest.
//
// Who stands where depends only on who is drawn. Each name has a home, floor
// cell Cols + fnv1a32(name) % 84, and a tint, tints[(fnv1a32(name) >> 16) %
// 12], and nothing else; the people are placed in the order of their hashes
// (then of the list), so the order they are listed in changes nothing. Two
// people can share a tint: the name labels tell them apart.
//
// A name label is wider than a cell and sits over the bottom of the cell
// above, so players drawn side by side would have their names run together,
// one drawn under another would hide that one's feet, and one drawn under a
// prop would hide the prop's base. So someone stands at home only if it is
// free, clear of everyone placed before (and of the sides of a floor arch),
// and under neither a piece nor an exit; if not, at the first such cell
// around home, nearest first, out to two cells; failing that, the first such
// cell after home across the floor. A room too crowded for that gets the
// first cell found clear of everyone, then the first free cell, and with no
// free cell at all, home.
func (c *canvas) people(people []string, r *room) {
	// tints are the avatar colours: bright, so a player stands out from the
	// avatar's dark hood and outline on every floor.
	tints := [12]string{"#e0603a", "#5f9a4e", "#f2b84b", "#b07ad8", "#7fb8d8", "#e88aa8", "#d9c9a8", "#4fc0a8",
		"#a6d64e", "#4f86e0", "#d45fb4", "#f2efe6"}
	// around lists the cells within two of home, nearest first, then same
	// row first, then the row behind, then left to right: x and y as letters,
	// 'c' meaning 0.
	const around = "ccbcdccbcdbbdbbdddaceccaceabebadedbadabedeaaeaaeee"
	const floor = (Rows - 1) * Cols
	all := len(people)
	n := all
	if n > MaxPeople {
		// The "+N" badge takes the bottom-right cell.
		r.taken[Cols*Rows-1] = true
		n = MaxPeople
	}
	// Nobody stands on an exit cell: count them as taken from here on.
	for _, e := range [...]int{1, 3, 5, 6, 8, 10, Cols + 1, 4 * Cols, 4*Cols + 11, 6*Cols + 10, 7*Cols + 5, 7*Cols + 6} {
		r.taken[e] = true
	}
	// The people drawn, by hash.
	var hs [MaxPeople]uint32
	var order [MaxPeople]int
	for i := 0; i < n; i++ {
		h := fnv1a32(people[i])
		j := i
		for ; j > 0 && hs[j-1] > h; j-- {
			hs[j], order[j] = hs[j-1], order[j-1]
		}
		hs[j], order[j] = h, i
	}
	for i := 0; i < n; i++ {
		h := hs[i]
		home := Cols + int(h%floor)
		hx, hy := home%Cols, home/Cols
		at, best, fit := -1, -1, 0
		// The 25 cells around home, then the whole floor from home on. (The
		// tests below are one comparison each: && and || cost more.)
		for k := 0; k < 25+floor; k++ {
			cell := 0
			if k < 25 {
				x := hx + int(around[2*k]) - 'c'
				if x < 0 {
					continue
				}
				if x >= Cols {
					continue
				}
				y := hy + int(around[2*k+1]) - 'c'
				if y < 1 {
					continue
				}
				if y >= Rows {
					continue
				}
				cell = y*Cols + x
			} else {
				cell = Cols + (home-Cols+k-25)%floor
			}
			if r.taken[cell] {
				continue
			}
			if !c.near[cell] {
				if !r.taken[cell-Cols] {
					at = cell
					break
				}
				if fit < 2 {
					best, fit = cell, 2
				}
			}
			if fit < 1 {
				best, fit = cell, 1
			}
		}
		if at < 0 {
			at = best
		}
		if at < 0 {
			at = home
		}
		r.taken[at] = true
		// Mark the eight cells around this one, minding the side walls and
		// the bottom row (at is never in the top one).
		lo, hi := at-1, at+1
		if at%Cols == 0 {
			lo = at
		}
		if at%Cols == Cols-1 {
			hi = at
		}
		for j := lo; j <= hi; j++ {
			c.near[j-Cols] = true
			c.near[j] = true
			if j < (Rows-1)*Cols {
				c.near[j+Cols] = true
			}
		}
		name := people[order[i]]
		c.use(artAvatar, at, ` color="`+tints[(h>>16)%12]+`"`, esc(name, 16))
		c.label(name, at%Cols*Tile+8, at/Cols*Tile-6, 1, Cols*Tile-1, false)
	}
	if all > MaxPeople {
		c.label("+"+num(all-MaxPeople), 184, 120, 1, Cols*Tile-1, true)
	}
}

// label letters s in the pixel font, as many characters as fit the columns
// [lo, hi) up to 8, centred on cx with its top at y, on a dark pill one
// pixel larger all round. The pill stays within [lo, hi) and a pixel inside
// the canvas, so that a label at the edge still shows its whole outline
// rather than reading as cut off. gold letters the "+N" badges.
func (c *canvas) label(s string, cx, y, lo, hi int, gold bool) {
	max := (hi - lo - 1) / 4
	if max > 8 {
		max = 8
	}
	d, n := lettering(s, max)
	if n == 0 {
		return
	}
	w := 4*n - 1
	x := cx - w/2
	if x > hi-1-w {
		x = hi - 1 - w
	}
	if x < lo+1 {
		x = lo + 1
	}
	if y > Rows*Tile-7 {
		y = Rows*Tile - 7
	}
	if y < 2 {
		y = 2
	}
	pill := num(w + 2)
	c.pills += "M" + num(x-1) + " " + num(y-1) + "h" + pill + "v7h-" + pill
	if gold {
		c.badge += "M" + num(x) + " " + num(y) + d
		return
	}
	c.text += "M" + num(x) + " " + num(y) + d
}

// ---------------------------------------------------------------------------
// Text

// lettering returns path data that letters the first max characters of s in
// the label font, starting at the current point, and how many it lettered.
// Capitals are drawn as small letters and characters without a glyph as "?".
func lettering(s string, max int) (string, int) {
	d, n := "", 0
	for _, r := range s {
		if r < 'a' || r > 'z' {
			if (r < ' ' || r > '~') && dropped(r) {
				continue
			}
			if r >= 'A' && r <= 'Z' {
				r += 'a' - 'A'
			}
		}
		if n == max {
			break
		}
		d += glyph(r)
		n++
	}
	return d, n
}

// esc returns the first max characters of s as XML character data: & < > "
// and ' become references, and characters XML forbids or that could spoof
// the text around them are dropped.
func esc(s string, max int) string {
	// Most names are short and plain (letters, digits, ? @ [ \ ] ^ _ `
	// { | } ~), and pass as they are.
	if len(s) <= max {
		plain := true
		for _, r := range s {
			if r >= '?' {
				if r <= '~' {
					continue
				}
			} else if r >= '0' {
				if r <= '9' {
					continue
				}
			}
			plain = false
			break
		}
		if plain {
			return s
		}
	}
	out, n := "", 0
	for _, r := range s {
		if (r < ' ' || r > '~') && dropped(r) {
			continue
		}
		if n == max {
			return out
		}
		n++
		switch r {
		case '&':
			out += "&amp;"
		case '<':
			out += "&lt;"
		case '>':
			out += "&gt;"
		case '"':
			out += "&quot;"
		case '\'':
			out += "&#39;"
		default:
			out += string(r)
		}
	}
	return out
}

// dropped reports whether r must not reach the SVG: control characters
// (XML forbids them, and one would stop the whole image from loading),
// invalid UTF-8 (decoded as U+FFFD) and lone surrogates (which only the
// TypeScript port can meet), noncharacters, the line and paragraph
// separators (which kit.Clean keeps), and the invisible format characters
// that reorder or hide text.
func dropped(r rune) bool {
	return r < ' ' || r >= 0x7f && r <= 0x9f || r == 0xfffd || r&0xfffe == 0xfffe ||
		r >= 0xfdd0 && r <= 0xfdef || r == 0x061c || r == 0xfeff || r >= 0xd800 && r <= 0xdfff ||
		r >= 0x200b && r <= 0x200f || r >= 0x2028 && r <= 0x202e || r >= 0x2060 && r <= 0x2069
}

// quote wraps s in double quotes for an error message, cut to 24 bytes.
// Messages only quote tokens that junk has passed, which are ASCII.
func quote(s string) string {
	if len(s) > 24 {
		s = s[:24] + "..."
	}
	return `"` + s + `"`
}

func clauseN(n int) string { return "clause " + num(n) + ": " }

func either(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// ---------------------------------------------------------------------------
// Numbers and slices

// fnv1a32 is the 32-bit FNV-1a hash of s's bytes.
func fnv1a32(s string) uint32 {
	h := uint32(2166136261)
	for _, c := range []byte(s) {
		h = (h ^ uint32(c)) * 16777619
	}
	return h
}

// num formats v in decimal, two digits at a time. (strconv.Itoa is
// interpreted too, and takes several times the gas.)
func num(v int) string {
	const pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839" +
		"40414243444546474849505152535455565758596061626364656667686970717273747576777879" +
		"8081828384858687888990919293949596979899"
	if v < 100 {
		if v >= 10 {
			return pairs[2*v : 2*v+2]
		}
		if v >= 0 {
			return pairs[2*v+1 : 2*v+2]
		}
		return "-" + num(-v)
	}
	if v < 1000 {
		h, d := 2*(v/100), 2*(v%100)
		return pairs[h+1:h+2] + pairs[d:d+2]
	}
	d := 2 * (v % 100)
	return num(v/100) + pairs[d:d+2]
}
