package tharaasu

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func TestSeedCases(t *testing.T) {
	if n := Count(); n != 5 {
		t.Fatalf("want 5 seed cases (the control pair is not a case), got %d", n)
	}
	kind, extra, ok := GetVerdict(1)
	if !ok || kind != "promo" || extra <= 0 {
		t.Fatalf("case 1: %s %d %v", kind, extra, ok)
	}
	if _, _, ok := GetVerdict(99); ok {
		t.Fatalf("case 99 should not exist")
	}
}

func TestFileAndConfirm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := File(cross(cur), "Corner Shop", "Lyon", "Oat milk <b>[x](y)</b>", "ml", "eur", 500, "1.20", "", 1000, "2.60", "")
	c := mustCase(id)
	if c.Verdict.Kind != "trap" || c.Verdict.ExtraBps != 833 {
		t.Fatalf("got %s %d", c.Verdict.Kind, c.Verdict.ExtraBps)
	}
	if c.Product != "Oat milk bxy/b" || c.Currency != "EUR" || c.Filer != alice {
		t.Fatalf("bad fields: %q %q %s", c.Product, c.Currency, c.Filer)
	}

	// The filer cannot confirm their own case.
	uassert.AbortsContains(t, cur, "cannot confirm", func() { Confirm(cross(cur), id, "1.20", "2.60") })
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, "1.20", "2.40")
	if x := mustCase(id).Confirms[0]; x.Agrees || x.By != bob || x.Kind != "fair" {
		t.Fatalf("a different big price must be recorded as disagreement: %+v", x)
	}
	uassert.AbortsContains(t, cur, "already confirmed", func() { Confirm(cross(cur), id, "1.20", "2.60") })
	page := Render("case/" + itoa(id))
	for _, want := range []string{"Case 6: Oat milk", "8.33% more per litre", "€2.60", "Still a trap in 0 of 1 later readings", "Fair", `<gno-form exec="Confirm">`} {
		if !strings.Contains(page, want) {
			t.Fatalf("case page lacks %q:\n%s", want, page)
		}
	}
}

func TestFileRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	for want, f := range map[string]func(){
		"shop is required":       func() { File(cross(cur), " <> ", "X", "Y", "g", "INR", 1, "1", "", 2, "3", "") },
		"3-letter code":          func() { File(cross(cur), "S", "C", "P", "g", "RUPEES", 1, "1", "", 2, "3", "") },
		"same unit":              func() { File(cross(cur), "S", "C", "P", "kg", "INR", 1, "1", "", 2, "3", "") },
		"sizes must be positive": func() { File(cross(cur), "S", "C", "P", "g", "INR", 5, "1", "", 5, "3", "") },
		"price":                  func() { File(cross(cur), "S", "C", "P", "g", "INR", 1, "1.234", "", 2, "3", "") },
		"too long":               func() { File(cross(cur), "S", "C", strings.Repeat("a", 81), "g", "INR", 1, "1", "", 2, "3", "") },
	} {
		uassert.AbortsContains(t, cur, want, f)
	}
}

func TestPages(t *testing.T) {
	checks := map[string][]string{
		"":         {"# Tharaasu", "1253 of 1271", `<gno-form path="weigh">`, "data:image/svg+xml;base64,"},
		"weigh?unit=g&as=1000&ap=260&bs=1500&bp=426": {"Trap", "9.23% more per kg", `<gno-form exec="File">`},
		"weigh?unit=pc&as=10&ap=108&bs=30&bp=310":    {"**Fair.**"},
		"weigh?unit=g&as=500&ap=1&bs=500&bp=2":       {"Cannot judge"},
		"weigh":    {"Enter both pack sizes"},
		"evidence": {"Nandu", "620,000 readings"},
		"rules":    {"bigPrice × smallSize > smallPrice × bigSize"},
		"cases":    {"| [1](/r/"},
		"case/1":   {"Four months of evidence", "1253 of 1271"},
		"case/x":   {"Not found"},
	}
	for path, wants := range checks {
		out := Render(path)
		for _, w := range wants {
			if !strings.Contains(out, w) {
				t.Fatalf("Render(%q) lacks %q:\n%s", path, w, out)
			}
		}
	}
}

func TestShelfAndShops(t *testing.T) {
	page := Render("shelf?unit=g&sizes=1000,5000,10000,25000&prices=92,455,930,2380")
	for _, want := range []string{"pack traps on this shelf", "the **10 kg** pack costs", "Best value: the 5 kg pack", "data:image/svg+xml;base64,"} {
		if !strings.Contains(page, want) {
			t.Fatalf("shelf page lacks %q:\n%s", want, page)
		}
	}
	if p := Render("shelf?unit=ml&sizes=500,1000&prices=2,3"); !strings.Contains(p, "No traps on this shelf") {
		t.Fatalf("fair shelf:\n%s", p)
	}
	if p := Render("shelf?sizes=1,2,3&prices=1,2"); !strings.Contains(p, "Give two to") {
		t.Fatalf("bad shelf:\n%s", p)
	}
	if p := Render("shops"); !strings.Contains(p, "| Zepto |") {
		t.Fatalf("shops page:\n%s", p)
	}
	if s := ShopStats(); len(s) == 0 || s[0].Traps == 0 {
		t.Fatalf("shop stats: %+v", s)
	}
}

func TestBounty(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(carol))
	id := File(cross(cur), "Tesco", "Leeds", "Basmati rice", "g", "GBP", 1000, "2.10", "", 5000, "11.00", "")

	// Code callers cannot fund; users must attach enough ugnot.
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
	uassert.AbortsContains(t, cur, "send between", func() { Fund(cross(cur), id) })
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	Fund(cross(cur), id)
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/tharaasu/v3"), chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	if Bounty(id) != 3_000_000 {
		t.Fatalf("bounty %d", Bounty(id))
	}

	// Only the filer rewards, and only a confirmer.
	uassert.AbortsContains(t, cur, "only the filer", func() { Reward(cross(cur), id, dave, 1) })
	Confirm(cross(cur), id, "2.10", "11.00")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "has not confirmed", func() { Reward(cross(cur), id, alice, 1) })
	Reward(cross(cur), id, dave, 1_000_000)
	if Bounty(id) != 2_000_000 {
		t.Fatalf("after reward %d", Bounty(id))
	}

	// Reclaim waits for a quiet case, then returns the unspent share.
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsContains(t, cur, "still active", func() { Reclaim(cross(cur), id) })
	testing.SkipHeights(reclaimBlocks)
	Reclaim(cross(cur), id)
	if Bounty(id) != 0 {
		t.Fatalf("after reclaim %d", Bounty(id))
	}
	page := Render("case/" + itoa(id))
	for _, want := range []string{"## Bounty", "1 GNOT", "func=Fund&id=" + itoa(id)} {
		if !strings.Contains(page, want) {
			t.Fatalf("case page lacks %q:\n%s", want, page)
		}
	}
}

func TestShelfRejectsBadInput(t *testing.T) {
	for q, want := range map[string]string{
		"shelf?sizes=100,200&prices=1,3&cur=[X](https://evil.example)": "3-letter code",
		"shelf?sizes=0,0&prices=1,1":                                    "between 1 and",
		"shelf?sizes=5,5&prices=1,2":                                    "same size",
		"shelf?unit=<b>x</b>&sizes=5,6&prices=1,2":                      "Unit must be",
		"shelf?sizes=-5,6&prices=1,2":                                   "between 1 and",
	} {
		p := Render(q)
		if !strings.Contains(p, want) || strings.Contains(p, "evil.example)") {
			t.Fatalf("%s:\n%s", q, p)
		}
	}
}
