package treasury

import (
	"strings"
	"testing"

	rf "gno.land/p/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable"
	"gno.land/p/nt/uassert/v0"
)

func params(t *testing.T, q string) rf.Params {
	t.Helper()
	p, err := rf.ParseStrict(specs, q)
	if err != nil {
		t.Fatalf("%q: %v", q, err)
	}
	return p
}

func TestSpecsValid(t *testing.T) {
	if err := rf.ValidateSpecs(specs); err != nil {
		t.Fatal(err)
	}
}

// Expected values come from tools/model_reference.py, an independent Python
// implementation with Go integer semantics.
func TestModelMatchesReference(t *testing.T) {
	r := rf.Run(model, rf.Defaults(specs))
	if r.Halted != 0 || r.Steps() != Horizon {
		t.Fatalf("halted=%d steps=%d", r.Halted, r.Steps())
	}
	check := func(key string, month int, want int64) {
		if got := r.Values(key)[month-1]; got != want {
			t.Errorf("%s month %d: got %d want %d", key, month, got, want)
		}
	}
	check("users", 1, 20600)
	check("price", 1, 252100)
	check("fees", 1, 123600)
	check("tokens", 1, 39895280)
	check("value", 1, 10057600)
	check("value", 12, 11002076)
	check("fees", 24, 243840)
	check("value", 36, 16087084)
	check("tokens", 48, 56779471)
	check("value", 48, 21206848)
	if StartValue != 10_000_000 {
		t.Fatalf("start value %d", StartValue)
	}
}

func TestDeterminism(t *testing.T) {
	p := params(t, "growth=2&churn=9&inflation=30&grants=300")
	a, b := rf.Run(model, p), rf.Run(model, p)
	for i, s := range a.Series {
		for j := range s.Values {
			if s.Values[j] != b.Series[i].Values[j] {
				t.Fatalf("non-deterministic %s[%d]", s.Key, j)
			}
		}
	}
}

func verdicts(t *testing.T, q string) []rf.Verdict {
	_, v := rf.Evaluate(model, params(t, q))
	return v
}

func TestClaims(t *testing.T) {
	v := verdicts(t, "")
	for i := range v {
		if !v[i].Holds {
			t.Fatalf("claim %d must hold at the defaults: %s", i, v[i].Detail)
		}
	}
	// C1 breaks with two changes (reference: empty in month 33)
	v = verdicts(t, "churn=10&grants=250")
	if v[0].Holds || v[0].Step != 33 || !v[1].Holds || v[2].Holds {
		t.Fatalf("bear market: %+v", v)
	}
	// C3 breaks with one change
	v = verdicts(t, "fee=10")
	if !v[0].Holds || !v[1].Holds || v[2].Holds || v[2].Step != 24 {
		t.Fatalf("fee=10: %+v", v)
	}
	// C2 needs a combination (reference: value 17% of start in month 9, empty in month 13)
	v = verdicts(t, "churn=12&inflation=40&fee=5&grants=400&elasticity=10")
	if v[1].Holds || v[0].Holds || v[1].Step != 9 {
		t.Fatalf("C2 combo: %+v", v)
	}
	// near miss: C1 broken but C2 holds
	v = verdicts(t, "growth=2&churn=9&inflation=30&grants=300")
	if v[0].Holds || v[0].Step != 20 || !v[1].Holds {
		t.Fatalf("near miss: %+v", v)
	}
}

// Every corner of the declared domain must simulate without overflow and
// within bounds.
func TestDomainCorners(t *testing.T) {
	n := len(specs)
	for mask := 0; mask < 1<<n; mask++ {
		p := rf.Defaults(specs)
		for i, s := range specs {
			if mask&(1<<i) != 0 {
				p = p.With(s.Key, s.Max)
			} else {
				p = p.With(s.Key, s.Min)
			}
		}
		r, v := rf.Evaluate(model, p)
		if r.Steps() > Horizon || len(v) != 3 {
			t.Fatalf("corner %s: steps %d", p.Encode(), r.Steps())
		}
	}
}

