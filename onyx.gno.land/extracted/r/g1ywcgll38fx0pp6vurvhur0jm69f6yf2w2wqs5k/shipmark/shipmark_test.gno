package shipmark

import "testing"

func TestValidateRules(t *testing.T) {
	good := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	if err := validate("1.0.0", good, "first release"); err != nil {
		t.Fatalf("valid attestation rejected: %v", err)
	}
	if err := validate("1.0.0", "ABC", "x"); err == nil {
		t.Fatal("short hash accepted")
	}
	if err := validate("", good, "x"); err == nil {
		t.Fatal("empty version accepted")
	}
}

func TestVersionOrdering(t *testing.T) {
	if !isNewer("1.0.0", "1.0.1") || isNewer("1.0.1", "1.0.0") || isNewer("2.0", "2.0") {
		t.Fatal("dotted ordering broken")
	}
}

func TestEsc(t *testing.T) {
	if got := esc("[click](http://x)"); got == "[click](http://x)" {
		t.Fatal("markdown link syntax not neutralized")
	}
}
