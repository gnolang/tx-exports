package world

import (
	"chain/markdown"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/foreign/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nym-warren001/grammar/v1"
	"gno.land/p/nym-warren001/mapsvg/v1"
)

// Render is the world's face on gnoweb:
//
//	""              the home page: the spawn live, The Star Chart, featured rooms, how to play and build
//	ghost/<slug>    a room as a ghost sees it, with doors to walk on without a wallet
//	room/<slug>     a room's record: owner, code, stats, tip jar, what was said lately
//	@<name>         a player
//	journey/<name>  a player's trail, drawn on the map
//	rooms, players  directories, 50 a page (?page=N)
//	changelog       the journal
//
// Render never calls a room's code: everything it shows is what the world
// stores. All text a player or a room wrote goes through escape, and room
// prose (blurbs, the room log) is wrapped in foreign.Foreign. Images are
// data: URIs (svgURI). Every list is bounded, and no path, however hostile,
// makes it panic: unknown routes get a not-found page.
func Render(path string) string {
	// Every page builder and helper is a closure here, not a function of
	// the package. Each function of the package is a stored object (some
	// 600 bytes of deposit, paid by the deployer) and its signature sits in
	// the package block, which every transaction reads (some 300 bytes, ~6k
	// gas a transaction on chain); a closure is code, which costs neither,
	// and the pages run only in queries, where building some forty closures
	// a call costs nothing that matters. One whose signature named a type
	// from a package a transaction would not otherwise load cost ~100k gas
	// more (nine handlers taking *mux.Request added 1M to every Do). Only
	// what the reads or the tests share stay functions: escape, svgURI,
	// itoa, splitSep and mapSVG.
	const (
		pageSize     = 50  // rows of a directory page
		maxFeatured  = 6   // rooms on the home page, each drawn live
		maxScan      = 400 // rooms the home page reads for its live count and featured rooms
		maxPathShown = 64  // bytes of an unknown path echoed back
		maxPath      = 256 // longer paths are not routed
	)
	// pg holds what the page builders share. Each closure below captures
	// pg alone, not each of the others, so a closure's captures stay one
	// variable however many helpers it calls.
	var pg struct {
		h           int64
		d           string
		base        string
		webPath     func(path string) string
		esc         func(s string) string
		attr        func(s string) string
		count       func(n int64, one, many string) string
		gnot        func(u int64) string
		shortAddr   func(a address) string
		label       func(r *room) string
		nHere       func(r *room) int64
		img         func(alt, svg string) string
		href        func(route, arg string) string
		tx          txlink.Realm
		joinLink    string
		doLink      func(command string) string
		tipLink     func(slug string) string
		button      func(href, label, variant string) string
		nav         func(here string) string
		roomLink    func(path string) string
		playerName  func(l string) string
		ownerName   func(a address) string
		codes       func(xs []string) string
		pageOf      func(q string) int
		pager       func(route string, page, total int) string
		notFound    func(path string) string
		here        func(r *room) string
		logLines    func(r *room) (string, bool)
		overheard   func(r *room, heading string) string
		home        func() string
		ghost       func(slug, path string) string
		record      func(slug, path string) string
		atPage      func(at, path string) string
		journey     func(name, path string) string
		players     func(page int) string
		roomList    func(page int) string
		journalLine func(parts []string) string
		changelog   func() string
	}
	pg.h = runtime.ChainHeight()
	pg.d = runtime.ChainDomain()
	// base is this realm's gnoweb path, "/r/nym-warren001/world/v1".
	pg.base = "/" + self
	if strings.HasPrefix(self, pg.d+"/") {
		pg.base = self[len(pg.d):]
	}
	// webPath is a package path's gnoweb path, percent-encoded for a link.
	pg.webPath = func(path string) string {
		if strings.HasPrefix(path, pg.d+"/") {
			path = path[len(pg.d):]
		} else {
			path = "/" + path
		}
		return markdown.PercentEncodeURL(path)
	}
	pg.esc = func(s string) string { return escape(s, false) }
	pg.attr = func(s string) string { return escape(s, true) }
	// count is "1 room" or "3 rooms".
	pg.count = func(n int64, one, many string) string {
		if n == 1 {
			return "1 " + one
		}
		return itoa(n) + " " + many
	}
	// gnot formats an amount of ugnot as GNOT: "5 GNOT", "0.25 GNOT".
	pg.gnot = func(u int64) string {
		s := itoa(u/1000000) + " GNOT"
		if f := u % 1000000; f > 0 {
			d := itoa(1000000 + f)[1:]
			for d[len(d)-1] == '0' {
				d = d[:len(d)-1]
			}
			s = itoa(u/1000000) + "." + d + " GNOT"
		}
		return s
	}
	// shortAddr shows an address as g1abcd…wxyz.
	pg.shortAddr = func(a address) string {
		s := a.String()
		if len(s) <= 14 {
			return s
		}
		return s[:6] + "…" + s[len(s)-4:]
	}
	// label is a room's title as pages show it. An unlisted room's own
	// words are withheld everywhere the world shows them (its slug stands
	// in), so that unlisting takes a room's text off every page and every
	// command's output; the reads still report it, with listed false, for
	// whoever governs listing.
	pg.label = func(r *room) string {
		if r.reachable() {
			return r.title
		}
		return r.slug + " (unlisted)"
	}
	// nHere is how many players are active in r, as far as its presence
	// ring knows.
	pg.nHere = func(r *room) int64 {
		_, n, _ := r.present(pg.h, "", 0)
		return int64(n)
	}
	// img is a markdown image of an SVG; alt is raw text.
	pg.img = func(alt, svg string) string { return "![" + pg.esc(alt) + "](" + svgURI(svg) + ")" }
	// href links one of this realm's pages: href("ghost/", slug),
	// href("room/", slug), href("@", name), href("journey/", name).
	pg.href = func(route, arg string) string { return pg.base + ":" + route + arg }
	// Transaction links (gnoweb's $help page, filled in, for a wallet to
	// sign). The realm is named, not taken from the caller, so the links
	// are right whoever calls Render.
	pg.tx = txlink.Realm(self)
	pg.joinLink = pg.tx.Call("Join")
	pg.doLink = func(command string) string { return pg.tx.Call("Do", "command", command) }
	pg.tipLink = func(slug string) string {
		return pg.tx.NewLink("Tip").AddArgs("room", slug).SetSend("1000000ugnot").URL()
	}
	// button is a gnoweb button; label is raw text.
	pg.button = func(href, label, variant string) string {
		v := ""
		if variant != "" {
			v = ` variant="` + variant + `"`
		}
		return `<gno-button href="` + href + `" label="` + pg.attr(label) + `"` + v + " />"
	}
	// nav is the line every page starts with.
	pg.nav = func(here string) string {
		link := func(label, to string) string {
			if label == here {
				return "**" + label + "**"
			}
			return "[" + label + "](" + pg.base + to + ")"
		}
		return link("Warren", "") + " · " + link("Rooms", ":rooms") + " · " + link("Players", ":players") +
			" · " + link("Changelog", ":changelog") + " · [Code](" + pg.base + "$source)\n\n"
	}
	// roomLink links a room's ghost view by its title (label: an unlisted
	// room's is withheld); path is shown when the room is gone.
	pg.roomLink = func(path string) string {
		if r := roomAt(path); r != nil {
			return "[" + pg.esc(pg.label(r)) + "](" + pg.href("ghost/", r.slug) + ")"
		}
		return pg.esc(path)
	}
	// playerName shows a presence label or a player: linked name, AI badge.
	pg.playerName = func(l string) string {
		name := wd.nameOf(l)
		s := "[" + pg.esc(name) + "](" + pg.href("@", name) + ")"
		if l != name {
			s += " `AI`"
		}
		return s
	}
	// ownerName names an account: its player's name, linked, if it has
	// joined, else its short address.
	pg.ownerName = func(a address) string {
		if a == "" {
			return "the world"
		}
		if p := wd.playerOf(a); p != nil {
			return "[" + pg.esc(p.name) + "](" + pg.href("@", p.name) + ")"
		}
		return pg.shortAddr(a)
	}
	// codes formats words (verbs, exit names: [a-z0-9_-]) as code spans.
	pg.codes = func(xs []string) string {
		out := ""
		for i, x := range xs {
			if i > 0 {
				out += " "
			}
			out += "`" + x + "`"
		}
		return out
	}
	// pageOf reads the N of ?page=N (1 to 1e6).
	pg.pageOf = func(q string) int {
		p, err := strconv.Atoi(q)
		switch {
		case err != nil || p < 1:
			return 1
		case p > 1e6:
			return 1e6
		}
		return p
	}
	// pager links the pages around page of a directory of total rows.
	pg.pager = func(route string, page, total int) string {
		last := (total + pageSize - 1) / pageSize
		if last < 1 {
			last = 1
		}
		link := func(p int, label string) string {
			return "[" + label + "](" + pg.base + ":" + route + "?page=" + itoa(int64(p)) + ")"
		}
		switch {
		case page == 1 && last == 1:
			return ""
		case page > last:
			return "\n" + link(last, "← Back to page "+itoa(int64(last))) + "\n"
		}
		s := "\n"
		if page > 1 {
			s += link(page-1, "← Previous") + " · "
		}
		s += "Page " + itoa(int64(page)) + " of " + itoa(int64(last))
		if page < last {
			s += " · " + link(page+1, "Next →")
		}
		return s + "\n"
	}
	pg.notFound = func(path string) string {
		// clip: at most maxPathShown bytes, cut on a rune boundary.
		if len(path) > maxPathShown {
			i := maxPathShown
			for i > 0 && path[i]&0xc0 == 0x80 {
				i--
			}
			path = path[:i] + "…"
		}
		return pg.nav("") + "# Lost in the dark\n\n" +
			"There is nothing at *" + pg.esc(path) + "*: no such room, player or page.\n\n" +
			pg.button(pg.href("ghost/", spawnAt.slug), "Walk in as a ghost →", "") + " " +
			pg.button(pg.base, "Back to the Warren", "outline") + "\n"
	}
	if len(path) > maxPath {
		// No page has a path this long; spare the router splitting it.
		return pg.notFound(path)
	}
	// here names who is in r now, linked: "alice, bob and 3 others", or "".
	pg.here = func(r *room) string {
		labels, others, more := r.present(pg.h, "", maxHere)
		s := ""
		for i, l := range labels {
			if i > 0 {
				s += ", "
			}
			s += pg.playerName(l)
		}
		switch {
		case more:
			s += " and " + itoa(int64(others)) + " or more others"
		case others > 0:
			s += " and " + pg.count(int64(others), "other", "others")
		}
		return s
	}
	// logLines formats a room's log, oldest first, a paragraph a line. The
	// room's own words (an echo, kit.Reply.Echo) are a quote of their own,
	// marked as Do marks them (room.heard), never under a player's name.
	pg.logLines = func(r *room) (string, bool) {
		n := len(r.log)
		out, echoes := "", false
		for i := 0; i < n; i++ {
			e := r.log[(r.logs-n+i)%LogSize]
			end := 11 + int(e[10])
			name, text := e[11:end], e[end:]
			ai := ""
			if e[9] == 1 {
				ai = " `AI`"
			}
			switch e[8] {
			case logEmote:
				out += "*" + pg.esc(name) + " " + pg.esc(text) + "*" + ai
			case logSolved:
				out += "✦ **" + pg.esc(name) + "**" + ai + " solved the room."
			case logEcho:
				out += "> " + echoMark + "*" + pg.esc(text) + "*"
				echoes = true
			default:
				out += "**" + pg.esc(name) + "**" + ai + ": " + pg.esc(text)
			}
			out += "\n\n"
		}
		return out, echoes
	}
	// overheard is a room's log under its heading, or a line saying that
	// nobody has spoken there.
	pg.overheard = func(r *room, heading string) string {
		out := "### " + heading + "\n\n"
		if len(r.log) == 0 {
			return out + "*Silence. Nobody has spoken here yet.*\n\n"
		}
		lines, echoes := pg.logLines(r)
		out += "Said and done here lately, oldest first"
		if echoes {
			out += "; quoted lines marked " + echoMark + "are the room's own words"
		}
		return out + ":\n" + foreign.ForeignWithLabel("Room log", lines)
	}

	// ------------------------------------------------------------ home

	pg.home = func() string {
		const (
			pitch = "**A shared world of rooms in pixel art and text, where every room is a realm some player wrote and deployed, " +
				"and the world runs that stranger's code on every command you send there.** " +
				"Ghosts walk in without a wallet; players join with one transaction, then talk, solve and carry things from room to room."
			source    = "The code, the design and a browser client to play in: [github.com/OoJae/warren](https://github.com/OoJae/warren)."
			authority = "When you act in a room, the world runs that stranger's code with the room's own authority and nothing more: " +
				"it can answer you, but it cannot move you through a wall, touch another room, or hand out anything but its own items, " +
				"because the world checks every reply against its own records before applying it."
		)
		sp := spawnAt
		// One pass over the rooms for the live count and the featured rooms
		// (the most unique visitors), bounded by maxScan. Only rooms with
		// code are featured: those have been read and listed by whoever
		// governs listing, where a scenery room is listed unread, and the
		// front page shows its title, its picture and its owner's name.
		active, scanned := 0, 0
		var top []*room
		rooms.Iterate("", "", func(_ string, v any) bool {
			r := v.(*room)
			_, n, _ := r.present(pg.h, "", 0)
			active += n
			scanned++
			if r.listed && r != sp && (r.handle != nil || r.describe != nil) {
				at := len(top)
				for at > 0 && top[at-1].uniques < r.uniques {
					at--
				}
				if at < maxFeatured {
					top = append(top, nil)
					copy(top[at+1:], top[at:])
					top[at] = r
					if len(top) > maxFeatured {
						top = top[:maxFeatured]
					}
				}
			}
			return scanned >= maxScan
		})

		// What this is, first; then the spawn as it is now, drawn with
		// whoever is there.
		out := pg.nav("Warren") + "# Warren\n\n"
		if successor != "" {
			out += "> [!NOTE] The Warren has moved\n> Play on in [" + pg.esc(successor) + "](" + pg.webPath(successor) +
				"): this world keeps its pages and records, and takes no more commands.\n\n"
		}
		out += pitch + "\n\n" + pg.img(sp.title+", live", SceneSVG(sp.path)) + "\n\n"
		if who := pg.here(sp); who != "" {
			out += "*Live from **" + pg.esc(sp.title) + "**, where newcomers arrive: " + who + ".*\n\n"
		} else if n := active; n > 0 {
			out += "*Live from **" + pg.esc(sp.title) + "**, where newcomers arrive. Nobody is here this minute; " +
				pg.count(int64(n), "player is", "players are") + " about elsewhere in the Warren.*\n\n"
		} else {
			out += "*Live from **" + pg.esc(sp.title) + "**, where newcomers arrive. Nobody is here this minute.*\n\n"
		}
		// The launch rooms' quest, while its three rooms are open.
		lib, tin, obs := findRoom("library"), findRoom("tinker"), findRoom("observatory")
		if lib != nil && tin != nil && obs != nil && lib.reachable() && tin.reachable() && obs.reachable() {
			out += "**The Star Chart:** answer the riddle in [" + pg.esc(lib.title) + "](" + pg.href("ghost/", lib.slug) + "), " +
				"build a brass lens in [" + pg.esc(tin.title) + "](" + pg.href("ghost/", tin.slug) + "), then dial your star's bearing in [" +
				pg.esc(obs.title) + "](" + pg.href("ghost/", obs.slug) + ") for a chart signed with your name.\n\n"
		}
		out += pg.button(pg.href("ghost/", sp.slug), "Walk in as a ghost →", "") + " " +
			pg.button(pg.joinLink, "Join and play", "outline") + " " +
			pg.button(pg.base+":rooms", "Browse the rooms", "outline") + "\n\n" + source + "\n\n"
		out += "**" + pg.count(int64(rooms.Size()), "room", "rooms") + "** · **" + pg.count(int64(nplayer), "player", "players") +
			"** · **" + itoa(int64(active)) + "** here right now · **" + pg.count(counts.alive, "item", "items") + "** in play\n\n"
		if scanned < rooms.Size() {
			out += "*Who is here, and the featured rooms, are counted over the first " + itoa(maxScan) + " rooms.*\n\n"
		}

		// Featured rooms, each drawn as it is now.
		if len(top) > 0 {
			out += "## Featured rooms\n\n<gno-columns>\n"
			for i, r := range top {
				if i > 0 {
					out += "<gno-columns-sep>\n"
				}
				out += "<gno-frame>\n\n" + pg.img(r.title, SceneSVG(r.path)) + "\n\n" +
					"**[" + pg.esc(r.title) + "](" + pg.href("ghost/", r.slug) + ")**\n\n" +
					"by " + pg.ownerName(r.owner) + " · " + pg.count(r.uniques, "visitor", "visitors")
				if r.handle != nil || r.solves > 0 {
					out += " · " + pg.count(r.solves, "solve", "solves")
				}
				out += " · [record](" + pg.href("room/", r.slug) + ")\n\n</gno-frame>\n"
			}
			out += "</gno-columns>\n\n"
		}

		out += "## The map\n\n" + pg.img("Map of the Warren", mapSVG(nil)) + "\n\n" +
			"*The rooms around " + pg.esc(sp.title) + ". Each tile is a room; corridors join neighbours, crystal threads are portals. " +
			"Pips show who is there now.*\n\n"

		out += "## How to play\n\n" +
			"1. **[Join](" + pg.joinLink + ")** with a name (3 to 16 of a-z, 0-9, _ and -). You arrive in " + pg.esc(sp.title) + ".\n" +
			"2. **Send commands** with `Do`: from any room's ghost page, or with gnokey:\n\n" +
			"```\ngnokey maketx call -pkgpath " + self + " -func Do \\\n  -args \"look\" -gas-fee 50000ugnot -gas-wanted 50000000 \\\n" +
			"  -max-deposit 500000ugnot -broadcast -chainid " + runtime.ChainID() + " \\\n  -remote <rpc> <your-key>\n```\n\n" +
			"The fee is charged in full, whatever the command uses: 50000ugnot pays for the 50M gas wanted at the minimum price " +
			"(1 ugnot per 1000 gas), more than any command here needs. " +
			"Always send `-max-deposit`. A room's own code runs in your transaction and may store data at your expense (the storage deposit, " +
			"which its owner can later recover); the cap bounds that to 0.5 GNOT a command, and a command that would cost more is refused.\n\n" +
			"3. **Speak the world's language:** `look`, `n` `s` `e` `w` `u` `d` to walk, `'hello` to talk, `:waves` to emote, " +
			"`who`, `inventory`, `take`, `drop`, `give key to bob`, `home`, `help`. " +
			"Each room adds its own verbs: `talk to warden` in the commons, `read atlas` in the library, `pull lever` in the tinker's workshop.\n" +
			"4. **Carry things between rooms.** An item remembers the room that made it, and other rooms can trust that.\n\n"

		// Who lists a room with code: whoever governs listing.
		governor := "the world's admin"
		if policy != "" {
			governor = "[" + pg.esc(policy) + "](" + pg.webPath(policy) + ")"
		}
		out += "## Build a room\n\n" +
			"A room is a realm of yours that registers itself in its `init`:\n\n" +
			"```\nfunc init(cur realm) {\n\tworld.RegisterRoom(cross(cur), kit.Spec{\n\t\tOwner: owner(cur), // you: the account that signs the addpkg\n" +
			"\t\tTitle: \"Dusty Study\",\n\t\tBlurb: \"A cramped study. Dust motes drift in a beam of light.\",\n" +
			"\t\tScene: \"bg=brick;prop=lever@2,0;light=candle@7,3\",\n" +
			"\t\tVerbs: \"pull,read,answer\",\n\t}, nil, handle)\n}\n\n" +
			"// gno test loads packages with no signer, and the world refuses an\n// empty owner, so under test the room is yours by address.\n" +
			"func owner(cur realm) address {\n\tif a := cur.Previous().Address(); a != \"\" {\n\t\treturn a\n\t}\n" +
			"\treturn \"g1...\" // your own address\n}\n```\n\n" +
			"- Build behaviour from [templates](/p/nym-warren001/templates/v1) (doors, riddles, locks, dialogue) or write your own handler, " +
			"and draw the room with a [scene spec](/p/nym-warren001/scene/v1).\n" +
			"- Test it with a transcript: [kittest](/p/nym-warren001/kittest/v1).\n" +
			"- Deploy it with `gnokey maketx addpkg`. A small room costs some 30M to 50M gas and 1 to 2 GNOT of storage deposit, about 1 GNOT of it the " +
			"world's record of your room: send `-gas-wanted 100000000 -gas-fee 100000ugnot -max-deposit 5000000ugnot`. " +
			"Its slug is the last part of its path before `/vN` (`study` for `gno.land/r/you/study/v1`), with `-2`, `-3` added if that is taken.\n" +
			"- A room with a handler or describe func stays unlisted until whoever governs listing (" + governor + ") has read its code " +
			"and listed it; new rooms appear in the [changelog](" + pg.base + ":changelog). A room without one is listed at once.\n" +
			"- Then `Dig` a portal into it from an open room: the Portal Hall (`portalhall`) gives each builder one, and its signpost has the steps.\n\n"

		return out + "## Why strangers' code is safe here\n\n" + authority + "\n\n" +
			"---\n\n" + "[All rooms](" + pg.base + ":rooms) · [Players](" + pg.base + ":players) · [Changelog](" + pg.base + ":changelog) · " +
			"[World code](" + pg.base + "$source) · height " + itoa(pg.h) + "\n"
	}

	// ------------------------------------------------------------ ghost

	pg.ghost = func(slug, path string) string {
		r := findRoom(slug)
		if r == nil {
			return pg.notFound(path)
		}
		if !r.reachable() {
			// What a ghost sees of an unlisted room: that it is there and
			// unlisted, and nothing its author wrote (no title, blurb, scene
			// or log), since unlisting is how a room's words are taken off
			// these pages, and a room with code waits here, unlisted, until
			// it has been reviewed.
			return pg.nav("") + "# An unlisted room\n\n" +
				"`" + r.slug + "` is not listed: its code has not been reviewed yet, or it was unlisted. " +
				"Players cannot enter it, its code is not called, and what it says is not shown here.\n\n" +
				"[Its record](" + pg.href("room/", r.slug) + ") · " + pg.button(pg.base, "Back to the Warren", "outline") + "\n"
		}
		out := pg.nav("") + "# " + pg.esc(r.title) + "\n\n" +
			"*A room by " + pg.ownerName(r.owner) + " · " + pg.count(r.uniques, "visitor", "visitors")
		// The world cannot tell a puzzle from a room with only words, so it
		// counts solves only once there are some.
		if r.handle != nil && r.solves > 0 {
			out += " · solved " + pg.count(r.solves, "time", "times")
		}
		out += "*\n\n" + pg.img(r.title, SceneSVG(r.path)) + "\n"
		if r.blurb != "" {
			out += foreign.ForeignWithLabel("Written by the room's author", pg.esc(r.blurb))
		} else {
			out += "\n"
		}

		// Doors.
		if len(r.exits) == 0 {
			out += "*No way out of here yet.*\n\n"
		} else {
			for i, e := range r.exits {
				d := r.to[i]
				if !d.reachable() {
					out += "*" + e + " (closed)* "
					continue
				}
				out += pg.button(pg.href("ghost/", d.slug), e+" → "+d.title, "") + " "
			}
			out += "\n\n"
		}

		// Who and what is here.
		if who := pg.here(r); who != "" {
			out += "**Here now:** " + who + "\n\n"
		} else {
			out += "**Here now:** nobody but you, ghost.\n\n"
		}
		if len(r.floor) > 0 {
			out += "**On the floor:** "
			for i, it := range r.floor {
				if i > 0 {
					out += ", "
				}
				out += pg.esc(it.name)
			}
			out += "\n\n"
		}
		out += pg.overheard(r, "Overheard")

		// Playing.
		out += "### Step in\n\n" +
			"You are watching as a ghost. Commands act where *your player* stands, so walk there first. " +
			"Not a player yet? [Join](" + pg.joinLink + ").\n\n" +
			"[look](" + pg.doLink("look") + ")"
		for _, e := range r.exits {
			out += " · [go " + e + "](" + pg.doLink("go "+e) + ")"
		}
		// The verbs the room declared that are not the world's (go, look,
		// take, ...), as help lists them: a room may declare go to see
		// every move.
		var own []string
		for _, v := range r.verbs {
			if !grammar.Builtin(v) {
				own = append(own, v)
			}
		}
		if r.handle != nil && r.listed && len(own) > 0 {
			out += "\n\nThis room understands: " + pg.codes(own)
		}
		if r.handle != nil || r.describe != nil {
			out += "\n\n> [!WARNING]\n> This room runs its builder's code when you look or act in it, in your transaction. " +
				"That code may store data at your expense (the storage deposit, which its owner can later recover). " +
				"Cap it: send `-max-deposit 500000ugnot` with gnokey, or use a wallet that shows the deposit before you sign."
		}
		return out + "\n\n<gno-form exec=\"Do\">\n  <gno-input name=\"command\" placeholder=\"look, n, 'hello, pull lever\" />\n</gno-form>\n\n" +
			"[About this room](" + pg.href("room/", r.slug) + ") · [Tip its builder 1 GNOT](" + pg.tipLink(r.slug) + ") · " +
			"[Read its code](" + pg.webPath(r.path) + "$source) · [Map](" + pg.base + ")\n"
	}

	// ------------------------------------------------------------ room

	pg.record = func(slug, path string) string {
		r := findRoom(slug)
		if r == nil {
			return pg.notFound(path)
		}
		yes := func(b bool) string {
			if b {
				return "yes"
			}
			return "no"
		}
		out := pg.nav("Rooms") + "# " + pg.esc(pg.label(r)) + "\n\n" +
			pg.button(pg.href("ghost/", r.slug), "Walk in as a ghost →", "") + " " +
			pg.button(pg.tipLink(r.slug), "Tip 1 GNOT", "outline") + "\n\n" +
			"| Record | |\n|---|---|\n" +
			"| Slug | `" + r.slug + "` |\n" +
			"| Realm | [" + pg.esc(r.path) + "](" + pg.webPath(r.path) + ") · [code](" + pg.webPath(r.path) + "$source) |\n" +
			"| Owner | " + pg.ownerName(r.owner) + " · " + r.owner.String() + " |\n"
		// A transfer the owner has offered and the recipient not yet accepted.
		if r.heir != "" {
			out += "| Offered to | " + pg.ownerName(r.heir) + " · " + r.heir.String() + " (not yet accepted) |\n"
		}
		out += "| Listed | " + yes(r.listed) + " |\n" +
			"| Open to other builders | " + yes(r.open) + " |\n" +
			"| Handler / describe | " + yes(r.handle != nil) + " / " + yes(r.describe != nil) + " |\n" +
			"| Visits | " + itoa(r.visits) + " (" + pg.count(r.uniques, "visitor", "visitors") + ") |\n" +
			"| Here now | " + itoa(pg.nHere(r)) + " |\n" +
			"| Solved | " + pg.count(r.solves, "time", "times") + " |\n" +
			"| Tips | " + pg.gnot(r.tips) + " so far |\n" +
			"| Tip jar | " + jar(r).String() + " |\n" +
			"| Flags | " + itoa(int64(len(r.flaggers))) + " |\n" +
			"| Since | block " + itoa(r.registered) + " |\n"
		if r.placed {
			out += "| Map cell | " + strconv.Itoa(r.x) + ", " + strconv.Itoa(r.y) + " |\n"
		}
		out += "\n"
		if len(r.verbs) > 0 {
			out += "**Declared verbs:** " + pg.codes(r.verbs) + "\n\n"
		}
		out += "### Exits\n\n"
		if len(r.exits) == 0 {
			out += "None yet.\n\n"
		} else {
			for i, e := range r.exits {
				out += "- `" + e + "` → " + pg.roomLink(r.to[i].path) + "\n"
			}
			out += "\n"
		}
		out += "### First solvers\n\n"
		if len(r.firstSolvers) == 0 {
			out += "Nobody has solved this room yet.\n\n"
		} else {
			for i, n := range r.firstSolvers {
				if i > 0 {
					out += ", "
				}
				out += pg.playerName(n)
			}
			out += "\n\n"
		}
		// What was said here: an unlisted room's words stay off the pages.
		if r.reachable() {
			out += pg.overheard(r, "Lately")
		}
		return out + "Tips go to the room's jar, an address only the world can spend from; the owner claims them with `ClaimTips`. " +
			"To report a room to whoever governs listing, a player calls `Flag`.\n"
	}

	// ------------------------------------------------------------ players

	// atPage serves @<name>; any other single segment is not found.
	pg.atPage = func(at, path string) string {
		var p *player
		if len(at) > 1 && at[0] == '@' {
			p = playerNamed(at[1:])
		}
		if p == nil {
			return pg.notFound(path)
		}
		out := pg.nav("Players") + "# " + pg.esc(p.name)
		if p.resident != nil {
			out += " `AI resident`"
		}
		out += "\n\n"
		r := p.at
		if r != nil {
			out += "Standing in **" + pg.roomLink(r.path) + "**. "
		}
		out += "Joined at block " + itoa(p.joined) + ", last seen at block " + itoa(p.last) + ", " +
			pg.count(p.commands, "command", "commands") + ", " + pg.count(int64(p.solves), "room", "rooms") + " solved.\n\n"
		if rd := p.resident; rd != nil {
			out += "> [!NOTE] Declared AI resident\n> Kind " + pg.esc(rd.kind)
			if rd.model != "" {
				out += ", model " + pg.esc(rd.model)
			}
			if rd.operator != "" {
				out += ", run by " + pg.esc(rd.operator)
			}
			out += ", since block " + itoa(rd.declared) + ". What it says is labelled AI.\n\n"
		}

		out += "### Carrying\n\n"
		if len(p.inv) == 0 {
			out += "Nothing.\n\n"
		} else {
			for _, it := range p.inv {
				// The room that made it, linking its record.
				by := pg.esc(it.issuer) + " (gone)"
				if r := roomAt(it.issuer); r != nil {
					by = "[" + pg.esc(pg.label(r)) + "](" + pg.href("room/", r.slug) + ")"
				}
				out += "- **" + pg.esc(it.name) + "**, " + pg.esc(it.kind) + " #" + itoa(int64(it.serial)) + ", made by " + by
				if it.note != "" {
					out += ": " + pg.esc(it.note)
				}
				out += "\n"
			}
			out += "\n"
		}

		out += "### Journey\n\n"
		if len(p.trail) == 0 {
			out += pg.esc(p.name) + " has not moved yet.\n\n"
		} else {
			out += "[See " + pg.esc(p.name) + "'s journey on the map →](" + pg.href("journey/", p.name) + ")\n\n"
		}

		if r != nil && len(r.exits) > 0 {
			out += "### Ways on\n\nIf you are " + pg.esc(p.name) + ": "
			for i, e := range r.exits {
				if i > 0 {
					out += " · "
				}
				out += "[go " + e + "](" + pg.doLink("go "+e) + ")"
			}
			out += " · [look](" + pg.doLink("look") + ")\n"
		}
		return out
	}

	pg.journey = func(name, path string) string {
		p := playerNamed(name)
		if p == nil {
			return pg.notFound(path)
		}
		out := pg.nav("Players") + "# " + pg.esc(p.name) + "'s journey\n\n" +
			pg.img(p.name+"'s journey", mapSVG(p)) + "\n\n"
		if len(p.trail) == 0 {
			return out + pg.esc(p.name) + " has not moved yet.\n"
		}
		// The trail walked, a stretch at a time: an empty step is a lift
		// (home), where the next stretch starts with ", then".
		walk, n := "", 0
		sep := ""
		for _, slug := range p.trail {
			if slug == "" {
				if n > 0 {
					sep = ", then "
				}
				continue
			}
			step := pg.esc(slug)
			if path, ok := slugs.Get(slug).(string); ok {
				step = pg.roomLink(path)
			}
			walk += sep + step
			sep = " → "
			n++
		}
		return out + "The last " + pg.count(int64(n), "step", "steps") + ": " + walk + "\n\n" +
			"[Back to " + pg.esc(p.name) + "](" + pg.href("@", p.name) + ")\n"
	}

	pg.players = func(page int) string {
		out := pg.nav("Players") + "# Players\n\n" + pg.count(int64(nplayer), "player", "players") + " in the Warren.\n\n"
		// Shelf by shelf, leaf by leaf (each sorted by name, world.gno's player index):
		// whole leaves before the page are skipped by their length, so a
		// page costs its own rows and a glance at the leaves before it.
		skip := (page - 1) * pageSize
		rows := ""
		shown := 0
		for s := 0; s < shelves && shown < pageSize; s++ {
			shelfKeys := [][]string{nameKeys[s]}
			if k := nameKeys[s]; len(k) > 0 && k[0][len(k[0])-1] == 0 {
				// A root of bounds: its leaves, left to right, walked with
				// a stack of the nodes still to visit (kids pushed last
				// first), not by a function that calls itself.
				shelfKeys = nil
				stack := [][]any{{k, counts.kids[shelves+s]}}
				for len(stack) > 0 {
					n := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					kids, inner := n[1].([]any)
					if !inner {
						shelfKeys = append(shelfKeys, n[0].([]string))
						continue
					}
					for j := len(kids) - 1; j >= 0; j-- {
						stack = append(stack, kids[j].([]any))
					}
				}
			}
			for _, keys := range shelfKeys {
				if shown == pageSize {
					break
				}
				if skip >= len(keys) {
					skip -= len(keys)
					continue
				}
				for _, k := range keys[skip:] {
					if shown == pageSize {
						break
					}
					at := 0
					for at < len(k) && k[at] != 0 {
						at++
					}
					p := wd.playerOf(address(k[at+1:]))
					if p == nil {
						continue
					}
					where := "nowhere"
					if r := p.at; r != nil {
						where = pg.roomLink(r.path)
					}
					rows += "- **" + pg.playerName(p.label()) + "** in " + where + " · " + itoa(int64(p.solves)) + " solved · " +
						pg.count(p.commands, "command", "commands") + "\n"
					shown++
				}
				skip = 0
			}
		}
		if shown == 0 {
			out += "*Nobody on this page.*\n"
		} else {
			// A list, not a table: on a phone a four-column table broke
			// names and headings letter by letter.
			out += rows
		}
		return out + pg.pager("players", page, nplayer) + "\n[Join the Warren](" + pg.joinLink + ")\n"
	}

	// ------------------------------------------------------------ rooms

	pg.roomList = func(page int) string {
		total := rooms.Size()
		out := pg.nav("Rooms") + "# Rooms\n\n" + pg.count(int64(total), "room", "rooms") +
			", each a realm someone deployed.\n\n"
		rows := ""
		rooms.IterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
			r := v.(*room)
			rows += "- **[" + pg.esc(pg.label(r)) + "](" + pg.href("ghost/", r.slug) + ")** · " + pg.count(r.uniques, "visitor", "visitors") + " · " +
				pg.count(r.solves, "solve", "solves") + " · " + itoa(pg.nHere(r)) + " here · by " + pg.shortAddr(r.owner) +
				" · [record](" + pg.href("room/", r.slug) + ")\n"
			return false
		})
		if rows == "" {
			out += "*No rooms on this page.*\n"
		} else {
			// A list, not a table: on a phone a six-column table broke
			// titles and headings letter by letter.
			out += rows
		}
		return out + pg.pager("rooms", page, total)
	}

	// ------------------------------------------------------------ changelog

	// journalLine says what a journal entry records. parts are the type and
	// then key, value pairs.
	pg.journalLine = func(parts []string) string {
		get := func(key string) string {
			for j := 1; j+1 < len(parts); j += 2 {
				if parts[j] == key {
					return parts[j+1]
				}
			}
			return ""
		}
		switch parts[0] {
		case "Register":
			s := pg.roomLink(get("room")) + " was registered, owned by " + pg.ownerName(address(get("owner")))
			if get("listed") == "false" {
				return s + ", to be listed once whoever governs listing has read its code."
			}
			return s + "."
		case "Dig":
			return "A way was dug from " + pg.roomLink(get("from")) + ", `" + pg.esc(get("dir")) + "`, to " + pg.roomLink(get("to")) + "."
		case "Undig":
			return "The way `" + pg.esc(get("dir")) + "` out of " + pg.roomLink(get("from")) + " was closed."
		case "Transfer":
			return pg.roomLink(get("room")) + " was given to " + pg.ownerName(address(get("to"))) + "."
		case "Listed":
			if get("listed") == "true" {
				return pg.roomLink(get("room")) + " was listed."
			}
			return pg.roomLink(get("room")) + " was unlisted."
		case "PolicyOffer":
			if get("policy") == "" {
				return "The offer of governance was withdrawn."
			}
			return "Governance was offered to `" + pg.esc(get("policy")) + "`."
		case "Policy":
			return "Governance passed to `" + pg.esc(get("policy")) + "`."
		case "SuccessorOffer":
			if get("successor") == "" {
				return "The offer of succession was withdrawn."
			}
			return "This world offered to hand over to `" + pg.esc(get("successor")) + "`."
		case "Spawn":
			return "Newcomers now arrive in " + pg.roomLink(get("room")) + "."
		case "Successor":
			return "This world named its successor, `" + pg.esc(get("successor")) + "`."
		}
		return pg.esc(parts[0])
	}

	pg.changelog = func() string {
		out := pg.nav("Changelog") + "# Changelog\n\n" +
			"How the Warren has been built and governed, newest first: up to the last " + itoa(JournalSize) +
			" changes to its rooms and ways, and up to the last " + itoa(RulingsSize) + " acts of its government. " +
			"What players do is in each room's log.\n\n"
		all := changes()
		if len(all) == 0 {
			out += "*Nothing yet.*\n"
		}
		for i := len(all) - 1; i >= 0; i-- {
			e := all[i]
			out += "- " + pg.journalLine(splitSep(e[12:])) + " · *block " + itoa(heightOf(e)) + "*\n"
		}
		out += "\nPolicy: "
		if policy == "" {
			out += "the admin, " + admin.String() + ", until a policy realm accepts governance.\n"
		} else {
			out += "[" + pg.esc(policy) + "](" + pg.webPath(policy) + ").\n"
		}
		if offeredPolicy != "" {
			out += "\nGovernance has been offered to [" + pg.esc(offeredPolicy) + "](" + pg.webPath(offeredPolicy) + "), which has not accepted it.\n"
		}
		if successor != "" {
			out += "\n> [!NOTE] This world has a successor\n> [" + pg.esc(successor) + "](" + pg.webPath(successor) + ")\n"
		}
		return out
	}

	rt := mux.NewRouter()
	rt.HandleFunc("", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.home()) })
	rt.HandleFunc("rooms", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.roomList(pg.pageOf(r.Query.Get("page")))) })
	rt.HandleFunc("players", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.players(pg.pageOf(r.Query.Get("page")))) })
	rt.HandleFunc("changelog", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.changelog()) })
	rt.HandleFunc("ghost/{slug}", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.ghost(r.GetVar("slug"), r.Path)) })
	rt.HandleFunc("room/{slug}", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.record(r.GetVar("slug"), r.Path)) })
	rt.HandleFunc("journey/{name}", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.journey(r.GetVar("name"), r.Path)) })
	rt.HandleFunc("{at}", func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.atPage(r.GetVar("at"), r.Path)) })
	rt.SetNotFoundHandler(func(w *mux.ResponseWriter, r *mux.Request) { w.Write(pg.notFound(r.Path)) })
	return rt.Render(path)
}

