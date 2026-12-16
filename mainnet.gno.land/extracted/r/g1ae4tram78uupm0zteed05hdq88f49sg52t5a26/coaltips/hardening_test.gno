package coaltips

import (
	"strings"
	"testing"
)

func TestRenderNeverEchoesUserInput(t *testing.T) {
	out := Render("account/](https://evil.example) **x**")
	if strings.Contains(out, "evil.example") || !strings.HasPrefix(out, "# Not found") {
		t.Fatal("tip jar page echoed user input: " + out)
	}
}

func TestWithdrawTakesNoCoins(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	testing.SetOriginSend(chainCoins("ugnot", 3))
	mustAbort(t, "takes no coins", func() { Withdraw(cross(cur), tvAddr00, fresh, 1, 5, nil) })
	testing.SetOriginSend(nil)
}
