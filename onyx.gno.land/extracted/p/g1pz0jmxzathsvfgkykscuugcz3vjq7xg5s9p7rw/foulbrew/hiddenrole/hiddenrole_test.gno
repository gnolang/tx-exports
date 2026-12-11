package hiddenrole

import (
	"encoding/hex"
	"strings"
	"testing"
)

func TestDealExactCounts(t *testing.T) {
	for n := 5; n <= 8; n++ {
		sp, hb := Counts(n)
		for s := 0; s < 200; s++ {
			roles := Deal(n, []byte{byte(n), byte(s), byte(s >> 8)})
			c := [3]int{}
			for _, r := range roles {
				c[r]++
			}
			if c[Spiker] != sp || c[Herbalist] != hb || c[Gnome] != n-sp-hb {
				t.Fatalf("n=%d seed=%d: counts %v", n, s, c)
			}
		}
	}
}

func TestDealSpreadsTheSpiker(t *testing.T) {
	const n, runs = 6, 1200
	hits := make([]int, n)
	for s := 0; s < runs; s++ {
		roles := Deal(n, []byte{byte(s), byte(s >> 8), 'x'})
		for i, r := range roles {
			if r == Spiker {
				hits[i]++
			}
		}
	}
	// expected 200 per slot; a fair shuffle stays well inside 140..260
	for i, h := range hits {
		if h < 140 || h > 260 {
			t.Fatalf("slot %d was the Spiker %d times out of %d", i, h, runs)
		}
	}
}

func TestDealIsDeterministic(t *testing.T) {
	a, b := Deal(8, []byte("same")), Deal(8, []byte("same"))
	for i := range a {
		if a[i] != b[i] {
			t.Fatal("same seed, different deal")
		}
	}
}

func TestPack80MatchesTheCircuitLibrary(t *testing.T) {
	// pack80([1, 2, 3, 4]) from circuits/lib/foulbrew.mjs
	v := func(x byte) []byte { b := make([]byte, 10); b[9] = x; return b }
	got := Pack80([][]byte{v(1), v(2), v(3), v(4)})
	want0 := "0000" + "00000000000000000003" + "00000000000000000002" + "00000000000000000001"
	if hex.EncodeToString(got[0]) != want0 {
		t.Fatalf("got %x", got[0])
	}
	if hex.EncodeToString(got[1])[60:] != "0004" || hex.EncodeToString(got[2]) != hex.EncodeToString(make([]byte, 32)) {
		t.Fatalf("got %x %x", got[1], got[2])
	}
}

func TestCtxLayout(t *testing.T) {
	// packCtx({tableId: 7, round: 1, mode: 1, roles: [2,0,0,0,1,0]}) = 7 + 1<<64 + 1<<80 + 2<<84 + 1<<92
	got := hex.EncodeToString(Ctx(7, 1, 1, []uint8{2, 0, 0, 0, 1, 0}))
	want := strings.Repeat("0", 40) + "1021" + "0001" + "0000000000000007"
	if got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
}
