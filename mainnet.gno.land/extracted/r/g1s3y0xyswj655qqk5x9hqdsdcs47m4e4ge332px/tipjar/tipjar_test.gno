package tipjar

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	bouncer "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncer"
)

func TestTipAllowedAndBlocked(cur realm, t *testing.T) {
	owner := chain.PackageAddress("gno.land/r/test/tipper")
	creator := chain.PackageAddress("gno.land/r/test/creator")
	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "Tip limit", "Max 5 GNOT per tip", "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/tipjar", "tipjar.tip", 5000000, 0, 0, 0, "", "", "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/tipjar", 0, 0, "")
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/tipjar"), chain.Coins{{Denom: "ugnot", Amount: 10000000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	decision := Tip(cross(cur), "tip-1", creator)
	if !strings.Contains(decision, "\"decision\":\"ALLOW\"") {
		t.Fatalf("expected ALLOW, got %s", decision)
	}
	if got := banker.NewReadonlyBanker().GetCoin(creator, "ugnot"); got != 2000000 {
		t.Fatalf("creator balance = %d, want 2000000", got)
	}
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 9000000}})
	result := revive(func() { Tip(cross(cur), "tip-2", creator) })
	if result == nil {
		t.Fatalf("expected blocked tip to abort")
	}
	if got := banker.NewReadonlyBanker().GetCoin(creator, "ugnot"); got != 2000000 {
		t.Fatalf("creator balance after block = %d, want 2000000", got)
	}
}
