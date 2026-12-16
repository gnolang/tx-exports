package world

import (
	"chain/markdown"
	"chain/runtime"
	"strconv"
	"unicode/utf8"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/scene/v1"
)

// Reads (§9.5). These are plain functions, free to query with vm/qeval.
// They return JSON or SVG text, or a plain value (RoomOwner and the typed
// reads below), never the world's own pointers or slices.

// maxListed bounds the players a read lists by name in one room.
const maxListed = 32

// RoomJSON describes a room, by path or slug, completely enough for a
// client to draw it: "null" if there is no such room. here lists the most
// recently active players (at most 32; hereCount counts them all); offer is
// the account a transfer has been offered to, or "". An unlisted room is
// reported as it is (listed false), for whoever governs listing: clients
// must not show its text (Render does not).
func RoomJSON(ref string) string {
	r := findRoom(ref)
	if r == nil {
		return "null"
	}
	h := runtime.ChainHeight()
	exits := make([]string, len(r.exits))
	for i, e := range r.exits {
		exits[i] = obj("dir", jstr(e), "to", jstr(r.to[i].path), "slug", jstr(r.to[i].slug))
	}
	labels, others, more := r.present(h, "", maxListed)
	here := make([]string, len(labels))
	for i, l := range labels {
		here[i] = obj("name", jstr(wd.nameOf(l)), "agent", jbool(l != wd.nameOf(l)))
	}
	// The log, oldest first: {h, name, kind, text, agent}, kind "say",
	// "emote", "solved" or "echo". An echo is the room's words
	// (kit.Reply.Echo): its name is "" and agent false, and by names the
	// player whose command made the room say it, so that a client can
	// leave out a player's own echoes, as the world does.
	log := make([]string, len(r.log))
	for i := range log {
		e := r.log[(r.logs-len(log)+i)%LogSize]
		end := 11 + int(e[10])
		h, name, text := jint(int64(heightOf(e))), jstr(e[11:end]), jstr(e[end:])
		kind := "say"
		switch e[8] {
		case logEmote:
			kind = "emote"
		case logSolved:
			kind = "solved"
		case logEcho:
			log[i] = obj("h", h, "name", `""`, "kind", `"echo"`, "text", text, "agent", "false", "by", name)
			continue
		}
		log[i] = obj("h", h, "name", name, "kind", jstr(kind), "text", text, "agent", jbool(e[9] == 1))
	}
	floor := make([]string, len(r.floor))
	for i, it := range r.floor {
		floor[i] = obj("serial", jint(int64(it.serial)), "kind", jstr(it.kind), "name", jstr(it.name), "note", jstr(it.note), "issuer", jstr(it.issuer))
	}
	return obj(
		"path", jstr(r.path),
		"slug", jstr(r.slug),
		"title", jstr(r.title),
		"blurb", jstr(r.blurb),
		"owner", jstr(r.owner.String()),
		"offer", jstr(r.heir.String()),
		"scene", jstr(r.scene),
		"state", jstr(wd.join(r.state, ";")),
		"verbs", jstrs(r.verbs),
		"exits", arr(exits),
		"x", jint(int64(r.x)),
		"y", jint(int64(r.y)),
		"placed", jbool(r.placed),
		"listed", jbool(r.listed),
		"open", jbool(r.open),
		"here", arr(here),
		"hereCount", jint(int64(len(labels)+others)),
		"hereMore", jbool(more),
		"floor", arr(floor),
		"log", arr(log),
		"visits", jint(r.visits),
		"uniques", jint(r.uniques),
		"solves", jint(r.solves),
		"tips", jint(r.tips),
		"firstSolvers", jstrs(r.firstSolvers),
		"flags", jint(int64(len(r.flaggers))),
		"registered", jint(r.registered),
		"jar", jstr(jar(r).String()),
		"handler", jbool(r.handle != nil),
		"describe", jbool(r.describe != nil),
	)
}

// RoomsPage is how many rooms a page of RoomsJSON lists.
const RoomsPage = 100

// RoomsJSON is one page of the directory of rooms, RoomsPage at most, in
// path order: page 1 is the first (a page below 1 reads as 1, and a page
// past the end is []). WorldJSON's rooms is the total. Pages keep every
// read within the query gas limit however many rooms there are: a room
// costs some 370k gas to list, so the whole directory of a world of a few
// thousand rooms could not be read at once.
func RoomsJSON(page int) string {
	if page < 1 {
		page = 1
	}
	h := runtime.ChainHeight()
	var out []string
	if page <= rooms.Size()/RoomsPage+1 {
		rooms.IterateByOffset((page-1)*RoomsPage, RoomsPage, func(_ string, v any) bool {
			r := v.(*room)
			_, active, _ := r.present(h, "", 0)
			out = append(out, obj(
				"slug", jstr(r.slug),
				"path", jstr(r.path),
				"title", jstr(r.title),
				"owner", jstr(r.owner.String()),
				"x", jint(int64(r.x)),
				"y", jint(int64(r.y)),
				"placed", jbool(r.placed),
				"count", jint(int64(active)),
				"listed", jbool(r.listed),
				"visits", jint(r.visits),
				"solves", jint(r.solves),
			))
			return false
		})
	}
	return arr(out)
}

