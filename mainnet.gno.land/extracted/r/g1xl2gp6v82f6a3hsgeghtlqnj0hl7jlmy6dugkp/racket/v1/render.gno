package racket

import (
	"encoding/base64"
	"strconv"
	"strings"

	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1xl2gp6v82f6a3hsgeghtlqnj0hl7jlmy6dugkp/racket/marble/v1"
)

const (
	homeRooms  = 4   // how many rooms the main page rolls through
	roomHeight = 750 // one room in the picture, in tenths of a unit
	segmentMS  = 40  // how long the marble takes over each segment of its path
)

// Render shows the run at "" and a single room at "room/<id>".
func Render(path string) string {
	if path == "" {
		return home()
	}
	if rest, ok := strings.CutPrefix(path, "room/"); ok {
		id, err := strconv.Atoi(rest)
		if err != nil || itoa(id) != rest {
			return "That is not a room number. [Back to the run](" + realmPath() + ")"
		}
		return roomPage(id)
	}
	return "There is nothing at that address. [Back to the run](" + realmPath() + ")"
}

func home() string {
	out := "# Racket\n\n" +
		"One endless marble run, built one room at a time by strangers. Every room has three bells. " +
		"Draw ramps that steer the marble into all three, and the chain rolls it through to check. " +
		"If it works, your room joins the run for good.\n\n" +
		"**[Build the next room, with sound](" + webLink() + ")**\n\n"
	if tip == 0 {
		out += "**The run is empty.** Be the first to build a room.\n\n"
	} else {
		out += runView(tip) + "\n"
	}
	out += "Rooms built: **" + itoa(rooms.Size()-1) + "**. Builders: **" + itoa(builders.Size()) + "**.\n\n" +
		howToBuild()
	return out
}

func howToBuild() string {
	return "## Build the next room\n\n" +
		"Draw the ramps in the [web builder](" + webLink() + "), which previews the marble with the same physics " +
		"the chain runs, or call `Build(parent, layout, ramps)` on this realm yourself. " +
		"Anyone can build under any room, so every room is a place to branch.\n\n" +
		"- The parent room and the layout (0, 1 or 2) decide where the three bells hang. `Bells(parent, layout)` lists them.\n" +
		"- 1 to 6 ramps, each `x1,y1,x2,y2,k`: x 0 to 100, y 10 to 68, length 8 to 60, " +
		"k 0 for wood or 1 for a spring.\n" +
		"- Write them as `12,20,60,30,0;40,50,80,44,1;...`, with no spaces and no trailing `;`.\n" +
		"- The marble must ring all three bells and leave through the bottom within " + itoa(marble.MaxSteps) + " steps, " +
		"never through the top.\n" +
		"- The run follows the branch that has passed the marble through the most hands: " +
		"a room scores one more than its parent when someone else built it. One person with many wallets can raise a score; no money follows from it.\n"
}

func roomPage(id int) string {
	r := getRoom(id)
	if r == nil {
		return "There is no room " + itoa(id) + " yet. [Back to the run](" + realmPath() + ")"
	}
	if id == 0 {
		return "# Room 0, the drop\n\nEvery run starts here: no bells, no ramps and no builder, " +
			"only a marble held still above the first room.\n\n" +
			"Built on it: " + links(r.Children) + "\n\n[Back to the run](" + realmPath() + ")\n"
	}
	return "# Room " + itoa(id) + "\n\n" +
		"Built by " + who(r.Builder) + " on top of " + link(r.Parent) + ". " +
		"Depth " + itoa(r.Depth) + ", score " + itoa(r.Score) + "; " +
		"the marble took " + itoa(r.Steps) + " steps to cross it.\n\n" +
		"Bells: layout " + itoa(r.Layout) + ". Solved with " + rampCount(r) + ": `" + r.Ramps + "`\n\n" +
		"Built on it: " + links(r.Children) + "\n\n" +
		"## The run ending here\n\n" + runView(id) +
		"\n[Build on this room](" + webLink() + "&room=" + itoa(id) + ") or [see the main run](" + realmPath() + ")\n"
}

// runView is the picture and list of the last rooms of the run that ends at room id (not the drop).
func runView(id int) string {
	var newest []*Room
	for r := getRoom(id); r != nil && r.ID != 0 && len(newest) < homeRooms; r = getRoom(r.Parent) {
		newest = append(newest, r)
	}
	oldest := make([]*Room, len(newest))
	var list string
	for i, r := range newest {
		oldest[len(newest)-1-i] = r
		list += "- " + link(r.ID) + " by " + who(r.Builder) + ", " +
			rampCount(r) + ", score " + itoa(r.Score) + "\n"
	}
	return picture(oldest) + "\n\n" + list
}

