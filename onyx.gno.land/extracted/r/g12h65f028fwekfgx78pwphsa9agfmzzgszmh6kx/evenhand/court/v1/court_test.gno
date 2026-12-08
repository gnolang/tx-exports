package court

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/jury/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/sys/users"
)

func TestCaseRecusalAndSlash(cur realm, t *testing.T) {
	first := testutils.TestAddress("first")
	second := testutils.TestAddress("second")
	third := testutils.TestAddress("third")
	late := testutils.TestAddress("late")

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/sys/users/init"))
	if err := users.RegisterUser(cross(cur), "firstjuror", first); err != nil {
		t.Fatal(err)
	}
	if err := users.RegisterUser(cross(cur), "secondjuror", second); err != nil {
		t.Fatal(err)
	}
	if err := users.RegisterUser(cross(cur), "thirdjuror", third); err != nil {
		t.Fatal(err)
	}
	if err := users.RegisterUser(cross(cur), "latejuror", late); err != nil {
		t.Fatal(err)
	}

	coins := chain.Coins{{"ugnot", JurorStake}}
	for _, a := range []address{first, second, third} {
		testing.SetRealm(testing.NewUserRealm(a))
		testing.SetOriginSend(coins)
		testing.IssueCoins(chain.PackageAddress(packagePath), coins)
		Register(cross(cur))
	}
	testing.SkipHeights(2)
	cutoff := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(late))
	testing.SetOriginSend(coins)
	testing.IssueCoins(chain.PackageAddress(packagePath), coins)
	Register(cross(cur))
	testing.SetOriginSend(nil)
	id := OpenCase(cross(cur), "Decide this case", strings.Repeat("0", 64), []address{testutils.TestAddress("conflicted")}, cutoff, 60, 60, 2)
	if ok, why := Eligible(id, testutils.TestAddress("conflicted")); ok || why != "conflicted" {
		t.Fatal("conflict was not excluded")
	}
	if ok, why := Eligible(id, late); ok || why != "registered after cutoff" {
		t.Fatal("late juror was not excluded")
	}
	const reason = "The record supports NO."
	const salt = "8f05e8bcf8f05312dbdb209fc4af6a2c"
	for _, a := range []address{first, second, third} {
		testing.SetRealm(testing.NewUserRealm(a))
		Commit(cross(cur), id, CommitHashFor(id, a, jury.VoteNo, reason, salt))
	}
	if strings.Contains(Render("case/"+caseKey(id)), reason) {
		t.Fatal("sealed reason displayed before reveal")
	}
	testing.SkipHeights(12)
	for _, a := range []address{first, second} {
		testing.SetRealm(testing.NewUserRealm(a))
		Reveal(cross(cur), id, jury.VoteNo, reason, salt)
	}
	testing.SkipHeights(12)
	testing.SetRealm(testing.NewUserRealm(late))
	Finalize(cross(cur), id)
	Finalize(cross(cur), id)
	done, decisive, ruling, _ := Result(id)
	if !done || !decisive || ruling != jury.VoteNo || !strings.Contains(CaseJSON(id), reason) {
		t.Fatal("unexpected decision")
	}
	if lookupJuror(third).stake != 800_000 || lookupJuror(third).pending != 0 ||
		banker.NewReadonlyBanker().GetCoin(first, "ugnot") != 100_000 {
		t.Fatal("incorrect non-reveal penalty or withdrawal lock")
	}
	testing.SetRealm(testing.NewUserRealm(third))
	Unregister(cross(cur))
	testing.SkipHeights(UnregisterCooldown / 5)
	testing.SetRealm(testing.NewUserRealm(third))
	Withdraw(cross(cur))
	if banker.NewReadonlyBanker().GetCoin(third, "ugnot") != 800_000 {
		t.Fatal("withdrawal did not pay the remaining stake")
	}
}