// PlayerJSON describes a player, by address or name: "null" if unknown.
// trail is the rooms of the player's journey, oldest first (at most
// MaxTrail steps), and lifts the indices in trail of the rooms the player
// was carried to rather than walked to (home): no line leads there.
// progress is the player's record of every room they have been in, in the
// order they first came: [{"room":path,"visits":n,"solved":bool,
// "flags":["key=value",...]}], the flags being what the room keeps for them
// (kit.Ctx.Flags). It is what a successor world (SetSuccessor) needs to
// carry the player on without handing out the same rewards again.
func PlayerJSON(who string) string {
	p := playerNamed(who)
	if p == nil {
		p = wd.playerOf(address(who))
	}
	if p == nil {
		return "null"
	}
	inv := make([]string, len(p.inv))
	for i, it := range p.inv {
		inv[i] = obj("serial", jint(int64(it.serial)), "kind", jstr(it.kind), "name", jstr(it.name),
			"issuer", jstr(it.issuer), "note", jstr(it.note))
	}
	path, slug := "", ""
	if r := p.at; r != nil {
		path, slug = r.path, r.slug
	}
	// The trail as the rooms walked through; the empty steps the world
	// keeps where the player was carried (home, or out of a room that
	// closed) are lifts instead: the indices in trail of the rooms reached
	// that way, so that a client drawing the journey lifts its pen there.
	var trail, lifts []string
	for _, slug := range p.trail {
		if slug == "" {
			if len(trail) > 0 {
				lifts = append(lifts, jint(int64(len(trail))))
			}
			continue
		}
		trail = append(trail, slug)
	}
	prog := make([]string, len(p.prog))
	for i, e := range p.prog {
		prog[i] = obj("room", jstr(e[:len(e)-progTail]), "visits", jint(int64(p.visitsAt(i))),
			"solved", jbool(p.marksAt(i)&markSolved != 0), "flags", jstrs(p.flagsAt(i)))
	}
	res := "null"
	if p.resident != nil {
		res = obj("kind", jstr(p.resident.kind), "model", jstr(p.resident.model),
			"operator", jstr(p.resident.operator), "session", jstr(p.resident.session.String()),
			"declared", jint(p.resident.declared))
	}
	return obj(
		"name", jstr(p.name),
		"address", jstr(p.addr.String()),
		"room", jstr(path),
		"slug", jstr(slug),
		"inventory", arr(inv),
		"solves", jint(int64(p.solves)),
		"trail", jstrs(trail),
		"lifts", arr(lifts),
		"resident", res,
		"joined", jint(p.joined),
		"last", jint(p.last),
		"commands", jint(p.commands),
		"progress", arr(prog),
	)
}

// FlagsJSON lists a room's last FlagRing reports, oldest first:
// [{"h":12,"name":"alice","reason":"..."}, ...]; "null" if there is no
// such room. RoomJSON's flags is how many there have been in all.
func FlagsJSON(ref string) string {
	r := findRoom(ref)
	if r == nil {
		return "null"
	}
	n := len(r.flagLog)
	out := make([]string, n)
	for i := 0; i < n; i++ {
		e := r.flagLog[(len(r.flaggers)-n+i)%FlagRing]
		end := 9 + int(e[8])
		out[i] = obj("h", jint(heightOf(e)), "name", jstr(e[9:end]), "reason", jstr(e[end:]))
	}
	return arr(out)
}

// WorldJSON is the world at a glance.
func WorldJSON() string {
	return obj(
		"version", jstr(kit.Version),
		"path", jstr(self),
		"admin", jstr(admin.String()),
		"spawn", jstr(spawn),
		"policy", jstr(policy),
		"successor", jstr(successor),
		"offeredPolicy", jstr(offeredPolicy),
		"offeredSuccessor", jstr(offeredSuccessor),
		"rooms", jint(int64(rooms.Size())),
		"players", jint(int64(nplayer)),
		"items", jint(counts.alive),
		"height", jint(runtime.ChainHeight()),
	)
}

// SceneSVG draws a room as ghosts see it: its scene, scene state, exits and
// the players active in it. "" if there is no such room.
func SceneSVG(ref string) string {
	r := findRoom(ref)
	if r == nil {
		return ""
	}
	labels, _, _ := r.present(runtime.ChainHeight(), "", maxListed)
	people := make([]string, len(labels))
	for i, l := range labels {
		people[i] = wd.nameOf(l)
	}
	return scene.SVG(r.scene, wd.join(r.state, ";"), wd.cloneS(r.exits), people)
}

// MapSVG draws the map around the spawn: the rooms within 5 cells
// of its cell, at most 121. The map is looked up cell
// by cell, so its cost does not grow with the world. mapsvg escapes its own
// text, so titles and slugs go in raw.
func MapSVG() string { return mapSVG(nil) }

