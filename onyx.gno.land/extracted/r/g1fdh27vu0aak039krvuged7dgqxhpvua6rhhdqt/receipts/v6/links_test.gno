package receipts

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// gnoweb turns a link that starts with ':' into dead text, so every link must
// carry the realm's absolute path.
func TestEveryLinkIsAbsolute(cur realm, t *testing.T) {
	reset()
	openIn(cur, "hack", 3600)
	for i := 0; i < 17; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		Record(cross(cur), "big", "file", strings.Repeat("a", 54)+padID(i), "")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Record(cross(cur), "hack", "file", helloHash, "")
	paths := []string{"", "r/1", "r/18", "v/1/" + helloHash, "v/18/" + helloHash, "h/" + helloHash,
		"e/big", "e/big?page=2", "e/hack", "a/" + alice.String(), "r/99", "v/99/" + helloHash}
	for _, path := range paths {
		out := Render(path)
		uassert.False(t, strings.Contains(out, "](:"), path+" has a relative link: "+out)
		uassert.False(t, strings.Contains(out, "\n| | |"), path+" has an empty table header")
	}
	uassert.True(t, strings.HasPrefix(base, "/r/"), base)
	uassert.True(t, strings.Contains(Render("r/1"), "("+base+":e/big)"), Render("r/1"))
}

func TestOpenedEventWithoutReceiptsIsOnHome(cur realm, t *testing.T) {
	reset()
	openIn(cur, "hack", 3600)
	home := Render("")
	uassert.True(t, strings.Contains(home, "events: **1**"), home)
	uassert.True(t, strings.Contains(home, "[hack]("+to("e/hack")+") · 0 receipt(s) · has a deadline"), home)
}

func TestHashPageRejectsNonHash(t *testing.T) {
	reset()
	out := Render("h/hello")
	uassert.True(t, strings.Contains(out, "This is not a SHA-256."), out)
	uassert.False(t, strings.Contains(out, "No receipt carries"), out)
}
