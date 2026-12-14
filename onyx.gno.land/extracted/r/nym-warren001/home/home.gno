// Package home is Warren's front page: what the world is, where to play it,
// and where to read and check its code.
package home

import (
	"chain/markdown"
	"strings"

	world "gno.land/r/nym-warren001/world/v1"
)

// gnoweb shows this realm on the namespace page, /u/nym-warren001, and at
// /r/nym-warren001/home. A package cannot be replaced at its path, so the
// page is written to stay true with nobody tending it. (These notes are kept
// out of the package documentation, which gnoweb prints as the realm's
// card.)
//
//   - The realm keeps no state, takes no coins and exports only Render. It
//     calls the world's reads (WorldJSON, RoomJSON, MapSVG and, only when
//     the map does not fit, SceneSVG), which are plain functions: no room's
//     code runs to draw this page.
//   - Whatever can change is read from the world while the page is drawn: the
//     spawn, who governs, a successor, the counts and the picture. What is
//     written here by hand describes code at paths that cannot change, or
//     points at the repository. The list of packages is of those the launch
//     deployed; it links to gnoweb's listings of the namespace and to the
//     world's list of rooms for whatever comes after.
//   - No word a builder or a player wrote is put into the page as text. Their
//     words (room titles on the map, player names in a room) reach it only
//     inside the picture, which the world's own packages draw and escape,
//     and which is one data: URI made by svgURI, a copy of the world's. Of
//     the world's JSON the page shows a slug, two realm paths and four
//     numbers, each only when it is made of the bytes such a value is made
//     of; the spawn's path is passed back to the world's reads and not
//     shown.
//   - The page holds one picture and stays within maxPage bytes however the
//     world grows (see page).

const (
	// gnoweb paths, without a domain, so that the links hold on any host.
	realms   = "/r/nym-warren001"
	packages = "/p/nym-warren001"
	w        = realms + "/world/v1"
	kit      = packages + "/kit/v1"

	// query is how a client names one of the world's reads.
	query = "gno.land" + w + "."

	repo = "https://github.com/OoJae/warren"

	// maxPage bounds the page, in bytes. The world's own front page carries
	// a picture for every featured room and is several times this size,
	// which tools that read a page for a language model give up on.
	maxPage = 32000

	// Character classes for markdown.MatchCharsetN, as in the world: lo
	// bit i stands for byte i (0-63), hi bit i for byte 64+i.
	printLo uint64 = 0xffffffff00000000 // ' ' .. '?'
	printHi uint64 = 0x7fffffffffffffff // '@' .. '~'
	digitLo uint64 = 0x03ff000000000000 // '0' .. '9'
	lowerHi uint64 = 0x07fffffe00000000 // 'a' .. 'z'
	dashLo  uint64 = 1 << 45            // '-'
	dotLo   uint64 = 1 << 46            // '.'
	slashLo uint64 = 1 << 47            // '/'
	underHi uint64 = 1 << 31            // '_'
)

const intro = "Warren is a shared world of rooms in text and pixel art, built so that strangers can add rooms to it. " +
	"A builder adds a room by deploying a realm that registers with the world and can hand it a crossing function, " +
	"which the world stores and calls, as the room's own realm, when a player there types a command that the world leaves to the room. " +
	"The world applies nothing from the room's reply until it has checked it against its own records.\n\n"

