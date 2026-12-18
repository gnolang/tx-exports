package charts

import (
	"strings"
	"testing"
)

func TestPages(t *testing.T) {
	checks := map[string]string{
		"":                                 "data:image/svg+xml;base64,",
		"line?a=3,5,,8&b=1,2,3,4":          "data:image/svg+xml;base64,",
		"bars?labels=tea,coffee&v=12,30":   "chart.Bars",
		"spark?v=5,3,6":                    "Weekly visitors ![trend]",
		"line":                             "at least one series",
		"line?a=1,2,x":                     "`x` is not a whole number",
		"spark?v=" + strings.Repeat("1,", 61): "At most 60 points",
		"nope":                             "Not found",
	}
	for path, want := range checks {
		if out := Render(path); !strings.Contains(out, want) {
			t.Fatalf("Render(%q) lacks %q:\n%s", path, want, out)
		}
	}
}

func TestTharaasuPage(t *testing.T) {
	out := Render("tharaasu")
	if !strings.Contains(out, "GetVerdict") || !strings.Contains(out, "5 of 5 cases") {
		t.Fatalf("cross-realm page missing content:\n%s", out)
	}
}
