package undercroft

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Read API. Every function returns JSON, changes nothing, and can be called
// for free with a vm/qeval query, e.g.
//
//	gnokey query vm/qeval -data 'gno.land/r/<ns>/undercroft.MapJSON()'

// Warden is the address allowed to seal rooms.
func Warden() address { return warden }

// WorldJSON returns counts, limits and the current height.
func WorldJSON() string {
	o := &obj{}
	o.num("rooms", len(rooms)).num("players", players.Size()).num("items", items.Size()).
		num("radius", 12).num("maxWalk", MaxWalk).num("maxRoomsPerOwner", MaxRoomsPerOwner).
		num("digCooldown", DigCooldown).num64("height", runtime.ChainHeight()).
		str("warden", warden.String()).str("path", selfPath).num("events", recentN)
	return o.String()
}

// MapJSON returns every room as the survey needs it.
func MapJSON() string {
	var out []string
	for _, r := range rooms {
		out = append(out, roomJSON(r))
	}
	return arr(out)
}

// RoomJSON returns one room with its items and verbs.
func RoomJSON(id int) string {
	r := mustRoom(id)
	var its []string
	for _, iid := range r.items {
		its = append(its, itemJSON(items.Get(iid).(*itemRec)))
	}
	var vbs []string
	if !r.sealed {
		for _, v := range hintsOf(r) {
			vbs = append(vbs, quote(v))
		}
	}
	_, actor := r.impl.(Actor)
	_, gate := r.impl.(Gate)
	return strings.TrimSuffix(roomJSON(r), "}") + `,"items":` + arr(its) + `,"verbs":` + arr(vbs) +
		`,"acts":` + strconv.FormatBool(actor) + `,"gated":` + strconv.FormatBool(gate) +
		`,"sealReason":` + quote(r.sealWhy) + "}"
}

// Preview returns what a passer-by would read in room id right now, as
// markdown written by the room's author (treat it as untrusted). Sealed
// rooms return "".
func Preview(id int) string {
	r := mustRoom(id)
	if r.sealed {
		return ""
	}
	return ghostLook(r)
}

// PlayerJSON returns an explorer's state, or null if they never came down.
func PlayerJSON(addr string) string {
	p := getPlayer(address(addr))
	if p == nil {
		return "null"
	}
	var inv []string
	for _, st := range p.inv {
		o := &obj{}
		o.str("id", st.id).num("n", st.n)
		if it := items.Get(st.id); it != nil {
			o.str("name", it.(*itemRec).name).str("glyph", it.(*itemRec).glyph).num("room", it.(*itemRec).room)
		}
		inv = append(inv, o.String())
	}
	var seen []string
	for id, n := range p.seen {
		if n > 0 {
			seen = append(seen, "["+strconv.Itoa(id)+","+strconv.Itoa(n)+"]")
		}
	}
	var log []string
	for _, l := range p.notes() {
		log = append(log, quote(l))
	}
	o := &obj{}
	o.str("address", addr).str("handle", p.handle).num("at", p.at).num("steps", p.steps).
		num64("joined", p.joined).raw("inventory", arr(inv)).raw("seen", arr(seen)).
		raw("journal", arr(log)).str("scene", p.scene)
	return o.String()
}

// RecentJSON returns the latest world events, newest first.
func RecentJSON() string {
	var out []string
	for _, e := range recentEvents(recentLen) {
		o := &obj{}
		o.num64("height", e.height).str("text", e.text)
		out = append(out, o.String())
	}
	return arr(out)
}

// LedgerJSON returns the top explorers and rooms.
func LedgerJSON() string {
	var ex []string
	for _, p := range topExplorers(10) {
		o := &obj{}
		o.str("address", p.addr.String()).str("handle", p.handle).num("explored", p.explored()).num("steps", p.steps)
		ex = append(ex, o.String())
	}
	var rs []string
	for _, r := range topRooms(10) {
		o := &obj{}
		o.num("id", r.id).str("name", r.name).str("owner", handleOf(r.owner)).num("visitors", r.visitors)
		rs = append(rs, o.String())
	}
	return `{"explorers":` + arr(ex) + `,"rooms":` + arr(rs) + "}"
}

func roomJSON(r *roomRec) string {
	o := &obj{}
	o.num("id", r.id).num("x", r.pos.X).num("y", r.pos.Y).str("kind", r.kindName()).
		str("name", r.name).str("blurb", r.blurb).str("path", r.path).
		str("owner", r.owner.String()).str("ownerHandle", handleOf(r.owner)).
		num("visits", r.visits).num("visitors", r.visitors).num64("height", r.height)
	return o.String()
}

func itemJSON(it *itemRec) string {
	o := &obj{}
	o.str("id", it.id).str("name", it.name).str("glyph", it.glyph).str("about", it.about).
		num("room", it.room).num("minted", it.minted)
	return o.String()
}

// ---- a very small JSON writer ----

type obj struct{ parts []string }

func (o *obj) str(k, v string) *obj { o.parts = append(o.parts, quote(k)+":"+quote(v)); return o }
func (o *obj) num(k string, v int) *obj {
	o.parts = append(o.parts, quote(k)+":"+strconv.Itoa(v))
	return o
}
func (o *obj) num64(k string, v int64) *obj {
	o.parts = append(o.parts, quote(k)+":"+strconv.FormatInt(v, 10))
	return o
}
func (o *obj) raw(k, v string) *obj { o.parts = append(o.parts, quote(k)+":"+v); return o }
func (o *obj) String() string      { return "{" + strings.Join(o.parts, ",") + "}" }

func arr(items []string) string { return "[" + strings.Join(items, ",") + "]" }

func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, c := range s {
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c < 0x20 || c == 0x2028 || c == 0x2029:
			h := strconv.FormatInt(int64(c), 16)
			for len(h) < 4 {
				h = "0" + h
			}
			b.WriteString(`\u` + h)
		default:
			b.WriteRune(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