// One line for each package the launch deployed, linked to its source. Each
// line says what the code at that path is, which cannot change. This page
// cannot change either, so packages deployed later are found through the
// listings it links to, not by a line here.
const contents = "## The packages Warren launched with\n\n" +
	"Each is linked to its source. Every package at this namespace, including any deployed since, is listed at " +
	"[r/nym-warren001](" + realms + "/) and [p/nym-warren001](" + packages + "/), " +
	"and every room in the world, whoever deployed it, on [the world's list of rooms](" + w + ":rooms).\n\n" +
	"- [r/nym-warren001/world/v1](" + w + "$source): the world. It keeps the players, the rooms and the items, takes every command, calls a room's code and checks the reply.\n" +
	"- [r/nym-warren001/stewards/v1](" + realms + "/stewards/v1$source): a council of stewards, a set number of whom must agree before a room with code is listed, the spawn moves or governance changes hands.\n" +
	"- [r/nym-warren001/rooms/commons/v1](" + realms + "/rooms/commons/v1$source): the Commons, a room with a Warden who answers questions, a noticeboard and a fountain.\n" +
	"- [r/nym-warren001/rooms/library/v1](" + realms + "/rooms/library/v1$source): the Lamplit Library, where a riddle earns a silver feather and an atlas shows each reader a bearing of their own.\n" +
	"- [r/nym-warren001/rooms/tinker/v1](" + realms + "/rooms/tinker/v1$source): the Tinker's Workshop, which makes a brass lens only with a feather that the library's realm minted.\n" +
	"- [r/nym-warren001/rooms/observatory/v1](" + realms + "/rooms/observatory/v1$source): the Observatory, where a player with a lens from the tinker's realm dials their own bearing and is given a star chart.\n" +
	"- [r/nym-warren001/rooms/portalhall/v1](" + realms + "/rooms/portalhall/v1$source): the Portal Hall, a room from which builders dig a way into rooms of their own.\n" +
	"- [p/nym-warren001/kit/v1](" + kit + "$source): the contract between the world and a room: `Spec`, `Ctx`, `Reply`, `Check` and `Validate`.\n" +
	"- [p/nym-warren001/grammar/v1](" + packages + "/grammar/v1$source): the command parser, which turns what a player types into a verb and its words.\n" +
	"- [p/nym-warren001/scene/v1](" + packages + "/scene/v1$source): the scene a room describes itself with, and its drawing as pixel art.\n" +
	"- [p/nym-warren001/templates/v1](" + packages + "/templates/v1$source): ready-made room behaviour: `Door`, `ItemGate`, `Container`, `Riddle`, `Dialogue` and `Lock`.\n" +
	"- [p/nym-warren001/mapsvg/v1](" + packages + "/mapsvg/v1$source): the drawing of the map and of a player's journey.\n" +
	"- [p/nym-warren001/kittest/v1](" + packages + "/kittest/v1$source): transcript tests for the authors of rooms.\n" +
	"- [r/nym-warren001/home](" + realms + "/home$source): this page. It keeps nothing and only reads the world.\n\n"

// Render is the page. It takes no path: every path gets the same page, and
// nothing of the path is written back.
func Render(_ string) string {
	wj := world.WorldJSON()
	spawn := field(wj, "spawn")
	return page(wj, world.RoomJSON(spawn), world.MapSVG(), func() string { return world.SceneSVG(spawn) })
}

