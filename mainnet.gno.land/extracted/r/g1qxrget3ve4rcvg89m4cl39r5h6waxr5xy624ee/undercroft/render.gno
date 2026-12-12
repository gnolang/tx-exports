package undercroft

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/foreign/v0"

	"gno.land/p/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/atlas"
)

// Render serves the Undercroft to gnoweb. Paths:
//
//	""               the survey: map, how to play, recent news
//	"room/<id>"      one room, with its live description and actions
//	"player/<addr>"  an explorer's lantern log
//	"ledger"         explorers and diggers
//	"items"          everything rooms can mint
//	"dig"            how to dig your own room
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "room/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "room/"))
		if err != nil || id < 0 || id >= len(rooms) {
			return "# No such room\n\n[Back to the survey](" + realmLink("") + ")"
		}
		return renderRoom(rooms[id])
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	case path == "ledger":
		return renderLedger()
	case path == "items":
		return renderItems()
	case path == "dig":
		return renderDig()
	}
	return "# Lost in the dark\n\n[Back to the survey](" + realmLink("") + ")"
}

func realmLink(sub string) string {
	p := strings.TrimPrefix(selfPath, "gno.land")
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func nav() string {
	return "[Survey](" + realmLink("") + ") · [Ledger](" + realmLink("ledger") + ") · [Items](" + realmLink("items") +
		") · [Dig a room](" + realmLink("dig") + ")\n\n"
}

func cells() []atlas.Cell {
	out := make([]atlas.Cell, 0, len(rooms))
	for _, r := range rooms {
		out = append(out, r.cell())
	}
	return out
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Undercroft\n\n")
	b.WriteString("*A dungeon beneath the tavern. Every room is a realm someone else wrote.*\n\n")
	b.WriteString(nav())
	b.WriteString(atlas.SurveyImage("Survey of the Undercroft", cells(), atlas.Origin, false) + "\n\n")
	living, chambers := 0, 0
	for _, r := range rooms {
		switch r.kind {
		case KindLiving:
			living++
		case KindChamber:
			chambers++
		}
	}
	b.WriteString("**" + strconv.Itoa(len(rooms)) + "** rooms (" + strconv.Itoa(living) + " living realms, " +
		strconv.Itoa(chambers) + " carved chambers) · **" + strconv.Itoa(players.Size()) + "** explorers · **" +
		strconv.Itoa(items.Size()) + "** kinds of items\n\n")

	b.WriteString("## Play from this page\n\n")
	b.WriteString("<gno-button href=\"" + txlink.Call("Enter") + "\" label=\"Climb down the hatch\" />\n\n")
	b.WriteString("<gno-form exec=\"Walk\">\n  <gno-input name=\"route\" placeholder=\"a route, e.g. e or 2e n\" />\n</gno-form>\n\n")
	b.WriteString("Every move is a transaction. Rooms are other people's code: they can greet you, hand you items, " +
		"or refuse you at the door. [Return](" + txlink.Call("Return") + ") always brings you back here, no room code involved.\n\n")

	b.WriteString("## Rooms\n\n| # | Room | Where | Kind | Dug by | Visitors |\n|---|---|---|---|---|---|\n")
	for _, r := range rooms {
		b.WriteString("| " + strconv.Itoa(r.id) + " | [" + md(r.name) + "](" + realmLink("room/"+strconv.Itoa(r.id)) + ") | " +
			r.pos.String() + " | " + r.kindName() + " | " + md(handleOf(r.owner)) + " | " + strconv.Itoa(r.visitors) + " |\n")
	}
	b.WriteString("\n## Lately, below\n\n")
	evs := recentEvents(10)
	if len(evs) == 0 {
		b.WriteString("_Quiet. Nobody has come down yet._\n")
	}
	for _, e := range evs {
		b.WriteString("- `" + strconv.FormatInt(e.height, 10) + "` " + md(stripBold(e.text)) + "\n")
	}
	return b.String()
}

func renderRoom(r *roomRec) string {
	var b strings.Builder
	b.WriteString("# " + md(r.name) + "\n\n")
	b.WriteString(nav())
	b.WriteString("Room **#" + strconv.Itoa(r.id) + "** at " + r.pos.String() + " · " + r.kindName() + " · dug by " +
		md(handleOf(r.owner)) + " (`" + r.owner.String() + "`)")
	if r.path != "" {
		b.WriteString(" · code: [" + r.path + "](" + strings.TrimPrefix(r.path, "gno.land") + "$source)")
	}
	b.WriteString("\n\n")
	if r.blurb != "" {
		b.WriteString("*" + md(r.blurb) + "*\n\n")
	}
	if r.sealed {
		b.WriteString("> [!CAUTION]\n> Sealed by the warden. " + md(r.sealWhy) + "\n")
		return b.String()
	}

	// what an unnamed visitor would see right now, sandboxed: this markdown
	// was written by the room's author, not by the Undercroft
	text := ghostLook(r)
	b.WriteString(foreign.ForeignWithLabel("Written by "+handleOf(r.owner), text) + "\n\n")

	b.WriteString("## Go\n\n")
	for _, d := range atlas.Dirs {
		n := roomAt(r.pos.Step(d))
		if n == nil || n.sealed {
			continue
		}
		b.WriteString("- " + d.String() + " to [" + md(n.name) + "](" + realmLink("room/"+strconv.Itoa(n.id)) +
			") — [step " + d.String() + "](" + txlink.Call("Go", "dir", d.Letter()) + ")\n")
	}
	if verbs := hintsOf(r); len(verbs) > 0 {
		b.WriteString("\n## Things to try here\n\n")
		for _, vb := range verbs {
			b.WriteString("- [" + md(vb) + "](" + txlink.Call("Do", "verb", vb, "arg", "") + ")\n")
		}
	}
	if _, ok := r.impl.(Actor); ok {
		b.WriteString("\n<gno-form exec=\"Do\">\n  <gno-input name=\"verb\" placeholder=\"verb, e.g. pull\" />\n" +
			"  <gno-input name=\"arg\" placeholder=\"anything after it (optional)\" />\n</gno-form>\n")
	}
	if len(r.items) > 0 {
		b.WriteString("\n## Minted here\n\n")
		for _, id := range r.items {
			it := items.Get(id).(*itemRec)
			b.WriteString("- " + it.glyph + " **" + md(it.name) + "** — " + md(it.about) + " (`" + it.id + "`, " +
				strconv.Itoa(it.minted) + " minted)\n")
		}
	}
	b.WriteString("\n" + strconv.Itoa(r.visitors) + " explorers have been here, " + strconv.Itoa(r.visits) + " visits in all.\n")
	return b.String()
}

func hintsOf(r *roomRec) []string {
	h, ok := r.impl.(Hints)
	if !ok {
		return nil
	}
	busy = true
	vs := h.Verbs()
	busy = false
	var out []string
	for _, v := range vs {
		if len(out) == 8 {
			break
		}
		if c := cleanLine(v, 24, ""); c != "" {
			out = append(out, c)
		}
	}
	return out
}

func renderPlayer(addr string) string {
	p := getPlayer(address(addr))
	if p == nil {
		return "# Nobody by that name\n\nThis address has not climbed down yet.\n\n" + nav()
	}
	var b strings.Builder
	b.WriteString("# " + md(p.handle) + "\n\n" + nav())
	here := rooms[p.at]
	b.WriteString("Standing in [" + md(here.name) + "](" + realmLink("room/"+strconv.Itoa(here.id)) + ") · explored **" +
		strconv.Itoa(p.explored()) + "** of " + strconv.Itoa(len(rooms)) + " rooms · " + strconv.Itoa(p.steps) + " steps\n\n")
	b.WriteString(atlas.SurveyImage("Where "+p.handle+" stands", cells(), here.pos, true) + "\n\n")
	b.WriteString("## Pack\n\n")
	if len(p.inv) == 0 {
		b.WriteString("_Empty._\n")
	}
	for _, st := range p.inv {
		name := md(st.id)
		if it := items.Get(st.id); it != nil {
			name = it.(*itemRec).glyph + " " + md(it.(*itemRec).name)
		}
		b.WriteString("- " + name + " × " + strconv.Itoa(st.n) + "\n")
	}
	b.WriteString("\n## Lantern log\n\n")
	for _, l := range p.notes() {
		b.WriteString("- " + md(l) + "\n")
	}
	return b.String()
}

func renderLedger() string {
	var b strings.Builder
	b.WriteString("# Ledger\n\n" + nav())
	b.WriteString("## Explorers\n\n| | Explorer | Rooms found | Steps |\n|---|---|---|---|\n")
	for i, p := range topExplorers(10) {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + md(p.handle) + "](" + realmLink("player/"+p.addr.String()) + ") | " +
			strconv.Itoa(p.explored()) + " | " + strconv.Itoa(p.steps) + " |\n")
	}
	b.WriteString("\n## Most visited rooms\n\n| | Room | Dug by | Visitors |\n|---|---|---|---|\n")
	for i, r := range topRooms(10) {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + md(r.name) + "](" + realmLink("room/"+strconv.Itoa(r.id)) + ") | " +
			md(handleOf(r.owner)) + " | " + strconv.Itoa(r.visitors) + " |\n")
	}
	return b.String()
}

