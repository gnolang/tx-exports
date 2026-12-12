package wardguard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

type fakeCaller struct {
	addr     address
	pkgPath  string
	userCall bool
}

func (f fakeCaller) Address() address { return f.addr }
func (f fakeCaller) PkgPath() string  { return f.pkgPath }
func (f fakeCaller) IsUserCall() bool { return f.userCall }

type spoofBanker struct{}

func (spoofBanker) GetCoins(addr address) chain.Coins           { return nil }
func (spoofBanker) GetCoin(addr address, denom string) int64    { return 999999 }
func (spoofBanker) SendCoins(from, to address, amt chain.Coins) {}
func (spoofBanker) TotalCoin(denom string) int64                { return 0 }
func (spoofBanker) IssueCoin(addr address, denom string, n int64) {
}
func (spoofBanker) RemoveCoin(addr address, denom string, n int64) {
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	didPanic := false
	func() {
		defer func() {
			if recover() != nil {
				didPanic = true
			}
		}()
		fn()
	}()
	if !didPanic {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

func TestSanitizeMarkdownAndTableCell(t *testing.T) {
	raw := "<script>alert(1)</script> [click](javascript:evil) | col2\n# heading ![img](x) `code`"
	got := SanitizeMarkdown(raw)
	for _, bad := range []string{"<script>", "</script>", "[", "]", "(", ")", "|", "\n", "# heading", "`", "!"} {
		if strings.Contains(got, bad) {
			t.Fatalf("SanitizeMarkdown leaked %q in %q", bad, got)
		}
	}
	if !strings.Contains(got, "&#35; heading") {
		t.Fatalf("SanitizeMarkdown did not escape heading marker in %q", got)
	}

	cell := SanitizeTableCell("  hello | world\nnext  ")
	if strings.Contains(cell, "|") || strings.Contains(cell, "\n") {
		t.Fatalf("SanitizeTableCell leaked separator in %q", cell)
	}
	if !strings.HasPrefix(cell, "hello") || !strings.HasSuffix(cell, "next") {
		t.Fatalf("SanitizeTableCell did not trim outer spaces: %q", cell)
	}

	if SanitizeMarkdown("") != "" {
		t.Fatal("expected empty string")
	}
}

func TestEscapeSVGText(t *testing.T) {
	raw := `<text onload="alert('x')">A & B</text>`
	got := EscapeSVGText(raw)
	if strings.Contains(got, "<") || strings.Contains(got, ">") || strings.Contains(got, `"`) || strings.Contains(got, "'") {
		t.Fatalf("EscapeSVGText leaked XML chars: %q", got)
	}
	if !strings.Contains(got, "&amp;") || !strings.Contains(got, "&lt;") {
		t.Fatalf("EscapeSVGText did not escape entities: %q", got)
	}
}

func TestCallerAssertions(t *testing.T) {
	owner := address("g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa")
	other := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	eoaOwner := fakeCaller{addr: owner, pkgPath: "", userCall: true}
	eoaOther := fakeCaller{addr: other, pkgPath: "", userCall: true}
	realmCaller := fakeCaller{addr: other, pkgPath: "gno.land/r/demo/caller", userCall: false}

	// Happy paths
	AssertOriginCall(eoaOwner)
	AssertOwner(eoaOwner, owner)
	AssertRealmCaller(realmCaller, "gno.land/r/demo/caller")

	// Failure paths
	mustPanic(t, "nil origin", func() { AssertOriginCall(nil) })
	mustPanic(t, "realm origin", func() { AssertOriginCall(realmCaller) })
	mustPanic(t, "wrong owner", func() { AssertOwner(eoaOther, owner) })
	mustPanic(t, "invalid owner", func() { AssertOwner(eoaOwner, address("bad")) })
	mustPanic(t, "wrong realm", func() { AssertRealmCaller(realmCaller, "gno.land/r/other/pkg") })
	mustPanic(t, "empty expected realm", func() { AssertRealmCaller(eoaOwner, "") })
}

func TestBankerAndCoinGuards(t *testing.T) {
	mustPanic(t, "spoof banker", func() { AssertCanonicalBanker(spoofBanker{}) })
	mustPanic(t, "nil banker", func() { AssertCanonicalBanker(nil) })
	ro := banker.NewReadonlyBanker()
	AssertCanonicalBanker(ro)

	target := address("g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa")
	testing.IssueCoins(target, chain.NewCoins(chain.NewCoin("ugnot", 500)))
	AssertMinSent(ro, target, "ugnot", 500)
	mustPanic(t, "insufficient sent", func() { AssertMinSent(ro, target, "ugnot", 501) })
	mustPanic(t, "spoof AssertMinSent", func() { AssertMinSent(spoofBanker{}, target, "ugnot", 1) })

	coins := chain.NewCoins(chain.NewCoin("ugnot", 500))
	AssertMinCoins(coins, "ugnot", 500)
	AssertMinCoins(coins, "ugnot", 100)
	mustPanic(t, "insufficient coins", func() { AssertMinCoins(coins, "ugnot", 501) })
	mustPanic(t, "zero minAmount", func() { AssertMinCoins(coins, "ugnot", 0) })
	mustPanic(t, "empty denom", func() { AssertMinCoins(coins, "", 10) })
}

func TestBoundsGuards(t *testing.T) {
	CheckMaxLen("hello", 5)
	CheckMaxLen("", 0)
	mustPanic(t, "exceeds maxLen", func() { CheckMaxLen("hello!", 5) })
	mustPanic(t, "negative maxLen", func() { CheckMaxLen("a", -1) })

	CheckRange(0, 0, 100)
	CheckRange(100, 0, 100)
	CheckRange(50, 0, 100)
	mustPanic(t, "below min", func() { CheckRange(-1, 0, 100) })
	mustPanic(t, "above max", func() { CheckRange(101, 0, 100) })
	mustPanic(t, "inverted range", func() { CheckRange(5, 10, 1) })
}
