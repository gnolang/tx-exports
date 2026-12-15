package treasury

import (
	"strings"
	"testing"
)

// Snapshot-style checks of every Render path on a fresh realm (no
// counter-examples). Each test reports its gas, which bounds Render cost.

func contains(t *testing.T, out string, wants ...string) {
	t.Helper()
	for _, w := range wants {
		if !strings.Contains(out, w) {
			t.Errorf("missing %q", w)
		}
	}
}

func TestRenderHome(t *testing.T) {
	out := Render("")
	if strings.Contains(out, "[!CAUTION]") {
		t.Fatal("no banner without counter-examples")
	}
	contains(t, out,
		"# Can a community treasury survive 36 months?",
		"| **C1** | **36-month runway**",
		"✅ **HOLDS**",
		"none yet",
		"data:image/svg+xml;base64,",
		"| Month | Treasury value ($) |",
		"| 48 | 21,206,848 |",
		"| User churn | `churn` | 3 %/mo | [0, 12] %/mo |",
		"[Bear market](/r/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable/treasury:sim?churn=10&grants=250) `churn=10&grants=250`: breaks C1, C3 ❌",
		"`inflation=40`: all claims hold ✅",
		"$source&file=model.gno",
		"> **Open problem:** C2 is unbroken.",
	)
	if len(out) > 60_000 {
		t.Fatalf("home too large: %d bytes", len(out))
	}
}

func TestRenderSimBreaking(t *testing.T) {
	out := Render("sim?churn=10&grants=250")
	contains(t, out,
		"# Stress-test: `churn=10&grants=250`",
		"❌ **BROKEN** at month 33",
		"> [!TIP] Counter-example found for C1",
		"> [!TIP] Counter-example found for C3",
		`-func SubmitCounterExample -args "C1" -args "churn=10&grants=250"`,
		"$help&func=SubmitCounterExample",
		`refutable/treasury.Check("C1","churn=10&grants=250")'`,
		"-remote http://127.0.0.1:26657",
		"| Runway | > 48 months | **32 months** |",
		"| User churn | **10 %/mo** |",
	)
	if strings.Contains(out, "Counter-example found for C2") {
		t.Fatal("C2 holds here")
	}
}

func TestRenderSimDefaultsAndClamp(t *testing.T) {
	out := Render("sim")
	contains(t, out, "# Stress-test: author's assumptions")
	if strings.Contains(out, "[!TIP]") {
		t.Fatal("no submit box when every claim holds")
	}
	out = Render("sim?churn=99&bogus=1&fee=12")
	contains(t, out,
		"`churn` clamped to the domain maximum 12",
		"`fee` rounded to the step grid (10)",
		"1 unknown parameter ignored",
		"# Stress-test: `churn=12&fee=10`",
	)
}

func TestRenderMap(t *testing.T) {
	out := Render("map")
	contains(t, out, "# Sensitivity map", "| User churn (`churn`) | 0–12 %/mo |", "🟥", "🟧", "⬜", "No single move from this point breaks C2")
	if n := strings.Count(out, "](/r/"); n < 6+16+13+41+20+36+11 {
		t.Fatalf("expected a link per cell, got %d", n)
	}
	out = Render("map?churn=12&inflation=40&fee=5&grants=400")
	contains(t, out, "C2 breaks somewhere on this map")
}

func TestRenderListAndNotFound(t *testing.T) {
	contains(t, Render("counterexamples"), "_No counter-examples yet. Every claim still stands._")
	contains(t, Render("counterexamples?page=abc"), "_No counter-examples yet.")
	contains(t, Render("nope"), "# Not found")
}

// Render the stress-test page at every corner of the declared domain: no
// overflow in model or charts, and output stays well under the 1 MiB
// qrender cap.
func TestRenderSimAllCorners(t *testing.T) {
	n := len(specs)
	for mask := 0; mask < 1<<n; mask++ {
		var q strings.Builder
		for i, s := range specs {
			if i > 0 {
				q.WriteString("&")
			}
			v := s.Min
			if mask&(1<<i) != 0 {
				v = s.Max
			}
			q.WriteString(s.Key + "=" + itoa(int(v)))
		}
		out := Render("sim?" + q.String())
		if !strings.Contains(out, "## Verdict") || len(out) > 100_000 {
			t.Fatalf("corner %s: %d bytes", q.String(), len(out))
		}
	}
	// hostile input never panics Render
	for _, path := range []string{"sim?churn=99999999999999999999999", "sim?%zz", "sim?" + strings.Repeat("a=1&", 300), "map?growth=-5", "sim?churn=1e3&churn=4"} {
		if out := Render(path); !strings.Contains(out, "#") {
			t.Fatalf("%q rendered nothing", path)
		}
	}
}