const (
	alice = address("g159qyfy0ymvqgtuu6zqamhs4qjr4qne0hf979yr")
	bob   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func TestSubmitCounterExample(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsContains(t, cur, "holds for these parameters", func(cur realm) {
		SubmitCounterExample(cross(cur), "C1", "")
	})
	uassert.AbortsContains(t, cur, "outside the declared domain", func(cur realm) {
		SubmitCounterExample(cross(cur), "C1", "churn=13&grants=250")
	})
	uassert.AbortsContains(t, cur, "unknown parameter", func(cur realm) {
		SubmitCounterExample(cross(cur), "C1", "chrun=10")
	})
	uassert.AbortsContains(t, cur, "unknown claim", func(cur realm) {
		SubmitCounterExample(cross(cur), "C9", "churn=10&grants=250")
	})
	if CounterExampleCount() != 0 {
		t.Fatal("rejected submissions must not be stored")
	}

	msg := SubmitCounterExample(cross(cur), "C1", "churn=10&grants=250")
	if !strings.Contains(msg, "#1") || !strings.Contains(msg, "month 33") {
		t.Fatalf("msg %q", msg)
	}
	// the same set, written differently, is a duplicate
	uassert.AbortsContains(t, cur, "duplicate", func(cur realm) {
		SubmitCounterExample(cross(cur), "C1", "grants=250&churn=10&growth=6")
	})
	// the same set breaks C3 too: a different claim is a different entry
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitCounterExample(cross(cur), "C3", "churn=10&grants=250")
	if CounterExampleCount() != 2 {
		t.Fatalf("count %d", CounterExampleCount())
	}
	ce, _ := book.Entry(1)
	if ce.Submitter != alice || ce.ClaimID != "C1" || ce.FailStep != 33 || ce.Changed != "churn=10&grants=250" {
		t.Fatalf("entry %+v", ce)
	}
	ce, _ = book.Entry(2)
	if ce.Submitter != bob || ce.ClaimID != "C3" {
		t.Fatalf("entry %+v", ce)
	}

	// banner on every page, crediting the submitter
	for _, path := range []string{"", "sim", "map", "counterexamples"} {
		out := Render(path)
		if !strings.HasPrefix(out, "> [!CAUTION] 2 claims in this paper have verified counter-examples") || !strings.Contains(out, alice.String()) {
			t.Fatalf("banner missing on %q:\n%s", path, out[:200])
		}
	}
	if !strings.Contains(Render("sim?churn=10&grants=250"), "already on chain") {
		t.Fatal("sim page should say the counter-example is recorded")
	}

	// author responses: append-only, author only
	uassert.AbortsContains(t, cur, "only the author", func(cur realm) {
		RespondToCounterExample(cross(cur), 1, "nope")
	})
	testing.SetRealm(testing.NewUserRealm(Author))
	RespondToCounterExample(cross(cur), 1, "Fair: churn above 9% for a year is a death spiral. *We should narrow the domain.*")
	list := Render("counterexamples")
	if !strings.Contains(list, "**Author's response**") || !strings.Contains(list, `\*We should narrow the domain.\*`) {
		t.Fatalf("list:\n%s", list)
	}
	if CounterExampleCount() != 2 {
		t.Fatal("responding must not change the ledger size")
	}

	valid, holds, detail := Check("c2", "churn=10&grants=250")
	if !valid || !holds || !strings.Contains(detail, "year-1 low") {
		t.Fatalf("Check: %v %v %s", valid, holds, detail)
	}
	valid, holds, detail = Check("C1", "churn=10&grants=250")
	if !valid || holds || !strings.Contains(detail, "month 33") {
		t.Fatalf("Check broken: %v %v %s", valid, holds, detail)
	}
	valid, _, detail = Check("C1", "churn=99")
	if valid || !strings.Contains(detail, "outside the declared domain") {
		t.Fatalf("Check invalid: %v %s", valid, detail)
	}
	valid, _, detail = Check("C9", "")
	if valid || !strings.Contains(detail, "unknown claim") {
		t.Fatalf("Check unknown: %v %s", valid, detail)
	}

	// lower-case claim ids are accepted and stored canonically
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitCounterExample(cross(cur), "c3", "fee=10")
	ce, _ = book.Entry(3)
	if ce.ClaimID != "C3" {
		t.Fatalf("claim id not canonical: %q", ce.ClaimID)
	}
	if !strings.Contains(Render("counterexamples?page=1"), "### #3 · claim C3") ||
		!strings.Contains(Render("counterexamples?claim=x&page=1"), "### #3 · claim C3") {
		t.Fatal("list page 1")
	}

	// the home page's open problem turns into a credit once C2 falls
	if !strings.Contains(Render(""), "> **Open problem:** C2 is unbroken.") {
		t.Fatal("open problem missing")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitCounterExample(cross(cur), "C2", "growth=0&churn=9&inflation=20&elasticity=10")
	home := Render("")
	if strings.Contains(home, "Open problem") ||
		!strings.Contains(home, "> **Solved problem:** C2 resisted every single-parameter change, but a combination broke it: [`growth=0&churn=9&inflation=20&elasticity=10`]") ||
		!strings.Contains(home, "found by `"+bob.String()+"` (1 counter-example so far)") {
		t.Fatalf("home after C2 falls:\n%s", home[:1500])
	}

}