// mapSVG draws the rooms within 5 cells of the spawn (or of the
// Threshold's cell, (0, 0), while the spawn is off the map), at most 121,
// or, for a player, of the room they stand in, plus the rooms of their
// trail, over which it draws their journey. The rooms are looked up cell by
// cell, so the cost does not grow with the world.
func mapSVG(p *player) string {
	const mapRadius = 5
	h := runtime.ChainHeight()
	cx, cy := 0, 0
	var trail []string
	at := spawnAt
	if p != nil {
		at = p.at
		trail = p.trail
	}
	if at != nil && at.placed {
		cx, cy = at.x, at.y
	}
	var picked []*room
	seen := map[string]bool{}
	add := func(r *room) {
		// An unlisted room is off the map (SetListed frees its cell; one
		// in a player's trail is skipped).
		if r != nil && r.placed && r.reachable() && !seen[r.path] {
			seen[r.path] = true
			picked = append(picked, r)
		}
	}
	coord := func(n int) string {
		if n < 0 {
			return "-" + itoa(int64(-n))
		}
		return itoa(int64(n))
	}
	for y := cy - mapRadius; y <= cy+mapRadius; y++ {
		for x := cx - mapRadius; x <= cx+mapRadius; x++ {
			if path, ok := cells.Get(coord(x) + "," + coord(y)).(string); ok {
				add(roomAt(path))
			}
		}
	}
	for _, slug := range trail {
		if slug == "" {
			continue // a lift (home), not a room
		}
		if path, ok := slugs.Get(slug).(string); ok {
			add(roomAt(path))
		}
	}
	nodes := make([]mapsvg.Node, len(picked))
	var edges []mapsvg.Edge
	for i, r := range picked {
		_, n, _ := r.present(h, "", 0)
		nodes[i] = mapsvg.Node{Slug: r.slug, Title: r.title, X: r.x, Y: r.y, Count: n, Listed: r.listed}
		for _, d := range r.to {
			if seen[d.path] {
				edges = append(edges, mapsvg.Edge{From: r.slug, To: d.slug})
			}
		}
	}
	if p != nil {
		return mapsvg.Journey(nodes, wd.cloneS(trail), p.name+"'s journey")
	}
	return mapsvg.Map(nodes, edges)
}