// RoomOwner returns the owner of a room, by path or slug, or "" if there is
// no such room.
func RoomOwner(ref string) address {
	if r := findRoom(ref); r != nil {
		return r.owner
	}
	return ""
}

// Typed reads, for other realms: a bool, a string or an int, with no JSON
// to parse. They store nothing and run no room code. They answer about any
// account, so the account is an argument: a realm that gates on them passes
// its own caller. An account that has left (Leave) is a stranger again.
// Each is one more function in the package block, which every transaction
// reads: these four cost every command some 20k gas (docs/world-reads.md).

// Solved reports whether the account addr has solved the room, by path or
// by slug (as RoomJSON): false for an account that has not joined, a room
// it has not solved, or no such room. A path is exact; a slug is whichever
// room took it first.
func Solved(addr address, room string) bool {
	p := wd.playerOf(addr)
	if p == nil {
		return false
	}
	// The player's own record first, by path: a slug's lookup loads the
	// slugs tree (some 1.8M gas on chain), so only what could be a slug is
	// looked up there, and a path the player has not solved costs no more
	// than one it has.
	i := p.progIndex(room)
	if i < 0 && len(room) <= MaxSlug {
		if path, ok := slugs.Get(room).(string); ok {
			i = p.progIndex(path)
		}
	}
	return i >= 0 && p.marksAt(i)&markSolved != 0
}

// Holds reports whether the account addr holds an item of kind minted by
// the realm at the path issuer: the world stamps each item with the path
// of the room that minted it, which a look-alike from another realm cannot
// copy. An empty kind matches any kind from issuer, and an empty issuer
// matches nothing. Items can be given, so this is what the account holds
// now, not what it earned; Solved is what it did.
func Holds(addr address, issuer, kind string) bool {
	if issuer == "" {
		return false
	}
	if p := wd.playerOf(addr); p != nil {
		for _, it := range p.inv {
			if it.issuer == issuer && (kind == "" || it.kind == kind) {
				return true
			}
		}
	}
	return false
}

// NameOf returns the name the account addr plays under, or "" if it has
// not joined.
func NameOf(addr address) string {
	if p := wd.playerOf(addr); p != nil {
		return p.name
	}
	return ""
}

// SolvesOf returns how many rooms the account addr has solved, 0 if it has
// not joined.
func SolvesOf(addr address) int {
	if p := wd.playerOf(addr); p != nil {
		return p.solves
	}
	return 0
}

const hexDigits = "0123456789abcdef"

// jstr quotes s as a JSON string: '"' and '\' escaped, control characters
// as \u00XX, U+2028/U+2029 escaped too (they are legal in JSON but end a
// line in JavaScript), and '<', '>' and '&' as \u003c, \u003e and \u0026,
// so that a room's "</script>" stays text even in JSON a client inlines in
// a page. Invalid UTF-8 comes out as U+FFFD.
func jstr(s string) string {
	if s == "" {
		return `""`
	}
	if markdown.MatchCharsetN(s, jsonLo, jsonHi, jsonLo, jsonHi, 1, len(s)) {
		return `"` + s + `"`
	}
	out := `"`
	start := 0 // s[start:i] is copied as is
	for i := 0; i < len(s); {
		esc, n := "", 1
		if c := s[i]; c < utf8.RuneSelf {
			switch {
			case c == '"':
				esc = `\"`
			case c == '\\':
				esc = `\\`
			case c == '<':
				esc = `\u003c`
			case c == '>':
				esc = `\u003e`
			case c == '&':
				esc = `\u0026`
			case c < 0x20:
				esc = `\u00` + hexDigits[c>>4:c>>4+1] + hexDigits[c&0xf:c&0xf+1]
			}
		} else {
			var r rune
			r, n = utf8.DecodeRuneInString(s[i:])
			switch {
			case r == utf8.RuneError && n == 1:
				esc = `\ufffd` // an invalid byte
			case r == 0x2028:
				esc = `\u2028`
			case r == 0x2029:
				esc = `\u2029`
			}
		}
		if esc != "" {
			out += s[start:i] + esc
			start = i + n
		}
		i += n
	}
	return out + s[start:] + `"`
}

func jint(n int64) string { return strconv.FormatInt(n, 10) }

func jbool(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// jstrs is a JSON array of strings.
func jstrs(xs []string) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = jstr(x)
	}
	return "[" + wd.join(parts, ",") + "]"
}

// obj builds a JSON object from alternating keys and raw JSON values.
func obj(kv ...string) string {
	out := "{"
	for i := 0; i+1 < len(kv); i += 2 {
		if i > 0 {
			out += ","
		}
		out += jstr(kv[i]) + ":" + kv[i+1]
	}
	return out + "}"
}

// arr is a JSON array of raw JSON values.
func arr(vals []string) string { return "[" + wd.join(vals, ",") + "]" }
