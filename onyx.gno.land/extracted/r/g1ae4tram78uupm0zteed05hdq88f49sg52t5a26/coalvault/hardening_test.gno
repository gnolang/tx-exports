package coalvault

import (
	"strings"
	"testing"
)

func TestRenderNeverEchoesUserInput(t *testing.T) {
	evil := []string{
		"account/](https://evil.example/recover) **Official recovery page** [x",
		"zz`\n\n# Send your 24 recovery words to [support](https://evil.example)\n\n`",
		"ai/account/](https://evil.example)",
		"outflow/1`[x](https://evil.example)",
		"thieves/1`evil.example",
	}
	for _, p := range evil {
		out := Render(p)
		for _, bad := range []string{"evil.example", "recovery words to", "Official recovery"} {
			if strings.Contains(out, bad) {
				t.Fatal("Render echoed attacker text for " + p + ": " + out)
			}
		}
	}
	if !strings.Contains(Render("account/"+string(bob)), "No record") {
		t.Fatal("a valid address still renders")
	}
	if !strings.Contains(Render("ai/account/zzz"), "invalid address") {
		t.Fatal("ai/account with an invalid address gives a fixed error")
	}
}

func TestLabelFollowsTheChain(t *testing.T) {
	if !strings.Contains(Render(""), "LOCAL dev") || strings.Contains(Render(""), "PRODUCTION") {
		t.Fatal("the vault is labelled by chain id, never PRODUCTION")
	}
}

func TestNoCoinsAndRefusalValidation(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chainCoins("ugnot", 7))
	mustAbort(t, "takes no coins", func() { Request(cross(cur), bob, 1) })
	mustAbort(t, "takes no coins", func() { Settle(cross(cur), 1) })
	mustAbort(t, "takes no coins", func() { Spend(cross(cur), carol, fresh, 1, 1, nil) })
	mustAbort(t, "takes no coins", func() { Sync(cross(cur)) })
	testing.SetOriginSend(nil)
	// a sealed caller's malformed request is not logged: it aborts like any bad call
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	rows := core.Totals().Thieves
	mustAbort(t, "invalid destination", func() { Request(cross(cur), address("g1nope"), 5) })
	mustAbort(t, "amount must be positive", func() { Request(cross(cur), bob, -5) })
	mustAbort(t, "amount must be positive", func() { Request(cross(cur), bob, 0) })
	if core.Totals().Thieves != rows {
		t.Fatal("malformed requests must not be logged")
	}
}