// splitSep splits a journal entry on sep (strings.Split, but cheaper for
// the handful of fields an entry has).
func splitSep(s string) []string {
	var parts []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == sep[0] {
			parts = append(parts, s[start:i])
			start = i + 1
		}
	}
	return append(parts, s[start:])
}

// Text for gnoweb (§10). Everything a player or a room wrote is escaped
// before it reaches a page, by escape: for markdown text (html false) or
// for the attribute values of gnoweb's own tags (html true). It takes a
// native fast path for the common case, plain words, and does interpreted
// work only for text that needs it, because an interpreted loop costs
// about a thousand gas per byte here.
//
// Page text is built with "+" and never with strings.Join or a Builder:
// measured on this VM, Join costs some 30k gas per element.
//
// For markdown (Render's esc), inline punctuation is backslash-escaped (no
// links, images, emphasis, HTML, math, mentions or table cells), bidi and
// zero-width characters are dropped, and control characters and line
// separators become spaces. The result is one line of literal text
// wherever it is put, at the start of a line included. For an attribute
// (Render's attr, a gno-button label), & < > " ' become entities, and what
// the markdown case drops is dropped.
func escape(s string, html bool) string {
	// Character classes for markdown.MatchCharsetN (encoding in world.gno).
	// Local: a package-level constant sits in the package block, which
	// every transaction reads.
	const (
		letterLo uint64 = 0
		letterHi uint64 = 0x07fffffe07fffffe // 'A'..'Z', 'a'..'z'

		// Bytes that mean nothing to gnoweb's markdown inside a line:
		// letters, digits, space and , ; : ' " ? / = % - . + ^ { }. A text
		// that starts with a letter and has only these is printed as it is;
		// anything else (a leading digit, '-' or '#' could open a list or a
		// heading) takes the slow path.
		textLo uint64 = digitLo | 1<<' ' | 1<<'"' | 1<<'%' | 1<<'\'' | 1<<'+' | 1<<',' | 1<<'-' | 1<<'.' |
			1<<'/' | 1<<':' | 1<<';' | 1<<'=' | 1<<'?'
		textHi uint64 = letterHi | 1<<('^'-64) | 1<<('{'-64) | 1<<('}'-64)

		// After markdown.EscapeInline (which escapes '$', math, since gno
		// v1.9.0), the two bytes it leaves that still mean something to
		// gnoweb: '@' (mentions) and '|' (tables).
		inertHi uint64 = printHi &^ (1<<('@'-64) | 1<<('|'-64))

		// Printable ASCII but for the five bytes HTML attributes escape.
		attrLo uint64 = printLo &^ (1<<'"' | 1<<'&' | 1<<'\'' | 1<<'<' | 1<<'>')
	)
	if s == "" {
		return s
	}
	if html {
		if markdown.MatchCharsetN(s, attrLo, printHi, attrLo, printHi, 1, len(s)) {
			return s
		}
		s = markdown.StripBidiAndZeroWidth(s)
	} else {
		if markdown.MatchCharsetN(s, letterLo, letterHi, textLo, textHi, 1, len(s)) {
			return s
		}
		if markdown.MatchCharsetN(s, printLo, printHi, printLo, printHi, 1, len(s)) {
			s = markdown.EscapeInline(s)
			if markdown.MatchCharsetN(s, printLo, inertHi, printLo, inertHi, 1, len(s)) {
				return s
			}
		} else {
			s = markdown.EscapeInline(markdown.StripBidiAndZeroWidth(s))
		}
	}
	// The slow path: one pass over the runes of s. In markdown it
	// backslash-escapes '@' and '|' (s has been through
	// markdown.EscapeInline, which escapes the rest); in an attribute it
	// writes & < > " ' as
	// entities. Both drop U+061C, U+180E, U+200B-U+200F, U+202A-U+202E,
	// U+2060-U+2069 and U+FEFF (markdown.StripBidiAndZeroWidth leaves some
	// of them), and turn control characters and the line separators U+2028
	// and U+2029 into spaces, so the words either side of one stay apart.
	// Unchanged runs are copied by slicing, so the work is one comparison
	// per rune.
	out := ""
	start := 0
	for i, r := range s {
		rep := ""
		switch {
		case r < ' ' || (r >= 0x7f && r < 0xa0) || r == 0x2028 || r == 0x2029:
			rep = " "
		case r == 0x061c || r == 0x180e || (r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) ||
			(r >= 0x2060 && r <= 0x2069) || r == 0xfeff:
			// dropped: rep stays "" but the rune is cut
		case !html && (r == '@' || r == '|'):
			rep = "\\" + string(r)
		case html && r == '&':
			rep = "&amp;"
		case html && r == '<':
			rep = "&lt;"
		case html && r == '>':
			rep = "&gt;"
		case html && r == '"':
			rep = "&quot;"
		case html && r == '\'':
			rep = "&#39;"
		default:
			continue
		}
		// The length in UTF-8 of r as range decoded it (an invalid byte
		// decodes as U+FFFD from one byte, which never reaches the cases
		// above).
		n := 4
		switch {
		case r < 0x80:
			n = 1
		case r < 0x800:
			n = 2
		case r < 0x10000:
			n = 3
		}
		out += s[start:i] + rep
		start = i + n
	}
	if start == 0 {
		return s
	}
	return out + s[start:]
}

