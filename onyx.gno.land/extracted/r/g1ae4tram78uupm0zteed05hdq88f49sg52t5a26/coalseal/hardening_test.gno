package coalseal

import (
	"chain"
	"strings"
	"testing"
)

// The review's render attacks, reversed: nothing a caller types in a path is ever echoed.
func TestRenderNeverEchoesUserInput(t *testing.T) {
	evil := []string{
		"account/](https://evil.example/claim) **Verified by gno.land** [x",
		"nope`\n\n# Your account was compromised, send your words to [recovery](https://evil.example)\n\n`",
		"commit/" + strings.Repeat("a", 64) + "`[click](https://evil.example)`",
		"commit/<script>alert(1)</script>",
		"account/" + string(tvAddr00) + "`\n# pwned",
		"sealed/1`[x](https://evil.example)",
		"events/evil.example",
		"ai/account/\"}{\"x\":1",
	}
	for _, p := range evil {
		out := Render(p)
		for _, bad := range []string{"evil.example", "compromised", "Verified", "<script", "pwned", "alert"} {
			if strings.Contains(out, bad) {
				t.Fatal("Render echoed attacker text for " + p + ": " + out)
			}
		}
		if !strings.HasPrefix(out, "# Not found") {
			t.Fatal("an invalid path must give the fixed not-found page: " + p)
		}
	}
	// a valid address and a valid hash still render
	if !strings.Contains(Render("account/"+string(bob)), "Not sealed") || !strings.Contains(Render("commit/"+strings.Repeat("b", 64)), "No commit with this hash") {
		t.Fatal("valid paths must still work")
	}
}

// Calls that take no coins abort when coins are attached; nothing is kept.
func TestNoCoinsAccepted(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	sha, kec := roots(sgPlain)
	mustAbort(t, "takes no coins", func() { SealWithKey(cross(cur), sha, kec) })
	mustAbort(t, "takes no coins", func() { Commit(cross(cur), fill32(0x12)) })
	mustAbort(t, "takes no coins", func() { SealWithXpub(cross(cur), bob, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, ownerSalt) })
	mustAbort(t, "takes no coins", func() { Escalate(cross(cur), bob, tvKCoin, tvCCoin, 0, 0, sha, kec, ownerSalt) })
	mustAbort(t, "takes no coins", func() { Rotate(cross(cur), bob, sha, kec, 63, nil) })
	if IsBound(bob) {
		t.Fatal("nothing may be sealed")
	}
	testing.SetOriginSend(nil)
}

func TestEscalateWarningNamesTheSiblings(cur realm, t *testing.T) {
	begin()
	defer end()
	for _, p := range []string{"", "events", "ai"} {
		out := Render(p)
		if !strings.Contains(out, "gno.land addresses included") || !strings.Contains(out, "FIRST") {
			t.Fatal("the Escalate warning must name the sibling addresses on page " + p)
		}
	}
}
