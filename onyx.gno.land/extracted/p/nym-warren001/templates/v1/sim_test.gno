package templates

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

const (
	worldPath = "gno.land/r/nym-warren001/world/v1"
	roomPath  = "gno.land/r/alice/vault/v1"
	forgePath = "gno.land/r/bob/forge/v1"     // a trusted room that mints keys and lenses
	fakePath  = "gno.land/r/mallory/forge/v1" // an impostor minting look-alikes

	// testutils.TestAddress("alice"), ("bob"), ("carol")
	alice address = "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
	bob   address = "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu"
	carol address = "g1vdshymmvta047h6lta047h6lta047h6l2asz94"
)

// handler is what every template implements.
type handler interface {
	Handle(ctx kit.Ctx) (kit.Reply, bool)
}

// walker adapts Walk to handler.
type walker struct{}

func (walker) Handle(ctx kit.Ctx) (kit.Reply, bool) { return Walk(ctx) }

// chain tries handlers in order, as a room's handle func does.
type chain []handler

func (c chain) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	for _, h := range c {
		if r, ok := h.Handle(ctx); ok {
			return r, true
		}
	}
	return kit.Reply{}, false
}

// sim is a miniature world for one room. It builds each Ctx the way the
// world does and applies each Reply the way the world does, so templates can
// be driven through multi-command transcripts. Every reply is checked with
// kit.Validate before it is applied.
type sim struct {
	t      *testing.T
	h      handler
	exits  []string
	scene  []string
	flags  map[address][]string
	held   map[address][]kit.ItemRef
	solved map[address]bool
	serial uint64
}

func newSim(t *testing.T, h handler, exits ...string) *sim {
	return &sim{
		t:      t,
		h:      h,
		exits:  exits,
		flags:  map[address][]string{},
		held:   map[address][]kit.ItemRef{},
		solved: map[address]bool{},
	}
}

// mint puts an item made by issuer into actor's inventory.
func (s *sim) mint(actor address, issuer, kind, name string) kit.ItemRef {
	s.serial++
	it := kit.ItemRef{Serial: s.serial, Issuer: issuer, Kind: kind, Name: name}
	s.held[actor] = append(s.held[actor], it)
	return it
}

// holds reports whether actor holds the item with serial.
func (s *sim) holds(actor address, serial uint64) bool {
	for _, it := range s.held[actor] {
		if it.Serial == serial {
			return true
		}
	}
	return false
}

// ctx builds the Ctx the world sends when actor types line: the verb, the
// lowercase args without articles, the held items the command names (a rough
// grammar.Match), and fresh copies of everything else.
func (s *sim) ctx(actor address, line string) kit.Ctx {
	fields := strings.Fields(strings.ToLower(line))
	args := []string{}
	for _, w := range fields[1:] {
		if w != "a" && w != "an" && w != "the" {
			args = append(args, w)
		}
	}
	// Items whose whole name the command spells out win; otherwise any item
	// whose kind or last name word appears is named.
	var exact, loose []kit.ItemRef
	said := " " + strings.Join(args, " ") + " "
	for _, it := range s.held[actor] {
		name := strings.Fields(it.Name)
		switch {
		case strings.Contains(said, " "+it.Name+" "):
			exact = append(exact, it)
		case index(args, it.Kind) >= 0 || (len(name) > 0 && index(args, name[len(name)-1]) >= 0):
			loose = append(loose, it)
		}
	}
	items := exact
	if len(items) == 0 {
		items = loose
	}
	return kit.Ctx{
		World: worldPath,
		Room:  roomPath,
		Actor: actor,
		Name:  "player",
		Verb:  fields[0],
		Args:  args,
		Raw:   line,
		Items: items,
		Held:  append([]kit.ItemRef(nil), s.held[actor]...),
		Flags: append([]string(nil), s.flags[actor]...),
		Scene: append([]string(nil), s.scene...),
		Exits: append([]string(nil), s.exits...),
	}
}

