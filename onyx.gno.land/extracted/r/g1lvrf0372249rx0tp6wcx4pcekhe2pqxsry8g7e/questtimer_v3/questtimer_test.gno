package questtimer_v3

import (
	"chain"
	"chain/banker"
	"os"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"
)

func TestQuestDeadlineTransitions(_ realm, t *testing.T) {
	now := time.Now()
	deadline := now.Add(time.Minute)
	if !canCompleteQuest("Open", deadline, now) {
		t.Fatal("an open quest should accept completion before the deadline")
	}
	if canCompleteQuest("Open", deadline, now.Add(2*time.Minute)) {
		t.Fatal("completion after deadline must be rejected")
	}
	if !canExpireQuest("Open", deadline, now.Add(2*time.Minute)) {
		t.Fatal("an open quest should expire at/after deadline")
	}
	if canExpireQuest("Completed", deadline, now.Add(2*time.Minute)) {
		t.Fatal("completed quest must not expire")
	}
}

// TestQuestExpiryRefundAndEarlyCompletionCancel moves real mock-bank coins
// through both quest settlement paths: expiry refunds the poster and pays
// the keeper; early completion refunds the Bellringer tip to the poster.
func TestQuestExpiryRefundAndEarlyCompletionCancel(cur realm, t *testing.T) {
	poster := testutils.TestAddress("quest-expiry-poster")
	keeper := testutils.TestAddress("quest-expiry-keeper")
	questAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/questtimer_v3")
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
	reward := int64(10000)

	testing.IssueCoins(questAddress, chain.NewCoins(chain.NewCoin("ugnot", reward+QUEST_TIP)))
	testing.SetOriginCaller(poster)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward+QUEST_TIP)))
	testing.SetRealm(testing.NewUserRealm(poster))
	expiringBellID := PostQuestIn(cross(cur), "expired coin-flow quest", 60, reward)

	os.Sleep(2 * time.Minute)

	testing.SetOriginCaller(keeper)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(keeper))
	Expire(cross(cur))

	bank := banker.NewReadonlyBanker()
	if got := bank.GetCoin(poster, "ugnot"); got != reward {
		t.Fatalf("expired quest poster refund: got %d ugnot, want %d", got, reward)
	}
	if got := bank.GetCoin(keeper, "ugnot"); got != QUEST_TIP {
		t.Fatalf("expiry keeper tip: got %d ugnot, want %d", got, QUEST_TIP)
	}
	if got := GetQuest().Status; got != "Expired" {
		t.Fatalf("quest status: got %q, want Expired", got)
	}
	expiredBell := bellringer.GetBell(expiringBellID)
	if expiredBell.Status != "Rung" || expiredBell.Ringer != keeper {
		t.Fatalf("expiry bell settlement: status=%q ringer=%q", expiredBell.Status, expiredBell.Ringer)
	}

	// A second quest completes before its deadline. CancelFromRealm returns
	// the reserved tip to the quest realm, which forwards it to its poster
	// before the reward is sent to the completer.
	poster2 := testutils.TestAddress("quest-poster2")
	completer := testutils.TestAddress("quest-complete2")
	reward2 := int64(12000)
	testing.IssueCoins(questAddress, chain.NewCoins(chain.NewCoin("ugnot", reward2+QUEST_TIP)))
	testing.SetOriginCaller(poster2)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward2+QUEST_TIP)))
	testing.SetRealm(testing.NewUserRealm(poster2))
	completedBellID := PostQuest(cross(cur), "completed coin-flow quest", time.Now().Add(5*time.Minute), reward2)

	testing.SetOriginCaller(completer)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(completer))
	Complete(cross(cur))

	bank = banker.NewReadonlyBanker()
	if got := bank.GetCoin(poster2, "ugnot"); got != QUEST_TIP {
		t.Fatalf("early-cancel tip refund to poster: got %d ugnot, want %d", got, QUEST_TIP)
	}
	if got := bank.GetCoin(completer, "ugnot"); got != reward2 {
		t.Fatalf("quest reward payout: got %d ugnot, want %d", got, reward2)
	}
	if got := bank.GetCoin(questAddress, "ugnot"); got != 0 {
		t.Fatalf("quest realm should release both reward escrows, balance is %d", got)
	}
	if got := bank.GetCoin(bellAddress, "ugnot"); got != 0 {
		t.Fatalf("Bellringer should release both tips, balance is %d", got)
	}
	if got := GetQuest().Status; got != "Completed" {
		t.Fatalf("quest status: got %q, want Completed", got)
	}
	if got := bellringer.GetBell(completedBellID).Status; got != "Cancelled" {
		t.Fatalf("early completion bell status: got %q, want Cancelled", got)
	}
}
