package gembok

import (
	"strings"
	"testing"
)

func TestNamespace(t *testing.T) {
	if got := namespace("gno.land/r/g1abc/gembok"); got != "g1abc" {
		t.Errorf("namespace = %q, want g1abc", got)
	}
	for _, bad := range []string{"gno.land/p/g1abc/gembok", "gno.land/r/", "gno.land/r//gembok", "gembok"} {
		func() {
			defer func() {
				if recover() == nil {
					t.Errorf("namespace(%q) did not panic", bad)
				}
			}()
			namespace(bad)
		}()
	}
}

func TestRenderLinks(t *testing.T) {
	if ns == "" || !strings.HasPrefix(ns, "g1") {
		t.Fatalf("ns = %q, want this realm's own namespace", ns)
	}
	out := Render("")
	for _, p := range []string{"/p/" + ns + "/gembok)", "/p/" + ns + "/gembok/peta)", "/p/" + ns + "/pembanding)",
		"/r/" + ns + "/brankas)", "/r/" + ns + "/ceroboh)", "/r/" + ns + "/maling)"} {
		if !strings.Contains(out, p) {
			t.Errorf("Render has no link %s", p)
		}
	}
	if n := strings.Count(out, "](/"); n != 6 {
		t.Errorf("Render has %d package links, want 6", n)
	}
}
