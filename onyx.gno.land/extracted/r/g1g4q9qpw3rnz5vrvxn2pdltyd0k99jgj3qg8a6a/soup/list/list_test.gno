package list

import (
	"testing"

	"gno.land/p/nt/uassert/v0"

	soup "gno.land/p/g1g4q9qpw3rnz5vrvxn2pdltyd0k99jgj3qg8a6a/soup/v1"
)

const salt1 = "0123456789abcdef-v1"
const salt2 = "fedcba9876543210-v2"

// shapes for a made-up list, built the same way the keeper's tool builds them
func csv(salt string, words ...string) string {
	out := ""
	for i, w := range words {
		if i > 0 {
			out += ","
		}
		out += soup.Shape(salt, soup.Canon(w))
	}
	return out
}

func TestOnlyKeeperUpdates(cur realm, t *testing.T) {
	testing.SetOriginCaller(address("g1g4q9qpw3rnz5vrvxn2pdltyd0k99jgj3qg8a6a")) // the deploy key
	uassert.AbortsWithMessage(t, cur, "only the list keeper can update the list", func() {
		Update(cross(cur), 1, salt1, csv(salt1, "zorkle"), "", "")
	})
}

func TestListAndNewShapes(cur realm, t *testing.T) {
	testing.SetOriginCaller(keeper)
	Update(cross(cur), 1, salt1, csv(salt1, "zorkle", "blim blam"), "net://encrypted-list-v1", "abcd")

	for _, s := range []string{"you zorkle", "ZORKLE!", "z0rkle", "zorkleee", "elkroz again", "a blim blam here"} {
		if tx, _, _, _ := Check(s); tx != soup.OnList {
			t.Errorf("%q: got %q, want listed", s, tx)
		}
	}
	for _, s := range []string{"a zorklet", "blim", "hello there"} {
		if Listed(s) {
			t.Errorf("%q: listed, want clean", s)
		}
	}
	// soup's own lists still come first
	if tx, _, _, _ := Check("siktir git"); tx != soup.Profanity {
		t.Errorf("built-in list: got %q", tx)
	}

	// version 2: same word, new salt, every shape changes
	old := soup.Shape(salt1, "zorkle")
	Update(cross(cur), 2, salt2, csv(salt2, "zorkle"), "", "")
	if soup.Shape(salt2, "zorkle") == old {
		t.Error("shape did not change with the salt")
	}
	if !Listed("zorkle") {
		t.Error("v2 list lost the word")
	}
	if Listed("blim blam") {
		t.Error("v2 list kept a removed word")
	}
}

func TestVersionMustGrow(cur realm, t *testing.T) {
	testing.SetOriginCaller(keeper)
	Update(cross(cur), 5, salt1, csv(salt1, "zorkle"), "", "")
	uassert.AbortsWithMessage(t, cur, "version must grow", func() {
		Update(cross(cur), 5, salt2, csv(salt2, "zorkle"), "", "")
	})
}
