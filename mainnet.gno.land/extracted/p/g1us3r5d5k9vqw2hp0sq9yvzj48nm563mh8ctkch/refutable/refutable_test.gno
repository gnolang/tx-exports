package refutable

import (
	"strings"
	"testing"
)

// toyModel: a balance starts at 100 and changes by (in - out) each step.
// Claim T1: "the balance never goes negative within `steps` steps".
type toyModel struct{}

var toySpecs = []ParamSpec{
	{Key: "in", Label: "Income", Unit: "/step", Default: 5, Min: 0, Max: 20, Step: 1},
	{Key: "out", Label: "Spend", Unit: "/step", Default: 8, Min: 0, Max: 40, Step: 2},
	{Key: "steps", Label: "Horizon", Unit: "steps", Default: 30, Min: 10, Max: 120, Step: 10},
}

func (toyModel) Params() []ParamSpec { return toySpecs }

func (toyModel) Simulate(p Params) Result {
	n := int(p.Get("steps"))
	bal := int64(100)
	vals := make([]int64, 0, n)
	for i := 0; i < n; i++ {
		bal += p.Get("in") - p.Get("out")
		vals = append(vals, bal)
	}
	return Result{StepName: "step", Series: []Series{{Key: "bal", Label: "Balance", Values: vals}}}
}

func (toyModel) Claims() []Claim {
	return []Claim{{
		ID: "T1", Title: "Solvent", Statement: "The balance never goes negative.",
		Check: func(r Result) Verdict {
			for i, v := range r.Values("bal") {
				if v < 0 {
					return Verdict{Holds: false, Step: i + 1, Detail: "balance negative at step " + itoa(i+1)}
				}
			}
			return Verdict{Holds: true, Detail: "balance stays non-negative"}
		},
	}}
}

func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic containing %q", want)
		}
		msg := ""
		switch x := r.(type) {
		case string:
			msg = x
		case error:
			msg = x.Error()
		}
		if !strings.Contains(msg, want) {
			t.Fatalf("panic %q does not contain %q", msg, want)
		}
	}()
	f()
}

func TestValidateSpecs(t *testing.T) {
	if err := ValidateSpecs(toySpecs); err != nil {
		t.Fatal(err)
	}
	bad := [][]ParamSpec{
		nil,
		{{Key: "a", Default: 5, Min: 0, Max: 4, Step: 1}},  // default outside
		{{Key: "a", Default: 1, Min: 0, Max: 4, Step: 2}},  // default off-step
		{{Key: "A", Default: 0, Min: 0, Max: 4, Step: 1}},  // bad key
		{{Key: "a", Default: 0, Min: 0, Max: 4, Step: 0}},  // zero step
		{{Key: "a", Default: 0, Min: 0, Max: 4, Step: 1}, {Key: "a", Default: 0, Min: 0, Max: 4, Step: 1}},
	}
	for i, s := range bad {
		if ValidateSpecs(s) == nil {
			t.Errorf("bad spec %d accepted", i)
		}
	}
}

func TestParseStrict(t *testing.T) {
	p, err := ParseStrict(toySpecs, "")
	if err != nil || p.Encode() != "in=5&out=8&steps=30" {
		t.Fatalf("defaults: %v %q", err, p.Encode())
	}
	p, err = ParseStrict(toySpecs, "?out=20&in=0")
	if err != nil || p.Encode() != "in=0&out=20&steps=30" || p.EncodeChanged() != "in=0&out=20" {
		t.Fatalf("valid: %v %q %q", err, p.Encode(), p.EncodeChanged())
	}
	cases := map[string]string{
		"out=41":        "outside the declared domain",
		"out=-2":        "outside the declared domain",
		"out=3":         "multiple of 2",
		"steps=15":      "multiple of 10",
		"in=abc":        "must be an integer",
		"in=1.5":        "must be an integer",
		"bogus=1":       "unknown parameter",
		"in=1&in=2":     "more than once",
		"in=%zz":        "malformed",
		strings.Repeat("in=1&", 200): "too long",
	}
	for q, want := range cases {
		_, err := ParseStrict(toySpecs, q)
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q: got %v, want %q", q, err, want)
		}
	}
	// round trip
	p, _ = ParseStrict(toySpecs, "steps=120&out=40")
	q, err := ParseStrict(toySpecs, p.EncodeChanged())
	if err != nil || q.Encode() != p.Encode() {
		t.Fatalf("round trip: %v %q", err, q.Encode())
	}
}

