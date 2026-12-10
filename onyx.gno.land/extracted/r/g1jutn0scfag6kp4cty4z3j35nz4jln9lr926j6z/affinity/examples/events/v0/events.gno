// Package events is an event matchmaker on the affinity graph: attendees of
// one event get pairwise intro suggestions among attendees only, and what
// they declare after meeting lands in that event's own scope,
// "event:<id>:".
//
// It imports the canonical graph and runs a child graph over the "event:"
// prefix, so it owns every event scope (generation 1 accepts any scope;
// this graph hides what anybody wrote there) and reads the global graph
// live. An intro is somebody at the same event that your global ties also
// like, two mutual hops out, restricted to the attendee list, minus whoever
// you already declared something about at this event and whoever keeps you
// away, globally or here. Intros read the global weights as declared; the
// event scopes' own clusters and suggestions fade in a week (HalfLife).
//
// An organizer holds one live event at a time, may remove an attendee, and
// closes the event to free its slot: one account cannot use up the realm,
// and an event filled by strangers can be cleaned. When generation 1 is
// paused and its heir registered, anybody calls Reparent and this graph
// reads through the heir, its event scopes untouched.
//
// Private: nothing imports it, so a fix redeploys it in place. Map of the
// chain: ../../README.md.
package events

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v1"
)

const (
	// Prefix is the scope prefix this realm owns; an event writes Scope(id).
	Prefix = "event:"
	// MaxEvents, MaxAttendees and MaxIntros bound the realm and every call.
	MaxEvents    = 32
	MaxAttendees = 48
	MaxIntros    = 5
	// MaxID keeps "event:<id>:" within affinity.MaxScopeLen.
	MaxID = abi.MaxScopeLen - len(Prefix) - 1
	// MaxTitle bounds a title in bytes.
	MaxTitle = 64
	// HalfLife is a week at 3 s a block.
	HalfLife = 201600

	realmPath = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/examples/events/v0"
)

type event struct {
	id        string
	title     string
	organizer address
	attendees []address
}

var (
	g      = mustGraph()
	events []*event // in creation order
)

func mustGraph() *graph.Graph {
	gr, err := graph.NewChild(Prefix, gen1.Reader(), graph.Options{HalfLife: HalfLife})
	if err != nil {
		panic(err.Error())
	}
	return gr
}

