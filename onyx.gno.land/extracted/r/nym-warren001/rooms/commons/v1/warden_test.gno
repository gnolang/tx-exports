package commons

// The room's own parts, without the world: the Warden's whole conversation,
// the greeting for a star chart, and the fixed text. The room played against
// the real world is commons_test.gno.

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

// TestWardenScript walks every node of the Warden's conversation and every
// option on it, as the world would see the replies: each must pass
// kit.Validate, and no line may pass kit.MaxLineLen (the world would cut
// it). Every node must be reachable from the first.
func TestWardenScript(t *testing.T) {
	warden := warden()
	key := warden.FlagKey()
	check := func(what string, ctx kit.Ctx) {
		t.Helper()
		r, ok := warden.Handle(ctx)
		if !ok {
			t.Fatalf("%s: not handled", what)
		}
		if why := kit.Validate(r, ctx); why != "" {
			t.Errorf("%s: %s", what, why)
		}
		for _, l := range r.Lines {
			if len(l) > kit.MaxLineLen {
				t.Errorf("%s: line of %d bytes: %s", what, len(l), l)
			}
		}
	}
	seen := map[string]bool{"hello": true}
	todo := []string{"hello"}
	for len(todo) > 0 {
		id := todo[0]
		todo = todo[1:]
		at := []string{key + "=" + id}
		check("talk at "+id, kit.Ctx{Verb: "talk", Args: []string{"warden"}, Flags: at})
		for _, n := range warden.Nodes {
			if n.ID != id {
				continue
			}
			for _, o := range n.Options {
				check(id+" choose "+o.Key, kit.Ctx{Verb: "choose", Args: []string{o.Key}, Flags: at})
				if o.Next != "" && !seen[o.Next] {
					seen[o.Next] = true
					todo = append(todo, o.Next)
				}
			}
		}
	}
	for _, n := range warden.Nodes {
		if !seen[n.ID] {
			t.Errorf("node %q cannot be reached", n.ID)
		}
	}
}

// A player who comes back with the observatory's star chart is greeted
// for it, within one reply; a chart from any other room does not count.
func TestChartGreeting(t *testing.T) {
	talk := kit.Ctx{Verb: "talk", Args: []string{"warden"}, Flags: []string{warden().FlagKey() + "=scope2"}}
	for _, c := range []struct {
		issuer string
		greets bool
	}{{observatory, true}, {"gno.land/r/someone/fake/v1", false}} {
		ctx := talk
		ctx.Held = []kit.ItemRef{{Serial: 7, Issuer: c.issuer, Kind: "chart", Name: "star chart"}}
		r, ok := converse(ctx)
		if !ok {
			t.Fatalf("talk with a chart from %s: not handled", c.issuer)
		}
		if why := kit.Validate(r, ctx); why != "" {
			t.Errorf("chart from %s: %s", c.issuer, why)
		}
		greeted := strings.Contains(r.Lines[0], "You found your star.")
		if greeted != c.greets {
			t.Errorf("chart from %s: greeted %v, want %v: %v", c.issuer, greeted, c.greets, r.Lines)
		}
		// Either way the talk starts from the greeting, not scope2.
		if !strings.Contains(strings.Join(r.Lines, "\n"), "Welcome to the Warren!") {
			t.Errorf("chart from %s: talk did not start from the greeting: %v", c.issuer, r.Lines)
		}
	}
}

// The room's other fixed text fits a reply too, and every wish is its own.
func TestText(t *testing.T) {
	var lines []string
	for h := int64(0); h < wishes; h++ {
		lines = append(lines, wish(h))
		if h > 0 && lines[h] == lines[h-1] {
			t.Errorf("wish(%d) repeats wish(%d): %s", h, h-1, lines[h])
		}
	}
	for _, set := range [][]string{notices(), lines} {
		if len(set) > kit.MaxLines {
			t.Errorf("%d lines in one reply: %v", len(set), set)
		}
		for _, l := range set {
			if len(l) > kit.MaxLineLen {
				t.Errorf("line of %d bytes: %s", len(l), l)
			}
		}
	}
}
