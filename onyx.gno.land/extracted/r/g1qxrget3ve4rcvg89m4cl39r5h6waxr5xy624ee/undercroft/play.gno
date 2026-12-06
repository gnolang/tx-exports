package undercroft

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/atlas"
)

// Enter climbs down the hatch. New visitors start at the Trapdoor; returning
// visitors look around wherever they are. Returns the scene in markdown.
func Enter(cur realm) string {
	p := mustUser(cur)
	r := rooms[p.at]
	if r.sealed {
		p.at = 0
		r = rooms[0]
	}
	return arrive(p, r, "")
}

// Go takes one step: "n", "east", "S"... The room you step into may refuse
// you (a Gate). Returns the scene.
func Go(cur realm, dir string) string {
	p := mustUser(cur)
	d, ok := atlas.ParseDir(dir)
	if !ok {
		panic("undercroft: unknown direction " + strconv.Quote(dir) + " (try n, e, s, w)")
	}
	r, msg, said := step(p, d)
	if r == nil {
		return refuse(p, msg)
	}
	return arrive(p, r, "", said...)
}

// Walk follows a route like "nnee" or "3n2e" (at most MaxWalk steps) and
// stops at the first wall or locked door. Every room on the way is looked at.
func Walk(cur realm, route string) string {
	p := mustUser(cur)
	dirs, err := atlas.ParsePath(route, MaxWalk)
	if err != "" {
		panic("undercroft: " + err)
	}
	var passed []string
	var last *roomRec
	for i, d := range dirs {
		r, msg, said := step(p, d)
		if r == nil {
			if last == nil {
				return refuse(p, msg)
			}
			out := ""
			if len(passed) > 1 {
				out = "_Passed through " + strings.Join(passed[:len(passed)-1], " → ") + "._\n\n"
			}
			out += "You stop in **" + md(last.name) + "**. " + msg
			return refuse(p, out)
		}
		if i == len(dirs)-1 {
			out := arrive(p, r, "", said...)
			if len(passed) > 0 {
				out = "_Passed through " + strings.Join(passed, " → ") + "._\n\n" + out
				p.scene = out
			}
			return out
		}
		look(p, r, "") // rooms on the way still see you pass
		passed = append(passed, md(r.name))
		last = r
	}
	return p.scene
}

// Do performs a custom verb in the current room ("pull", "lever").
func Do(cur realm, verb, arg string) string {
	p := mustUser(cur)
	verb = cleanVerb(verb)
	arg = cleanLine(arg, 120, "")
	r := rooms[p.at]
	if verb == "look" {
		return arrive(p, r, "")
	}
	return act(p, r, verb, arg, "")
}

// Use offers an item you carry to the current room.
func Use(cur realm, item string) string {
	p := mustUser(cur)
	if p.count(item) == 0 {
		panic("undercroft: you are not carrying " + item)
	}
	return act(p, rooms[p.at], "use", item, item)
}

// Return climbs straight back to the Trapdoor. It never runs any room's
// code, so no broken room can trap you.
func Return(cur realm) string {
	p := mustUser(cur)
	p.at = 0
	return arrive(p, rooms[0], "")
}

// SetHandle changes your display name.
func SetHandle(cur realm, handle string) {
	p := mustUser(cur)
	p.handle = cleanHandle(handle)
	p.note("You are now known as " + p.handle + ".")
}

// ---- internals ----

func mustUser(cur realm) *player {
	assertNotBusy()
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("undercroft: explorers are people, not code")
	}
	addr := caller.Address()
	p := getPlayer(addr)
	if p == nil {
		p = newPlayer(addr)
		players.Set(addr.String(), p)
		remember(p.handle + " climbed down the hatch")
		chain.Emit("Joined", "player", addr.String())
	}
	return p
}

// step resolves one move. It returns the room entered and anything its Gate
// said while letting you in, or nil and a reason.
func step(p *player, d atlas.Dir) (*roomRec, string, []string) {
	here := rooms[p.at]
	dest := roomAt(here.pos.Step(d))
	if dest == nil {
		return nil, "Solid rock to the " + d.String() + ". Nobody has dug there yet — you could.", nil
	}
	if dest.sealed {
		return nil, "The way " + d.String() + " into " + md(dest.name) + " is sealed by the warden.", nil
	}
	var said []string
	if g, ok := dest.impl.(Gate); ok {
		v := newVisit(dest, p, "")
		busy = true
		admitted, reason := g.Admit(v)
		busy = false
		said = v.end()
		if !admitted {
			msg := "**" + md(dest.name) + "** will not let you in."
			if reason = cleanLine(reason, MaxSayLen, ""); reason != "" {
				msg += " " + md(reason)
			}
			return nil, joinSaid(msg, said), nil
		}
	}
	p.at = dest.id
	p.steps++
	return dest, "", said
}

// look records a visit and runs the room's Look. Returns its text and lines.
func look(p *player, r *roomRec, offered string) (string, []string) {
	n := p.visitsTo(r.id)
	if n == 0 {
		r.visitors++
		if r.id != 0 {
			remember(p.handle + " found **" + r.name + "**")
		}
	}
	p.visit(r.id)
	r.visits++
	v := newVisit(r, p, offered)
	busy = true
	text := r.impl.Look(v)
	busy = false
	said := v.end()
	if r.kind == KindChamber {
		text = proseOnly(text)
	}
	chain.Emit("Entered", "player", p.addr.String(), "room", strconv.Itoa(r.id))
	return text, said
}

func arrive(p *player, r *roomRec, offered string, gate ...string) string {
	text, said := look(p, r, offered)
	said = append(gate, said...)
	p.note("Entered " + r.name)
	out := scene(r, text, said)
	p.scene = out
	return out
}

func act(p *player, r *roomRec, verb, arg, offered string) string {
	a, ok := r.impl.(Actor)
	if !ok {
		out := "Nothing in **" + md(r.name) + "** answers to “" + md(verb) + "”."
		p.scene = out
		return out
	}
	v := newVisit(r, p, offered)
	busy = true
	reply := a.Act(v, verb, arg)
	busy = false
	said := v.end()
	p.note("Tried “" + verb + "” in " + r.name)
	chain.Emit("Acted", "player", p.addr.String(), "room", strconv.Itoa(r.id), "verb", verb)
	out := "## " + md(r.name) + "\n\n" + joinSaid(reply, said)
	p.scene = out
	return out
}

func refuse(p *player, msg string) string {
	p.scene = msg
	return msg
}

// scene composes what a visitor reads on arrival.
func scene(r *roomRec, text string, said []string) string {
	var b strings.Builder
	b.WriteString("## " + md(r.name) + "\n\n")
	b.WriteString(joinSaid(text, said))
	b.WriteString("\n\n_Exits: " + exits(r) + "_")
	return b.String()
}

func joinSaid(text string, said []string) string {
	for _, l := range said {
		text += "\n\n> " + md(l)
	}
	return text
}

// exits lists the directions with a dug neighbour.
func exits(r *roomRec) string {
	var out []string
	for _, d := range atlas.Dirs {
		if n := roomAt(r.pos.Step(d)); n != nil && !n.sealed {
			out = append(out, d.String())
		}
	}
	if len(out) == 0 {
		return "none yet"
	}
	return strings.Join(out, ", ")
}