func caller(cur realm) address {
	// audit current_guard: safe, cur is the crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	return cur.Previous().Address()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Scope is the scope event id writes.
func Scope(id string) string { return Prefix + id + ":" }

func validID(id string) bool {
	if len(id) == 0 || len(id) > MaxID {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

func find(id string) *event {
	for _, e := range events {
		if e.id == id {
			return e
		}
	}
	return nil
}

func mustFind(id string) *event {
	e := find(id)
	if e == nil {
		panic("no such event: " + id)
	}
	return e
}

func (e *event) attends(a address) bool {
	for _, x := range e.attendees {
		if x == a {
			return true
		}
	}
	return false
}

// Create opens an event, the caller its organizer and first attendee. id is
// a-z, 0-9 and '-', at most MaxID bytes. An organizer holds one live event
// at a time.
func Create(cur realm, id, title string) {
	a := caller(cur)
	if !validID(id) {
		panic("an event id is 1.." + strconv.Itoa(MaxID) + " of a-z 0-9 -")
	}
	if len(title) == 0 || len(title) > MaxTitle {
		panic("a title is 1.." + strconv.Itoa(MaxTitle) + " bytes")
	}
	if find(id) != nil {
		panic("event " + id + " exists")
	}
	for _, e := range events {
		if e.organizer == a {
			panic("you organize " + e.id + " already; Close it first")
		}
	}
	if len(events) >= MaxEvents {
		panic("this demo holds " + strconv.Itoa(MaxEvents) + " events")
	}
	events = append(events, &event{id: id, title: title, organizer: a, attendees: []address{a}})
	chain.Emit("EventCreated", "id", id, "organizer", a.String())
}

func mustOrganize(a address, e *event) {
	if e.organizer != a {
		panic("only the organizer of " + e.id + " may do this")
	}
}

// Close ends event id and frees its slot; organizer only. The ratings its
// attendees made stay in the graph, under the event's scope.
func Close(cur realm, id string) {
	a := caller(cur)
	e := mustFind(id)
	mustOrganize(a, e)
	// Fresh slices of the exact size release the old arrays and their
	// deposit (gnovet slice-inplace-remove).
	next := make([]*event, 0, len(events)-1)
	for _, x := range events {
		if x != e {
			next = append(next, x)
		}
	}
	events = next
	chain.Emit("EventClosed", "id", id)
}

// Remove takes who off event id's attendee list; organizer only, and not
// the organizer themselves.
func Remove(cur realm, id string, who address) {
	a := caller(cur)
	e := mustFind(id)
	mustOrganize(a, e)
	if who == e.organizer {
		panic("the organizer closes the event instead")
	}
	if !e.attends(who) {
		panic(who.String() + " does not attend " + id)
	}
	next := make([]address, 0, len(e.attendees)-1)
	for _, x := range e.attendees {
		if x != who {
			next = append(next, x)
		}
	}
	e.attendees = next
	chain.Emit("Removed", "id", id, "addr", who.String())
}

// Reparent moves this graph from generation 1, paused, onto the heir it
// registered, like examples/scoped: without it the global ties intros read,
// vetoes included, would leave with the migration. Anybody may call it;
// graph.Reparent checks the heir relation.
func Reparent(cur realm) {
	caller(cur)
	next, ok := gen1.HeirReader()
	if !ok {
		panic("generation 1 has no registered heir reader to move to")
	}
	must(g.Reparent(next))
	chain.Emit("Reparented", "heir", gen1.Heir())
}

// Attend adds the caller to event id.
func Attend(cur realm, id string) {
	a := caller(cur)
	e := mustFind(id)
	if e.attends(a) {
		panic("already attending")
	}
	if len(e.attendees) >= MaxAttendees {
		panic("event " + id + " is full")
	}
	e.attendees = append(e.attendees, a)
	chain.Emit("Attending", "id", id, "addr", a.String())
}

// Met declares the caller's affinity for to after meeting at event id, in
// that event's scope; both must attend. Zero removes it, negative keeps them
// out of each other's intros.
func Met(cur realm, id string, to address, weight int) {
	a := caller(cur)
	e := mustFind(id)
	if !e.attends(a) || !e.attends(to) {
		panic("both people must attend " + id)
	}
	_, err := g.Set(Scope(id), a, to, weight, runtime.ChainHeight())
	must(err)
}

// Intro is somebody at the event worth meeting.
type Intro struct {
	Addr address
	// Score sums, over a's global ties b who are tied to Addr, the
	// product of the two mutual affinities, divided by 100.
	Score int
	// Via is how many of a's ties led there.
	Via int
}

// Intros ranks attendees of event id that a should meet: at most MaxIntros.
// Bounded: a's 16 strongest global ties, each scanned once.
func Intros(id string, a address) []Intro {
	e := find(id)
	if e == nil || !e.attends(a) {
		return nil
	}
	return intros(g.View(), Scope(id), e.attendees, a)
}

func intros(r graph.View, scope string, attendees []address, a address) []Intro {
	here := map[address]bool{}
	for _, x := range attendees {
		here[x] = true
	}
	skip := map[address]bool{a: true}
	for _, s := range []string{scope, abi.Global} {
		for _, ed := range r.Out(s, a, 0) {
			if s == scope || ed.Weight < 0 {
				skip[ed.To] = true // declared here already, or kept away globally
			}
		}
	}
	score := map[address]int{}
	via := map[address]int{}
	var order []address
	for _, b := range r.Mutuals(abi.Global, a, graph.HopFanout) {
		for _, c := range r.Mutuals(abi.Global, b.Addr, 0) {
			if !here[c.Addr] || skip[c.Addr] {
				continue
			}
			if _, seen := via[c.Addr]; !seen {
				order = append(order, c.Addr)
			}
			score[c.Addr] += b.Score * c.Score / 100
			via[c.Addr]++
		}
	}
	out := make([]Intro, 0, len(order))
	for _, c := range order {
		if keepsAway(r, scope, c, a) {
			continue
		}
		out = append(out, Intro{Addr: c, Score: score[c], Via: via[c]})
	}
	sort.Sort(byIntro(out))
	if len(out) > MaxIntros {
		out = out[:MaxIntros]
	}
	return out
}

// keepsAway reports whether c keeps a away, here or globally.
func keepsAway(r graph.View, scope string, c, a address) bool {
	for _, s := range []string{scope, abi.Global} {
		if e, ok := r.Edge(s, c, a); ok && e.Weight < 0 {
			return true
		}
	}
	return false
}

type byIntro []Intro

func (s byIntro) Len() int      { return len(s) }
func (s byIntro) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byIntro) Less(i, j int) bool {
	if s[i].Score != s[j].Score {
		return s[i].Score > s[j].Score
	}
	if s[i].Via != s[j].Via {
		return s[i].Via > s[j].Via
	}
	return s[i].Addr < s[j].Addr
}

// Attendees is event id's attendee list, in arrival order.
func Attendees(id string) []address {
	if e := find(id); e != nil {
		return append([]address{}, e.attendees...)
	}
	return nil
}

// Reader is this realm's graph: generation 1 everywhere, its own event
// scopes.
func Reader() graph.View { return g.View() }

func selfURL() string { return strings.TrimPrefix(realmPath, "gno.land") }

func link(id string, a address) string {
	return md.Link(ui.AddrText(a), selfURL()+":"+id+"/"+a.String())
}

// Render: the event list, ":<id>" for one event, ":<id>/<address>" for the
// intros that attendee should get.
func Render(path string) string {
	req := realmpath.Parse(path)
	if req.Path == "" {
		return renderHome()
	}
	id, who, _ := strings.Cut(req.Path, "/")
	e := find(id)
	if e == nil {
		return md.H1("Not found") + "No such event: " + ui.Inline(id) + "\n"
	}
	if who == "" {
		return renderEvent(e)
	}
	a := address(who)
	if !graph.ValidAddress(a) || !e.attends(a) {
		return md.H1("Not found") + ui.Inline(who) + " does not attend " + ui.Inline(id) + "\n"
	}
	out := md.H1("Who to meet at "+ui.Inline(e.title)) + "For " + ui.Addr(a) +
		": attendees your global ties like too, whom you have not rated here yet.\n\n"
	list := intros(g.View(), Scope(e.id), e.attendees, a)
	if len(list) == 0 {
		return out + "No intro yet: your global ties know nobody else here.\n"
	}
	t := ui.NewTable("attendee", "score", "through")
	for _, in := range list {
		t.Row(link(e.id, in.Addr), strconv.Itoa(in.Score), strconv.Itoa(in.Via)+" of your ties")
	}
	return out + t.String() + "\n" +
		ui.Action("I met someone", "Met", "id", e.id, "to", "", "weight", "50") + "\n"
}

func renderHome() string {
	out := md.H1("Event matchmaker") +
		"Attendees of an event get intros among attendees only, from their global ties, and rate " +
		"whom they met in the event's own scope, " + md.InlineCode(Prefix+"<id>:") + ".\n\n" +
		ui.Action("Create an event", "Create", "id", "", "title", "") + "\n\n"
	if len(events) == 0 {
		return out + "No event yet.\n"
	}
	t := ui.NewTable("event", "title", "attendees", "organizer")
	for _, e := range events {
		t.Row(md.Link(e.id, selfURL()+":"+e.id), ui.Cell(e.title), strconv.Itoa(len(e.attendees)), ui.Addr(e.organizer))
	}
	return out + t.String()
}

func renderEvent(e *event) string {
	scope := Scope(e.id)
	out := md.H1(ui.Inline(e.title)) + "Scope " + md.InlineCode(scope) + ", organized by " +
		ui.Addr(e.organizer) + ", " + strconv.Itoa(len(e.attendees)) + " of " +
		strconv.Itoa(MaxAttendees) + " attending.\n\n" +
		ui.Action("Attend", "Attend", "id", e.id) + " · " +
		ui.Action("I met someone", "Met", "id", e.id, "to", "", "weight", "50") + "\n\n"
	out += md.H2("Attendees") + "Open one for their intros.\n\n"
	names := make([]string, 0, len(e.attendees))
	for _, a := range e.attendees {
		names = append(names, link(e.id, a))
	}
	out += md.BulletList(names)
	t := ui.NewTable("met and liked each other", "mutual")
	rows := 0
	for _, a := range e.attendees {
		for _, m := range g.Mutuals(scope, a, 0) {
			// Still attending: a removed attendee's ratings stay in the graph.
			if a < m.Addr && e.attends(m.Addr) {
				t.Row(ui.Addr(a)+" and "+ui.Addr(m.Addr), strconv.Itoa(m.Score))
				rows++
			}
		}
	}
	out += md.H2("Pairs made here")
	if rows == 0 {
		return out + "No pair yet: rate whom you met with " + md.InlineCode("Met") + ".\n"
	}
	return out + t.String()
}
