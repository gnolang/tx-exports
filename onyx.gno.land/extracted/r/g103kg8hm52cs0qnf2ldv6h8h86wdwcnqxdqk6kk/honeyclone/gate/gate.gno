// Package gate is an example: the entry desk of a hackathon. It asks the
// alerts realm before it accepts a project, and again each time a judge looks.
package gate

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g103kg8hm52cs0qnf2ldv6h8h86wdwcnqxdqk6kk/honeyclone/witness"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g103kg8hm52cs0qnf2ldv6h8h86wdwcnqxdqk6kk/honeyclone/alerts"
)

type desk struct {
	circles string
	trees   []string
}

var desks = avl.NewTree() // owner:name -> *desk

// OpenDesk chooses, forever, the circles this event believes.
func OpenDesk(cur realm, name, circles string) string {
	me := user(cur)
	must(len(name) >= 3 && len(name) <= 32 && len(circles) <= 600, "wrong length")
	for i := 0; i < len(name); i++ {
		c := name[i]
		must(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-', "a name has letters a-z, digits or dashes")
	}
	for _, c := range strings.Split(circles, ",") {
		must(alerts.HasCircle(c), "no such circle")
	}
	id := me + ":" + name
	must(!desks.Has(id), "you already have this desk")
	desks.Set(id, &desk{circles: circles})
	return id
}

// Submit accepts a version of code unless a circle has an alert about it.
func Submit(cur realm, id, tree string) {
	user(cur)
	d := find(id)
	must(witness.IsHex(tree, 40) || witness.IsHex(tree, 64), "wrong code fingerprint")
	must(len(d.trees) < 500, "this desk is full")
	must(!alerts.Blocked(d.circles, tree), "blocked: a circle has an alert about this code")
	for _, t := range d.trees {
		must(t != tree, "already submitted")
	}
	d.trees = append(d.trees, tree)
}

// Projects lists the accepted code as JSON. An alert raised after the
// submission appears here at once.
func Projects(id string) string {
	d := find(id)
	out := []string{}
	for _, t := range d.trees {
		out = append(out, `{"tree":"`+t+`","blocked":`+strconv.FormatBool(alerts.Blocked(d.circles, t))+`}`)
	}
	return "[" + strings.Join(out, ",") + "]"
}

func Render(path string) string {
	if !desks.Has(path) {
		return "# Entry desks\n\nDesks: " + strconv.Itoa(desks.Size()) + "\n"
	}
	d := find(path)
	out := "# Projects\n\n| Code | Before you open it |\n| --- | --- |\n"
	for _, t := range d.trees {
		s := "no alert, stay in the room"
		if alerts.Blocked(d.circles, t) {
			s = "**BLOCKED**"
		}
		out += "| `" + t[:12] + "` | " + s + " |\n"
	}
	return out
}

func find(id string) *desk {
	must(desks.Has(id), "no such desk")
	return desks.Get(id).(*desk)
}

func user(cur realm) string {
	must(cur.IsCurrent() && cur.Previous().IsUserCall(), "call directly from a wallet")
	must(len(unsafe.OriginSend()) == 0, "this action takes no coins")
	return cur.Previous().Address().String()
}

func must(ok bool, why string) {
	if !ok {
		panic(why)
	}
}
