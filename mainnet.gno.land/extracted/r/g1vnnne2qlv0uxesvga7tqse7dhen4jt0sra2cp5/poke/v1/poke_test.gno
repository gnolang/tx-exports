package poke

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestCheck(t *testing.T) {
	alice, bob := testutils.TestAddress("alice"), testutils.TestAddress("bob")
	cases := []struct {
		name      string
		to        address
		msg       string
		last, now int64
		refused   bool
	}{
		{"first poke", alice, "gm", -1, 100, false},
		{"empty message is fine", alice, "", -1, 100, false},
		{"yourself", bob, "hi", -1, 100, true},
		{"not an address", address("nope"), "hi", -1, 100, true},
		{"two lines", alice, "a\nb", -1, 100, true},
		{"too long", alice, strings.Repeat("x", MaxMessage+1), -1, 100, true},
		{"cooldown", alice, "again", 100, 100 + CooldownBlocks - 1, true},
		{"after cooldown", alice, "again", 100, 100 + CooldownBlocks, false},
	}
	for _, c := range cases {
		got := check(bob, c.to, c.msg, c.last, c.now)
		if (got != "") != c.refused {
			t.Errorf("%s: check = %q", c.name, got)
		}
	}
}
