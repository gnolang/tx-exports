package tavernlens

import "testing"

func TestRuleTL001(t *testing.T) {
	if !RuleTL001("std.OriginSend(addr, coins)") {
		t.Fatal("TL-001 should fire on OriginSend(")
	}
	if RuleTL001("func Increment(_ realm) int { counter++; return counter }") {
		t.Fatal("TL-001 should not fire on clean source")
	}
}

func TestRuleTL002(t *testing.T) {
	if !RuleTL002("if std.IsUser() {") {
		t.Fatal("TL-002 should fire on IsUser()")
	}
	if RuleTL002("if cur.IsCurrent() {") {
		t.Fatal("TL-002 should not fire on realm-handle checks")
	}
}

func TestRuleTL003(t *testing.T) {
	if !RuleTL003("import \"gno.land/r/demo/counter\"") {
		t.Fatal("TL-003 should fire on realm import")
	}
	if RuleTL003("import \"gno.land/p/demo/avl\"") {
		t.Fatal("TL-003 should not fire on package import")
	}
}

func TestCheckAndScore(t *testing.T) {
	clean := "package demo\nfunc Render(_ string) string { return \"ok\" }"
	if len(Check(clean)) != 0 {
		t.Fatal("clean source should have no findings")
	}
	if Score(Check(clean)) != 100 {
		t.Fatal("clean source should score 100")
	}

	dirty := "package demo\nimport \"gno.land/r/demo/counter\"\nfunc Bad() { std.OriginSend(a, c); if std.IsUser() {} }"
	findings := Check(dirty)
	if len(findings) != 3 {
		t.Fatalf("expected 3 findings, got %d", len(findings))
	}
	// High -40, Medium -20, Medium -20 => 20.
	if Score(findings) != 20 {
		t.Fatalf("expected score 20, got %d", Score(findings))
	}
}
