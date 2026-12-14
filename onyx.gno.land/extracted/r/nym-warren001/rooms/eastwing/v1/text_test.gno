package eastwing

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

// The signpost and its count fit one reply, for every count of portals a
// wing can have (12 exits at most, the way back among them or not).
func TestText(t *testing.T) {
	// The wing's own path, and a copy's under a long address namespace.
	for _, path := range []string{"gno.land/r/nym-warren001/rooms/eastwing/v1", "gno.land/r/g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s/rooms/my-eastwing/v12"} {
		lines := signpost(path)
		if len(lines)+1 > kit.MaxLines {
			t.Errorf("%d lines in one reply", len(lines)+1)
		}
		for _, l := range lines {
			if len(l) > kit.MaxLineLen || kit.Clean(l, kit.MaxLineLen) != l {
				t.Errorf("line of %d bytes, or not clean: %s", len(l), l)
			}
		}
		if want := `Dig("` + path + `", "cellar", "gno.land/r/you/cellar/v1", "out")`; lines[3] != want {
			t.Errorf("the Dig line: %s", lines[3])
		}
	}
	exits := []string{back}
	for n := 0; n <= 11; n++ {
		if l := portals(exits); len(l) > kit.MaxLineLen || (n > 1 && !strings.Contains(l, " "+number(n)+" portals")) {
			t.Errorf("%d portals: %q", n, l)
		}
		exits = append(exits, "p"+number(n+2))
	}
	if l := portals([]string{"cellar"}); !strings.Contains(l, "one portal is open") {
		t.Errorf("a wing without its way back: %q", l)
	}
}

// What a command names: a portal, the way back as "hall", or nothing.
func TestPortalIn(t *testing.T) {
	exits := []string{back, "cellar", "garden"}
	for _, c := range []struct {
		verb string
		args []string
		want string
	}{
		{"cellar", nil, "cellar"},
		{"cellar", []string{"now"}, ""},
		{"enter", []string{"garden"}, "garden"},
		{"enter", []string{"garden", "portal"}, "garden"},
		{"step", []string{"through", "cellar"}, "cellar"},
		{"hall", nil, back},
		{"enter", []string{"hall"}, back},
		{"enter", []string{back}, ""},
		{"enter", []string{"portal"}, ""},
		{"attic", nil, ""},
	} {
		if got := portalIn(exits, c.verb, c.args); got != c.want {
			t.Errorf("portalIn(%q, %v) = %q, want %q", c.verb, c.args, got, c.want)
		}
	}
	if got := portalIn([]string{"cellar"}, "hall", nil); got != "" {
		t.Errorf("hall with no way back: %q", got)
	}
	if got := portalIn([]string{back, "hall"}, "hall", nil); got != "hall" {
		t.Errorf("a portal named hall: %q", got)
	}
}