func renderItems() string {
	var b strings.Builder
	b.WriteString("# Items\n\n" + nav() + "Each item is minted by exactly one room and namespaced by its realm path. " +
		"Rooms written by other people can ask for it at the door.\n\n| | Item | From | Minted |\n|---|---|---|---|\n")
	items.Iterate("", "", func(_ string, v any) bool {
		it := v.(*itemRec)
		r := rooms[it.room]
		b.WriteString("| " + it.glyph + " | **" + md(it.name) + "** — " + md(it.about) + " | [" + md(r.name) + "](" +
			realmLink("room/"+strconv.Itoa(r.id)) + ") | " + strconv.Itoa(it.minted) + " |\n")
		return false
	})
	return b.String()
}

func renderDig() string {
	var b strings.Builder
	b.WriteString("# Dig a room\n\n" + nav())
	b.WriteString("A room is a realm. Deploy one and it joins the map for everyone. Pick a free cell next to an " +
		"existing room:\n\n")
	free := frontier()
	shown := 0
	for _, p := range free {
		if shown == 24 {
			b.WriteString("…")
			break
		}
		b.WriteString("`" + strconv.Itoa(p.X) + "," + strconv.Itoa(p.Y) + "` ")
		shown++
	}
	b.WriteString("\n\n### A living room (code)\n\n")
	b.WriteString("```go\npackage myroom\n\nimport \"" + selfPath + "\"\n\ntype room struct{ knocks int }\n\n" +
		"func (r *room) Look(v *undercroft.Visit) string {\n\tr.knocks++\n" +
		"\treturn \"A small room. \" + v.Handle() + \" is visitor number \" + itoa(r.knocks) + \".\"\n}\n\n" +
		"func init(cur realm) {\n\tundercroft.Dig(cross(cur), 1, 1, \"My Room\", \"One line about it.\", &room{})\n}\n```\n\n")
	b.WriteString("Add `Act(v, verb, arg)` for verbs, `Admit(v)` to guard the door, `Verbs()` for hints, and " +
		"`DefineItem` + `v.Give` to mint things. Full guide in the repository README.\n\n")
	b.WriteString("### A chamber (no code)\n\n<gno-form exec=\"Carve\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n" +
		"  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n  <gno-input name=\"name\" placeholder=\"chamber name\" />\n" +
		"  <gno-textarea name=\"text\" placeholder=\"what visitors see\" rows=\"4\" />\n</gno-form>\n")
	return b.String()
}