func TestParseLenient(t *testing.T) {
	p, w := ParseLenient(toySpecs, "out=99&in=-3&steps=25&x=1&in2=zz")
	if p.Encode() != "in=0&out=40&steps=20" {
		t.Fatalf("got %q", p.Encode())
	}
	if len(w) != 4 {
		t.Fatalf("warnings: %v", w)
	}
	p, w = ParseLenient(toySpecs, "in=abc")
	if p.Get("in") != 5 || len(w) != 1 {
		t.Fatalf("non-int: %q %v", p.Encode(), w)
	}
	p, w = ParseLenient(toySpecs, "")
	if p.Encode() != Defaults(toySpecs).Encode() || len(w) != 0 {
		t.Fatalf("empty: %q %v", p.Encode(), w)
	}
}

func TestEvaluateAndDeterminism(t *testing.T) {
	m := toyModel{}
	p := Defaults(toySpecs)
	r1, v1 := Evaluate(m, p)
	r2, v2 := Evaluate(m, p)
	if len(r1.Values("bal")) != 30 || r1.Values("bal")[29] != 10 {
		t.Fatalf("unexpected result %v", r1.Values("bal"))
	}
	for i := range r1.Values("bal") {
		if r1.Values("bal")[i] != r2.Values("bal")[i] {
			t.Fatal("not deterministic")
		}
	}
	if !v1[0].Holds || v1[0] != v2[0] {
		t.Fatalf("default should hold: %v", v1[0])
	}
	_, v := Evaluate(m, p.With("steps", 40))
	if v[0].Holds || v[0].Step != 34 {
		t.Fatalf("should break at step 34: %+v", v[0])
	}
}

func TestBookSubmit(t *testing.T) {
	m := toyModel{}
	b := NewBook()
	alice := address("g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch")
	mustPanic(t, "holds", func() { b.Submit(m, "T1", "", alice, 1) })
	mustPanic(t, "unknown claim", func() { b.Submit(m, "T9", "steps=40", alice, 1) })
	mustPanic(t, "outside the declared domain", func() { b.Submit(m, "T1", "out=100", alice, 1) })
	ce := b.Submit(m, "T1", "steps=40", alice, 7)
	if ce.Index != 1 || ce.FailStep != 34 || ce.Changed != "steps=40" || ce.Params != "in=5&out=8&steps=40" || ce.Height != 7 {
		t.Fatalf("bad entry %+v", ce)
	}
	// same set written differently is still a duplicate
	mustPanic(t, "duplicate", func() { b.Submit(m, "T1", "steps=40&in=5&out=8", alice, 8) })
	b.Submit(m, "T1", "out=20", alice, 9)
	if b.Size() != 2 || b.CountFor("T1") != 2 {
		t.Fatalf("size %d", b.Size())
	}
	first, _ := b.FirstFor("T1")
	if first.Index != 1 {
		t.Fatal("first should be #1")
	}
}

func TestBookAppendOnly(t *testing.T) {
	m := toyModel{}
	b := NewBook()
	alice := address("g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch")
	b.Submit(m, "T1", "steps=40", alice, 1)
	// mutating a returned copy must not change the ledger
	ce, _ := b.Entry(1)
	ce.Detail = "tampered"
	ce.Responses = append(ce.Responses, Response{Text: "fake"})
	all := b.Entries()
	all[0].ClaimID = "X"
	got, _ := b.Entry(1)
	if got.Detail == "tampered" || len(got.Responses) != 0 || got.ClaimID != "T1" {
		t.Fatalf("ledger mutated through a copy: %+v", got)
	}
	b.Respond(1, alice, 2, "Fair. *Line one*\nline [two](x)")
	got, _ = b.Entry(1)
	if len(got.Responses) != 1 || got.Responses[0].Text != `Fair. \*Line one\* line \[two\]\(x\)` {
		t.Fatalf("response %+v", got.Responses)
	}
	// gnoweb renders $…$ as math since gno v1.9.0; entities must stay literal too
	if got := PlainText("costs $x^2$ & &lt;b&gt;"); got != `costs \$x^2\$ \& \&lt;b\&gt;` {
		t.Fatalf("PlainText: %s", got)
	}
	// bidi overrides and control characters could disguise what is stored
	if got := PlainText("a\u202eb\u2066c\u200fd\x00e\x1bf\u0085g\ufeffh"); got != "abcdefgh" {
		t.Fatalf("PlainText controls: %q", got)
	}
	mustPanic(t, "no counter-example", func() { b.Respond(2, alice, 3, "x") })
	mustPanic(t, "empty", func() { b.Respond(1, alice, 3, "  ") })
	mustPanic(t, "empty", func() { b.Respond(1, alice, 3, "\u202e\u200f\x07") })
	mustPanic(t, "too long", func() { b.Respond(1, alice, 3, strings.Repeat("a", MaxResponseLen+1)) })
	for i := 1; i < MaxResponses; i++ {
		b.Respond(1, alice, 3, "ok")
	}
	mustPanic(t, "too many", func() { b.Respond(1, alice, 3, "x") })
}