// picture draws rooms (oldest first) as a stack, with the marble rolling down through them all.
func picture(run []*Room) string {
	height := itoa(len(run) * roomHeight)
	var svg, path strings.Builder
	svg.WriteString("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1000 " + height + "' width='360'>" +
		"<rect width='1000' height='" + height + "' fill='#f6efe0'/>")

	entry := getRoom(run[0].Parent).Exit
	path.WriteString("M" + itoa(marble.Tenths(entry.X)) + " " + itoa(marble.Tenths(entry.Y)))
	segments := 0
	for i, r := range run {
		top := i * roomHeight
		if i > 0 {
			svg.WriteString("<path d='M0 " + itoa(top) + "H1000' stroke='#3b2f1e' stroke-opacity='.2' stroke-width='3' stroke-dasharray='10 12'/>")
		}
		svg.WriteString("<text x='16' y='" + itoa(top+44) + "' font-family='monospace' font-size='30' fill='#3b2f1e' fill-opacity='.45'>#" + itoa(r.ID) + "</text>")
		for _, b := range marble.Bells(r.Parent, r.Layout) {
			svg.WriteString(bellSVG(b, top))
		}
		ramps, _ := marble.ParseRamps(r.Ramps) // stored rooms were checked when built
		for _, p := range ramps {
			svg.WriteString(rampSVG(p, top, hue(r.Builder)))
		}
		path.WriteString(r.Path)
		segments += r.Steps/5 + 1 // the path has a segment for every fifth step and the exit
	}

	// One equal slice of time per segment: calcMode linear gives each its share.
	svg.WriteString("<g><circle r='30' fill='#2b2118'/><circle cx='-9' cy='-10' r='8' fill='#fff' fill-opacity='.4'/>" +
		"<animateMotion path='" + path.String() + "' dur='" + itoa(segments*segmentMS) + "ms' repeatCount='indefinite' calcMode='linear'/></g></svg>")
	return "![The marble rolling through the last rooms of the run](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg.String())) + ")"
}

// rampSVG draws a ramp in its builder's colour; a spring is thicker and striped like a coil.
func rampSVG(p marble.Ramp, top int, color string) string {
	line := "<line x1='" + itoa(p.X1*10) + "' y1='" + itoa(p.Y1*10+top) + "' x2='" + itoa(p.X2*10) + "' y2='" + itoa(p.Y2*10+top) + "' stroke-linecap='round'"
	if !p.Spring {
		return line + " stroke='" + color + "' stroke-width='12'/>"
	}
	return line + " stroke='" + color + "' stroke-width='20'/>" +
		line + " stroke='#f6efe0' stroke-width='8' stroke-dasharray='6 12'/>"
}

// bellSVG draws a brass bell whose middle is where the marble rings it.
func bellSVG(b marble.Point, top int) string {
	return "<path d='M" + itoa(b.X*10) + " " + itoa(b.Y*10+top-36) + "q22 0 24 34 1 18 12 26h-72q11-8 12-26 2-34 24-34z' fill='#e0a526' stroke='#2b2118' stroke-width='5' stroke-linejoin='round'/>" +
		"<circle cx='" + itoa(b.X*10) + "' cy='" + itoa(b.Y*10+top+31) + "' r='8' fill='#2b2118'/>"
}

// rampCount is how many ramps a room needed: fewer is more impressive.
func rampCount(r *Room) string {
	n := strings.Count(r.Ramps, ";") + 1
	if n == 1 {
		return "1 ramp"
	}
	return itoa(n) + " ramps"
}

// hue gives every builder a colour of their own, from their address.
func hue(a address) string {
	h := 0
	for _, c := range []byte(string(a)) {
		h = (h*31 + int(c)) % 360
	}
	return "hsl(" + itoa(h) + ",55%,40%)"
}

// who links a builder's page, with the address shortened.
func who(a address) string {
	s := string(a)
	if len(s) < 12 {
		return "nobody"
	}
	return "[" + s[:7] + "…" + s[len(s)-4:] + "](/u/" + s + ")"
}

func link(id int) string {
	return "[room " + itoa(id) + "](" + realmPath() + ":room/" + itoa(id) + ")"
}

func links(ids []int) string {
	if len(ids) == 0 {
		return "nothing yet"
	}
	parts := make([]string, len(ids))
	for i, id := range ids {
		parts[i] = link(id)
	}
	return strings.Join(parts, ", ")
}

// webLink opens the web builder on the chain this realm lives on.
func webLink() string { return WebURL + "/?chain=" + runtime.ChainID() }

// realmPath is this realm's address on gnoweb, whichever address it was deployed at.
func realmPath() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}