// frontier lists empty in-bounds cells that touch a dug room.
func frontier() []atlas.Pos {
	seen := map[string]bool{}
	var out []atlas.Pos
	for _, r := range rooms {
		for _, d := range atlas.Dirs {
			n := r.pos.Step(d)
			k := n.Key()
			if !n.In() || seen[k] || byPos.Has(k) {
				continue
			}
			seen[k] = true
			out = append(out, n)
		}
	}
	return out
}

func topExplorers(n int) []*player {
	var top []*player
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*player)
		i := len(top)
		for i > 0 && (top[i-1].explored() < p.explored() ||
			(top[i-1].explored() == p.explored() && top[i-1].steps < p.steps)) {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = p
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

func topRooms(n int) []*roomRec {
	var top []*roomRec
	for _, r := range rooms {
		if r.kind == KindHouse {
			continue
		}
		i := len(top)
		for i > 0 && top[i-1].visitors < r.visitors {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = r
			if len(top) > n {
				top = top[:n]
			}
		}
	}
	return top
}

func stripBold(s string) string { return strings.ReplaceAll(s, "**", "") }

// ghostLook is what an unnamed passer-by would see in r right now. Nothing a
// ghost changes is saved: this only ever runs in queries and renders.
func ghostLook(r *roomRec) string {
	ghost := newPlayer(address(""))
	ghost.handle = "a passer-by"
	v := newVisit(r, ghost, "")
	busy = true
	text := r.impl.Look(v)
	busy = false
	v.end()
	if r.kind == KindChamber {
		text = proseOnly(text)
	}
	return text
}
