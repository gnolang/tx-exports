package hello

import "testing"

func TestHasValoperUnknown(t *testing.T) {
	if hasValoper(address("g1e8vfg5h2z2s4ejgycjgwpymgjhjcskm8rzzxgw")) {
		t.Fatal("unknown address must not have a valoper profile")
	}
}

func TestRender(t *testing.T) {
	if Render("") == "" {
		t.Fatal("empty render")
	}
}