// page is the page drawn from what the world's reads returned: wj from
// WorldJSON, room from RoomJSON of the spawn and chart from MapSVG. scene
// reads SceneSVG of the spawn; page calls it only if the map does not fit.
// Apart from Render, only the tests call page.
func page(wj, room, chart string, scene func() string) string {
	// The spawn's slug names its ghost page. RoomJSON opens with the path
	// (256 bytes at most) and the slug, so the head of it is enough.
	if len(room) > 400 {
		room = room[:400]
	}
	slug := field(room, "slug")
	if !markdown.MatchCharsetN(slug, digitLo, lowerHi, digitLo|dashLo, lowerHi, 1, 64) {
		slug = ""
	}

	top := "# Warren\n\n" + intro
	if to := realmLink(field(wj, "successor")); to != "" {
		top += "> [!NOTE] This world has moved\n> Play on in " + to +
			". What follows is the world it replaced, which keeps its records and takes no more commands.\n\n"
	}
	top += "## Play\n\n"
	if slug != "" {
		top += "- [Walk in as a ghost](" + w + ":ghost/" + slug + "): see the room newcomers arrive in, then walk from room to room, with no wallet.\n"
	}
	top += "- [The world's page](" + w + "): how to join with one transaction, play and build a room.\n\n"

	governor := realmLink(field(wj, "policy"))
	if governor == "" {
		governor = "the world's admin key, until a policy realm accepts governance"
	}
	example := slug
	if example == "" {
		example = "threshold"
	}
	rest := contents +
		"## For a reviewer\n\n" +
		"- The world calls a room's stored function in `callRoom` in [world.gno](" + w + "$source&file=world.gno), as `r.handle(cross(cur), ...)`, " +
		"with a lock set, so that the room cannot call back into the world to change anything.\n" +
		"- The reply is checked there before any of it is applied: `Validate` in [kit.gno](" + kit + "$source&file=kit.gno) judges it " +
		"against the world's own list of the room's exits and of the items the player named.\n" +
		"- A caller is known by the call stack, never by an argument: `user` in world.gno takes the player from `cur.Previous()` and requires a call made directly by a wallet, " +
		"and `Check` in kit.gno makes a room refuse a caller that is not a Warren world.\n" +
		"- Listing a room with code, moving the spawn and naming a successor belong to " + governor +
		". The world's [changelog](" + w + ":changelog) lists the latest of these acts.\n" +
		"- The attack suite is in the repository, under [gno/r/nym-warren001/attacks](" + repo + "/tree/HEAD/gno/r/nym-warren001/attacks): " +
		"hostile rooms, and tests that play each one against the world and assert the exact outcome.\n" +
		"- [REVIEW.md](" + repo + "/blob/HEAD/REVIEW.md) in [the repository](" + repo + ") is written for a review of this code.\n\n" +
		"## For agents\n\n" +
		"- The world's own page is large, because it carries its pictures inline. Read the world through its JSON reads instead: send each expression below to the chain's RPC node as a `vm/qeval` query, as `gnokey query vm/qeval -remote <rpc> -data '<expression>'` does.\n" +
		"- `" + query + "WorldJSON()` is the world at a glance: the spawn, who governs, the counts and the block height.\n" +
		"- `" + query + "RoomJSON(\"" + example + "\")` is a room, by slug or path: its title, owner, exits, who is there and what was said. " +
		"`" + query + "PlayerJSON(\"name\")` is a player, by name or address: where they are and what they carry.\n"

	// The live line under the picture: digits only, or nothing.
	live := ""
	rooms, players, items, height := number(wj, "rooms"), number(wj, "players"), number(wj, "items"), number(wj, "height")
	if rooms != "" && players != "" && items != "" && height != "" {
		live = "At block " + height + " the world holds " + plural(rooms, "room", "rooms") + ", " +
			plural(players, "player", "players") + " and " + plural(items, "item", "items") + ".\n\n"
	}

	// One picture, the map, under the Play links. The page has room for one
	// picture only: on a local chain just launched, the map was 9,289 bytes
	// as a data: URI and the text about 5,200, and each launch room's
	// picture was 17,156 to 24,734 bytes, so the spawn's picture never fits
	// beside the map. The map is the one drawn because it is the smaller and
	// no page but the world's own large front page carries it; the spawn's
	// picture is on its ghost page, the first link under Play. The map
	// shows at most the 121 cells around the spawn, but a crowded map can
	// still outgrow the page: then the spawn's picture is drawn in its
	// place if it fits (SceneSVG is read only then), and else none.
	space := maxPage - len(top) - len(live) - len(rest)
	shown := picture("The map around the room newcomers arrive in, as it is now", chart,
		"*The map around the room newcomers arrive in, as this page loads. Each tile is a room; pips show who is there.*", space)
	if shown == "" {
		shown = picture("The room newcomers arrive in, as it is now", scene(),
			"*The room newcomers arrive in, drawn from the world's records as this page loads, with whoever is there.*", space)
	}
	return top + shown + live + rest
}

// picture is a markdown image of an SVG followed by its caption, each a
// paragraph of its own, or "" if there is no SVG or the two would take more
// than space bytes. alt and caption are constants of this file.
func picture(alt, svg, caption string, space int) string {
	// An encoded SVG is never shorter than the SVG: no need to encode one
	// that is already too long.
	if svg == "" || len(svg) > space {
		return ""
	}
	s := "![" + alt + "](" + svgURI(svg) + ")\n\n" + caption + "\n\n"
	if len(s) > space {
		return ""
	}
	return s
}

