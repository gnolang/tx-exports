// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"
	"time"

	proofly "gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/proofly3"
)

var (
	creator  = address("g1creator000000000000000000000000000000000")
	alice    = address("g1alice00000000000000000000000000000000000")
	bob      = address("g1bob0000000000000000000000000000000000000")
	platform = address("g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma")
	realmAddr = chain.PackageAddress("gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/proofly3")
	readonly  = banker.NewReadonlyBanker()
)

func setTime(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

func main(cur realm) {
	testing.SetHeight(1000)
	setTime(1000)
	testing.IssueCoins(creator, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(alice, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(bob, chain.Coins{{"ugnot", 100_000_000}})

	// Deposit test-c1: pool 10 + fee 1 + gas 2 = 13 GNOT, winners 2, end at 900 (past).
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{{"ugnot", 13_000_000}})
	proofly.Deposit(cross(cur), "test-c1", 10_000_000, 1_000_000, 2_000_000, 2, 900)
	fmt.Println("platform after deposit:", readonly.GetCoin(platform, "ugnot"))
	fmt.Println("realm after deposit:", readonly.GetCoin(realmAddr, "ugnot"))
	fmt.Println("campaign pool:", proofly.GetCampaign("test-c1").Pool)

	// Alice joins with the 1 GNOT fee; rebate 1,000,000 (initial value).
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	proofly.Join(cross(cur), "test-c1")
	fmt.Println("alice balance after join:", readonly.GetCoin(alice, "ugnot"))
	fmt.Println("platform after join:", readonly.GetCoin(platform, "ugnot"))
	fmt.Println("gas left:", proofly.GetCampaign("test-c1").GasBudget)

	// Bob joins.
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	proofly.Join(cross(cur), "test-c1")
	fmt.Println("entries:", proofly.GetCampaign("test-c1").EntryCount)

	// Draw by the creator at time 1000 (after end 900).
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{})
	proofly.Draw(cross(cur), "test-c1")
	fmt.Println("drawn:", proofly.GetCampaign("test-c1").Drawn)
	fmt.Println("winners:", proofly.GetCampaign("test-c1").Winners)

	// Both winners claim 5 GNOT each.
	testing.SetOriginCaller(alice)
	proofly.Claim(cross(cur), "test-c1")
	fmt.Println("alice balance after claim:", readonly.GetCoin(alice, "ugnot"))
	testing.SetOriginCaller(bob)
	proofly.Claim(cross(cur), "test-c1")
	fmt.Println("bob balance after claim:", readonly.GetCoin(bob, "ugnot"))
	fmt.Println("realm after claims:", readonly.GetCoin(realmAddr, "ugnot"))
	fmt.Println("render:", proofly.Render("campaign/test-c1"))
}