// do runs line for actor. A handled reply must pass kit.Validate and is then
// applied; an unhandled one must be empty.
func (s *sim) do(actor address, line string) (kit.Reply, bool) {
	s.t.Helper()
	c := s.ctx(actor, line)
	r, ok := s.h.Handle(c)
	if !ok {
		if len(r.Lines)+len(r.Grants)+len(r.Takes)+len(r.Flags)+len(r.Scene) > 0 || r.Move != "" || r.Solved {
			s.t.Fatalf("%q: unhandled command left a non-empty reply", line)
		}
		return r, false
	}
	if msg := kit.Validate(r, c); msg != "" {
		s.t.Fatalf("%q: kit.Validate: %s", line, msg)
	}
	for _, serial := range r.Takes {
		kept := []kit.ItemRef{}
		for _, it := range s.held[actor] {
			if it.Serial != serial {
				kept = append(kept, it)
			}
		}
		s.held[actor] = kept
	}
	for _, g := range r.Grants {
		s.mint(actor, roomPath, g.Kind, g.Name)
	}
	s.flags[actor] = apply(s.flags[actor], r.Flags)
	if len(s.flags[actor]) > kit.MaxFlags {
		s.t.Fatalf("%q: player has %d flags in one room", line, len(s.flags[actor]))
	}
	s.scene = apply(s.scene, r.Scene)
	if r.Solved {
		s.solved[actor] = true
	}
	return r, true
}

// say runs line, which must be handled, and returns its lines joined.
func (s *sim) say(actor address, line string) string {
	s.t.Helper()
	r, ok := s.do(actor, line)
	if !ok {
		s.t.Fatalf("%q was not handled", line)
	}
	return strings.Join(r.Lines, "\n")
}

// pass runs line, which must not be handled.
func (s *sim) pass(actor address, line string) {
	s.t.Helper()
	if r, ok := s.do(actor, line); ok {
		s.t.Fatalf("%q was handled: %q", line, strings.Join(r.Lines, " / "))
	}
}

// flag is actor's stored value of key.
func (s *sim) flag(actor address, key string) string {
	return kit.Ctx{Flags: s.flags[actor]}.Flag(key)
}

// state is the room's stored scene state of prop.
func (s *sim) state(prop string) string { return kit.Ctx{Scene: s.scene}.State(prop) }

// apply applies changes to kvs the way the world stores flags and scene
// state: "k=v" sets or replaces k, "k=" removes it. It never modifies kvs.
func apply(kvs, changes []string) []string {
	out := append([]string(nil), kvs...)
	for _, ch := range changes {
		k, v, _ := strings.Cut(ch, "=")
		kept := []string{}
		for _, kv := range out {
			if kk, _, _ := strings.Cut(kv, "="); kk != k {
				kept = append(kept, kv)
			}
		}
		if v != "" {
			kept = append(kept, ch)
		}
		out = kept
	}
	return out
}

// expect fails unless got contains every want, in order.
func expect(t *testing.T, got string, wants ...string) {
	t.Helper()
	rest := got
	for _, w := range wants {
		i := strings.Index(rest, w)
		if i < 0 {
			t.Fatalf("got %q, want it to contain %q", got, w)
		}
		rest = rest[i+len(w):]
	}
}

// panics fails unless f panics with a message containing want.
func panics(t *testing.T, want string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("no panic, want %q", want)
		}
		msg, _ := r.(string)
		if !strings.Contains(msg, want) {
			t.Fatalf("panic %q, want %q", msg, want)
		}
	}()
	f()
}

func TestApply(t *testing.T) {
	kvs := []string{"a=1", "b=2"}
	got := apply(kvs, []string{"a=3", "b=", "c=4", "d="})
	if strings.Join(got, ";") != "a=3;c=4" {
		t.Fatalf("apply: %v", got)
	}
	if strings.Join(kvs, ";") != "a=1;b=2" {
		t.Fatal("apply modified its input")
	}
}
