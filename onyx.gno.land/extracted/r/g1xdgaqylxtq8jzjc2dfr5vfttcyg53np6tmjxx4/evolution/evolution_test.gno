package evolution

import "testing"

func TestCanEvolve(t *testing.T) {
	if !CanEvolve("pulsar_lance", 10, "prism_lens", 8) {
		t.Fatal("Lv10 lance + Lv8 lens should evolve")
	}
	if CanEvolve("pulsar_lance", 10, "prism_lens", 7) {
		t.Fatal("Lv7 lens must not evolve")
	}
	if CanEvolve("pulsar_lance", 9, "prism_lens", 8) {
		t.Fatal("Lv9 lance must not evolve")
	}
	if CanEvolve("flamethrower", 10, "prism_lens", 8) {
		t.Fatal("wrong weapon must not evolve")
	}
}

func TestRender(t *testing.T) {
	out := Render("")
	if out == "" {
		t.Fatal("empty render")
	}
}
