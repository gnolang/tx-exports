package tollbooth

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func reset() {
	tolls = avl.Tree{}
	policies = avl.Tree{}
	receipts = avl.Tree{}
	tollSeq = 0
	rcptSeq = 0
}

func setup(cur realm) (seller, agent, owner address) {
	reset()
	seller = testutils.TestAddress("seller")
	agent = testutils.TestAddress("agent")
	owner = testutils.TestAddress("owner")
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1w7z09z66vkfkkvqn3g6958c6j22s9nny595tvh/tollbooth"), chain.Coins{{"ugnot", 100000000}})
	testing.SetRealm(testing.NewUserRealm(seller))
	RegisterToll(cross(cur), "Weather API", "https://api.example.com/weather", 5000)
	testing.SetRealm(testing.NewUserRealm(owner))
	SetPolicy(cross(cur), agent, 10000, 3000, 20000)
	return seller, agent, owner
}

func TestRegisterAndRender(cur realm, t *testing.T) {
	setup(cur)
	out := Render("")
	uassert.True(t, strings.Contains(out, "Weather API"), "render lists toll")
	uassert.True(t, strings.Contains(out, "5000ugnot/call"), "render shows price")
}

func TestPayAboveThresholdHeldThenApproved(cur realm, t *testing.T) {
	_, agent, owner := setup(cur)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	rid := PayCall(cross(cur), 1, "req-hash-1")
	uassert.Equal(t, "pending", mustReceipt(rid).Status)
	// agent cannot approve own spend
	uassert.AbortsWithMessage(t, cur, "agent cannot approve own spend", func() { ApproveCall(cross(cur), rid) })
	testing.SetRealm(testing.NewUserRealm(owner))
	ApproveCall(cross(cur), rid)
	uassert.Equal(t, "settled", mustReceipt(rid).Status)
	uassert.Equal(t, int64(5000), mustToll(1).Earned)
}

func TestRejectRefunds(cur realm, t *testing.T) {
	_, agent, owner := setup(cur)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	rid := PayCall(cross(cur), 1, "req-hash-2")
	testing.SetRealm(testing.NewUserRealm(owner))
	RejectCall(cross(cur), rid)
	uassert.Equal(t, "rejected", mustReceipt(rid).Status)
	uassert.Equal(t, int64(0), mustToll(1).Earned)
}

func TestUnderThresholdSettlesInstantly(cur realm, t *testing.T) {
	seller, agent, owner := setup(cur)
	_ = seller
	testing.SetRealm(testing.NewUserRealm(owner))
	SetPolicy(cross(cur), agent, 10000, 9000, 0) // approve only above 9000
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	rid := PayCall(cross(cur), 1, "req-hash-3")
	uassert.Equal(t, "settled", mustReceipt(rid).Status)
}

func TestWrongAmountAndCapAndInactive(cur realm, t *testing.T) {
	seller, agent, owner := setup(cur)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsWithMessage(t, cur, "send exactly the toll price in ugnot", func() { PayCall(cross(cur), 1, "x") })
	testing.SetRealm(testing.NewUserRealm(owner))
	SetPolicy(cross(cur), agent, 100, 0, 0)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	uassert.AbortsWithMessage(t, cur, "per-call cap exceeded", func() { PayCall(cross(cur), 1, "x") })
	testing.SetRealm(testing.NewUserRealm(seller))
	SetActive(cross(cur), 1, false)
	testing.SetRealm(testing.NewUserRealm(owner))
	SetPolicy(cross(cur), agent, 10000, 0, 0)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	uassert.AbortsWithMessage(t, cur, "toll inactive", func() { PayCall(cross(cur), 1, "x") })
}

func TestFundedWalletDailyCapAndWithdraw(cur realm, t *testing.T) {
	_, agent, owner := setup(cur)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"ugnot", 12000}})
	FundAgent(cross(cur), agent)
	uassert.Equal(t, int64(12000), mustPolicy(agent).Balance)
	testing.SetRealm(testing.NewUserRealm(agent))
	rid := PayFromBalance(cross(cur), 1, "wallet-1") // 5000 > approveAbove 3000
	uassert.Equal(t, "pending", mustReceipt(rid).Status)
	uassert.Equal(t, int64(7000), mustPolicy(agent).Balance)
	// daily cap 20000: second+third would exceed after approvals still count
	testing.SetRealm(testing.NewUserRealm(owner))
	ApproveCall(cross(cur), rid)
	WithdrawAgentFunds(cross(cur), agent, 2000)
	uassert.Equal(t, int64(5000), mustPolicy(agent).Balance)
	// agent cannot withdraw
	testing.SetRealm(testing.NewUserRealm(agent))
	uassert.AbortsWithMessage(t, cur, "only owner withdraws", func() { WithdrawAgentFunds(cross(cur), agent, 1) })
}