func TestMulDiv(t *testing.T) {
	if MulDiv(7, 3, 2) != 10 || MulDiv(-7, 3, 2) != -10 || MulDiv(0, 5, 3) != 0 {
		t.Fatal("muldiv")
	}
	mustPanic(t, "overflow", func() { MulDiv(1<<40, 1<<40, 1) })
	mustPanic(t, "division by zero", func() { MulDiv(1, 1, 0) })
}

func TestFormat(t *testing.T) {
	cases := map[string]string{
		FormatFixed(10057600, 1, 0):       "10,057,600",
		FormatFixed(-1234, 1, 0):          "-1,234",
		FormatFixed(252100, 1_000_000, 3): "0.252",
		FormatFixed(1050000, 1_000_000, 2): "1.05",
		Compact(10057600, 1):              "10.0M",
		Compact(250000, 1):                "250k",
		Compact(1500, 1):                  "1.5k",
		Compact(252100, 1_000_000):        "0.252",
		Compact(42, 1):                    "42",
		Compact(-3_200_000, 1):            "-3.2M",
	}
	for got, want := range cases {
		if got != want {
			t.Errorf("got %q want %q", got, want)
		}
	}
	if s := Sparkline([]int64{0, 7, 14}); s != "▁▄█" {
		t.Errorf("sparkline %q", s)
	}
}

func TestRenderHelpers(t *testing.T) {
	m := toyModel{}
	p, _ := ParseStrict(toySpecs, "steps=40")
	r, v := Evaluate(m, p)
	if Badge(v[0], "step") != "❌ **BROKEN** at step 34" || Badge(Verdict{Holds: true}, "step") != "✅ **HOLDS**" {
		t.Fatal("badge")
	}
	tbl := ParamsTable(p, true)
	if !strings.Contains(tbl, "| Horizon | `steps` | **40 steps** | 30 steps | [10, 120] steps, step 10 |") {
		t.Fatalf("params table:\n%s", tbl)
	}
	st := SeriesTable(r, []string{"bal"}, 10)
	if !strings.Contains(st, "| Step | Balance |") || !strings.Contains(st, "| 40 | -20 |") {
		t.Fatalf("series table:\n%s", st)
	}
	c := Chart{Title: "Balance <test>", StepName: "step", Lines: []Line{{Label: "you", Values: r.Values("bal"), Color: "#2563eb"}},
		HasThreshold: true, Threshold: 0, ThresholdLabel: "zero", MarkStep: 34, MarkLabel: "broken"}
	svg := c.SVG()
	if !strings.HasPrefix(svg, "<svg") || !strings.Contains(svg, "<polyline") || !strings.Contains(svg, "Balance &lt;test&gt;") {
		t.Fatalf("svg: %s", svg)
	}
	if !strings.HasPrefix(c.Markdown(), "![Balance \\<test\\>](data:image/svg+xml;base64,") {
		t.Fatalf("md: %s", c.Markdown()[:60])
	}
	// banner + list
	b := NewBook()
	if Banner(b, m, "/r/x:sim?", "/r/x:counterexamples") != "" {
		t.Fatal("empty book must not show a banner")
	}
	b.Submit(m, "T1", "steps=40", address("g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch"), 5)
	ban := Banner(b, m, "/r/x:sim?", "/r/x:counterexamples")
	if !strings.HasPrefix(ban, "> [!CAUTION] 1 claim in this paper has a verified counter-example") || !strings.Contains(ban, "[`steps=40`](/r/x:sim?steps=40)") {
		t.Fatalf("banner:\n%s", ban)
	}
	list := CounterExampleList(b, "step", "/r/x:sim?", "/r/x:counterexamples", 1)
	if !strings.Contains(list, "### #1 · claim T1") || !strings.Contains(list, "(step 34)") {
		t.Fatalf("list:\n%s", list)
	}
}