// realmLink shows a realm path from the world's JSON as a link to its page,
// "[`r/x/y/v1`](/r/x/y/v1)", or is "" for anything that is not a path under
// gno.land/r/ made of a-z, 0-9 and - . / _ alone. Those bytes mean nothing
// to markdown inside a code span or to a link's destination, so the value
// needs no escaping; a value with any other byte is not shown at all.
func realmLink(path string) string {
	const lo, hi = digitLo | dashLo | dotLo | slashLo, lowerHi | underHi
	if len(path) <= len("gno.land/r/") || !strings.HasPrefix(path, "gno.land/r/") || !markdown.MatchCharsetN(path, lo, hi, lo, hi, 1, 256) {
		return ""
	}
	p := path[len("gno.land"):]
	return "[`" + p[1:] + "`](" + p + ")"
}

// field reads a string value of one of the world's JSON objects: the bytes
// between `"key":"` and the next quote. The world writes a path, a slug or
// an address with no escapes, and a value that did hold one would stop at
// its backslash and then fail the check its caller makes.
func field(json, key string) string {
	k := `"` + key + `":"`
	i := strings.Index(json, k)
	if i < 0 {
		return ""
	}
	v := json[i+len(k):]
	j := strings.IndexByte(v, '"')
	if j < 0 {
		return ""
	}
	return v[:j]
}

// number reads an integer value of the same object as its digits: "" if the
// key is missing or its value is not 1 to 18 digits.
func number(json, key string) string {
	k := `"` + key + `":`
	i := strings.Index(json, k)
	if i < 0 {
		return ""
	}
	v := json[i+len(k):]
	j := 0
	for j < len(v) && j < 19 && v[j] >= '0' && v[j] <= '9' {
		j++
	}
	if j == 0 || j == 19 {
		return ""
	}
	return v[:j]
}

// plural is "1 room" or "3 rooms".
func plural(n, one, many string) string {
	if n == "1" {
		return "1 " + one
	}
	return n + " " + many
}

// svgURI turns an SVG into a data: URI that gnoweb shows as an image. It is
// the world's svgURI (world/v1, render.gno), which that realm does not
// export, copied statement for statement so that a picture here is the same
// bytes as on the world's own page; the tests hold the two together.
//
// markdown.PercentEncodeURL, a native, does the encoding, except for '#'
// and '%', which it leaves as they are and which a data: URI must not hold
// ('#' would end it). Those two are found with markdown.MatchCharsetN,
// galloping over clean stretches and bisecting a dirty one, and written as
// %23 and %25. Bytes outside printable ASCII stop the probe as well: their
// whole run is copied as it is, and PercentEncodeURL encodes it.
func svgURI(svg string) string {
	// Printable ASCII but for '#' and '%', which a data: URI must encode
	// and markdown.PercentEncodeURL leaves alone.
	const uriLo uint64 = printLo &^ (1<<'#' | 1<<'%')
	n := len(svg)
	out, chunk := "", ""
	i, start, step := 0, 0, 64
	for i < n {
		hi := i + step
		if hi > n {
			hi = n
		}
		if markdown.MatchCharsetN(svg[i:hi], uriLo, printHi, uriLo, printHi, 0, hi-i) {
			i = hi
			step += step
			continue
		}
		for hi-i > 1 {
			m := (i + hi) / 2
			if markdown.MatchCharsetN(svg[i:m], uriLo, printHi, uriLo, printHi, 0, m-i) {
				i = m
			} else {
				hi = m
			}
		}
		switch svg[i] {
		case '#':
			chunk += svg[start:i] + "%23"
			i++
		case '%':
			chunk += svg[start:i] + "%25"
			i++
		default:
			j := i + 1
			for j < n && svg[j] >= 0x80 {
				j++
			}
			chunk += svg[start:j]
			i = j
		}
		start, step = i, 64
		// Concatenation copies; flushing in chunks keeps it linear.
		if len(chunk) > 2048 {
			out += chunk
			chunk = ""
		}
	}
	return "data:image/svg+xml;charset=utf-8," + markdown.PercentEncodeURL(out+chunk+svg[start:])
}
