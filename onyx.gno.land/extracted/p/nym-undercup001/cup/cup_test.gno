package cup

import (
	"testing"
)

func TestChainLinksFollow(t *testing.T) {
	links := Chain([]byte("seed"), 8)
	if len(links) != 9 {
		t.Fatalf("want 9 links, got %d", len(links))
	}
	for i := 1; i < len(links); i++ {
		if !Follows(links[i], links[i-1]) {
			t.Fatalf("link %d does not follow link %d", i, i-1)
		}
	}
	// A link two steps ahead, or the tip itself, does not follow the tip.
	if Follows(links[2], links[0]) {
		t.Fatal("link 2 must not follow the tip")
	}
	if Follows(links[0], links[0]) {
		t.Fatal("the tip must not follow itself")
	}
}

func TestFollowsRejectsWrongLength(t *testing.T) {
	links := Chain([]byte("seed"), 2)
	if Follows(links[1][:31], links[0]) {
		t.Fatal("short link accepted")
	}
	if Follows(links[1], links[0][:31]) {
		t.Fatal("short prev accepted")
	}
}

func TestSaltSeparatesInputs(t *testing.T) {
	a := []byte{1, 2, 3}
	b := []byte{4, 5}
	s1 := Salt("t:1:1", [][]byte{a, b})
	if Encode(s1) != Encode(Salt("t:1:1", [][]byte{a, b})) {
		t.Fatal("salt is not deterministic")
	}
	others := [][]byte{
		Salt("t:1:2", [][]byte{a, b}),             // other label
		Salt("t:1:1", [][]byte{b, a}),             // other order
		Salt("t:1:1", [][]byte{{1, 2}, {3, 4, 5}}), // same bytes, other split
		Salt("t:1:1", [][]byte{a}),                // fewer links
	}
	for i, s := range others {
		if Encode(s) == Encode(s1) {
			t.Fatalf("salt collision with variant %d", i)
		}
	}
}

func TestRollRangeAndDeterminism(t *testing.T) {
	links := Chain([]byte("seed"), 3)
	salt := Salt("t:1:1", links[:1])
	hand := Roll(links[1], salt, 5)
	again := Roll(links[1], salt, 5)
	if len(hand) != 5 {
		t.Fatalf("want 5 dice, got %d", len(hand))
	}
	for i, d := range hand {
		if d < 1 || d > 6 {
			t.Fatalf("die %d out of range: %d", i, d)
		}
		if d != again[i] {
			t.Fatal("roll is not deterministic")
		}
	}
	// A shorter hand is a prefix of the longer one, so losing a die never
	// changes the dice a player keeps.
	short := Roll(links[1], salt, 3)
	for i := range short {
		if short[i] != hand[i] {
			t.Fatal("shorter hand is not a prefix")
		}
	}
	if len(Roll(links[1], salt, 0)) != 0 {
		t.Fatal("zero dice must give an empty hand")
	}
}

func TestRollFacesAreBalanced(t *testing.T) {
	counts := make([]int, 7)
	links := Chain([]byte("balance"), 1)
	for draw := 0; draw < 200; draw++ {
		salt := Salt("balance:"+string(rune('a'+draw%26))+string(rune('a'+draw/26)), links[:1])
		for _, d := range Roll(links[1], salt, 30) {
			counts[d]++
		}
	}
	// 6000 dice: each face should land near 1000. A bias of a few percent
	// would show up well outside this band.
	for face := 1; face <= 6; face++ {
		if counts[face] < 880 || counts[face] > 1120 {
			t.Fatalf("face %d came up %d times out of 6000", face, counts[face])
		}
	}
}

func TestRollRejectsBadCount(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic")
		}
	}()
	Roll(make([]byte, Size), make([]byte, Size), MaxDice+1)
}

func TestDecode(t *testing.T) {
	link := Chain([]byte("seed"), 1)[1]
	got, err := Decode(Encode(link))
	if err != nil || Encode(got) != Encode(link) {
		t.Fatalf("round trip failed: %v", err)
	}
	bad := []string{"", "abc", Encode(link)[:62], Encode(link) + "00", "zz" + Encode(link)[2:]}
	for _, s := range bad {
		if _, err := Decode(s); err == nil {
			t.Fatalf("accepted %q", s)
		}
	}
}

// TestVector pins the exact bytes, so the web client's JavaScript port can be
// checked against the same numbers.
func TestVector(t *testing.T) {
	links := Chain([]byte("undercup"), 4)
	salt := Salt("vector", [][]byte{links[1]})
	hand := Roll(links[2], salt, 5)
	got := Encode(links[0]) + " " + Encode(salt) + " "
	for _, d := range hand {
		got += string(rune('0' + d))
	}
	// Checked against an independent Python port of the same definitions.
	want := "ada91700c8e2146732027399471638b0837185fbb3e89a5289bcf825ca1def71 " +
		"455f9b43e8581d7dedfe6f46aa7de505f81a824af65060241b4147c01ec169c5 34312"
	if got != want {
		t.Fatalf("vector changed:\n got %s\nwant %s", got, want)
	}
}