func TestRunBounds(t *testing.T) {
	mustPanic(t, "more than 120 steps", func() { Run(greedy{}, Defaults(toySpecs)) })
}

// The cap is per claim: filling one claim's quota must not block another.
type twoClaims struct{ toyModel }

func (twoClaims) Claims() []Claim {
	c := toyModel{}.Claims()[0]
	d := c
	d.ID = "T2"
	return []Claim{c, d}
}

func TestPerClaimCapAndPaging(t *testing.T) {
	m := twoClaims{}
	b := NewBook()
	b.maxPerClaim = 3
	alice := address("g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch")
	for _, q := range []string{"steps=40", "steps=50", "steps=60"} {
		b.Submit(m, "T1", q, alice, 1)
	}
	mustPanic(t, "maximum", func() { b.Submit(m, "T1", "steps=70", alice, 1) })
	ce := b.Submit(m, "t2", "steps=40", alice, 2) // case-insensitive id, other claim still open
	if ce.ClaimID != "T2" || ce.Index != 4 || b.CountFor("T1") != 3 || b.CountFor("T2") != 1 {
		t.Fatalf("got %+v, counts %d %d", ce, b.CountFor("T1"), b.CountFor("T2"))
	}
	if f, _ := b.FirstFor("T2"); f.Index != 4 {
		t.Fatalf("first T2 = %d", f.Index)
	}
	page := b.Page(1, 2)
	if len(page) != 2 || page[0].Index != 2 || page[1].Index != 3 {
		t.Fatalf("page %+v", page)
	}
	if len(b.Page(10, 5)) != 0 || len(b.Entries()) != 4 {
		t.Fatal("paging bounds")
	}

	// render pager over more than one page
	big := NewBook()
	for s := int64(10); s <= 120; s += 10 {
		for out := int64(0); out <= 40; out += 2 {
			p := Defaults(toySpecs).With("steps", s).With("out", out)
			if _, v := Evaluate(toyModel{}, p); !v[0].Holds {
				big.Submit(toyModel{}, "T1", p.EncodeChanged(), alice, 1)
			}
		}
	}
	if big.Size() <= PageSize {
		t.Fatalf("need more than a page, got %d", big.Size())
	}
	l1 := CounterExampleList(big, "step", "/r/x:sim?", "/r/x:ce", 1)
	l2 := CounterExampleList(big, "step", "/r/x:sim?", "/r/x:ce", 2)
	if !strings.Contains(l1, "[next →](/r/x:ce?page=2)") || strings.Contains(l1, "previous") ||
		!strings.Contains(l2, "[← previous](/r/x:ce?page=1)") || !strings.Contains(l2, "### #21 ") || strings.Contains(l2, "### #20 ") {
		t.Fatalf("pager:\n%s", l2)
	}
	if !strings.Contains(CounterExampleList(big, "step", "/r/x:sim?", "/r/x:ce", 999), "### #"+itoa(big.Size())+" ") {
		t.Fatal("page past the end should clamp to the last page")
	}
}

// The reported error must not depend on map iteration order.
func TestParseStrictErrorIsDeterministic(t *testing.T) {
	for i := 0; i < 5; i++ {
		_, err := ParseStrict(toySpecs, "zzz=1&out=3&aaa=1")
		if err == nil || err.Error() != `unknown parameter "aaa"` {
			t.Fatalf("got %v", err)
		}
	}
	if Plural(1, "claim") != "1 claim" || Plural(2, "claim") != "2 claims" {
		t.Fatal("plural")
	}
}

type greedy struct{ toyModel }

func (greedy) Simulate(p Params) Result {
	return Result{Series: []Series{{Key: "x", Values: make([]int64, MaxSteps+1)}}}
}