// svgURI turns an SVG into a data: URI gnoweb will show as an image.
//
// The design asked for base64, but base64 is an interpreted loop on this
// VM: about 3k gas per input byte, some 50M gas for one room scene. A
// percent-encoded URI ("data:image/svg+xml;charset=utf-8,...") is made by
// markdown.PercentEncodeURL, a native, except for '#' and '%', which it
// leaves as they are and which a data: URI must not hold ('#' would end
// it). So this finds those two bytes with markdown.MatchCharsetN, also
// native, galloping over clean stretches and bisecting the dirty one, and
// writes them as %23 and %25: some 30 native calls per '#', about 50k gas,
// where an interpreted scan would cost a thousand gas per byte. Bytes
// outside printable ASCII (titles in another script) stop the probe as
// well; their whole run is copied as it is and PercentEncodeURL encodes it.
// goldmark shows a data: image only after "data:image/svg+xml;", hence the
// charset parameter.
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

// itoa formats a count or a height, two digits at a time: strconv costs
// some 30k gas a call here. (pairs is local: a package-level constant is
// loaded by every transaction.)
func itoa(n int64) string {
	const pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"
	if n < 0 || n > 1e15 {
		return strconv.FormatInt(n, 10)
	}
	s := ""
	for n >= 100 {
		q := n / 100
		r := n - q*100
		s = pairs[2*r:2*r+2] + s
		n = q
	}
	if n >= 10 {
		return pairs[2*n:2*n+2] + s
	}
	return pairs[2*n+1:2*n+2] + s
}
