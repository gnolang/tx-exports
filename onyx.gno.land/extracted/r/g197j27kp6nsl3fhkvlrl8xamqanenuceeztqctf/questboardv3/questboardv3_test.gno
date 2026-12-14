package questboardv3

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	poster = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	hunter = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	other  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
)

func mustPanic(cur realm, t *testing.T, msg string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Errorf("expected abort %q, got none", msg)
		return
	}
	got, ok := r.(string)
	if !ok {
		if err, isErr := r.(error); isErr {
			got = err.Error()
			ok = true
		}
	}
	if !ok || got != msg {
		t.Errorf("expected abort %q, got %v", msg, r)
	}
}

func post(cur realm, title string, amount int64) int {
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g197j27kp6nsl3fhkvlrl8xamqanenuceeztqctf/questboardv3"), chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	return PostQuest(cross(cur), title, "details")
}

func balance(cur realm, who address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(who, "ugnot")
}

func TestEscrowHappyPathPaysHunter(cur realm, t *testing.T) {
	id := post(cur, "Write docs", 5000)
	if find(id).Reward != 5000 {
		t.Fatalf("escrow = %d, want 5000", find(id).Reward)
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "ipfs://proof-hash")
	before := balance(cur, hunter)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)
	if got := balance(cur, hunter) - before; got != 5000 {
		t.Errorf("hunter paid %d ugnot, want 5000", got)
	}
	if rep[hunter] < 1 || earned[hunter] < 5000 {
		t.Errorf("rep/earned = %d/%d, want 1/5000", rep[hunter], earned[hunter])
	}
	out := Render("")
	if !strings.Contains(out, "Write docs") || !strings.Contains(out, "5000 ugnot paid out") {
		t.Errorf("render wrong:\n%s", out)
	}
	// Double-approve must abort: escrow cannot be paid twice.
	mustPanic(cur, t, "quest not submitted", func() { ApproveQuest(cross(cur), id) })
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	id := post(cur, "Cancel me", 7000)
	before := balance(cur, poster)
	CancelQuest(cross(cur), id)
	if got := balance(cur, poster) - before; got != 7000 {
		t.Errorf("poster refunded %d, want 7000", got)
	}
	if find(id).Status != "cancelled" {
		t.Errorf("status = %s", find(id).Status)
	}
	mustPanic(cur, t, "only open quests can be cancelled", func() { CancelQuest(cross(cur), id) })
}

func TestGuards(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	mustPanic(cur, t, "title required", func() { PostQuest(cross(cur), "  ", "x") })
	mustPanic(cur, t, "title too long (max 80 chars)", func() { PostQuest(cross(cur), strings.Repeat("a", 81), "x") })
	testing.SetOriginSend(chain.Coins{})
	mustPanic(cur, t, "send exactly one positive ugnot amount as escrow, e.g. -send 1000000ugnot", func() { PostQuest(cross(cur), "No escrow", "x") })
	id := post(cur, "Guard quest", 100)
	mustPanic(cur, t, "poster cannot claim own quest", func() { ClaimQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	mustPanic(cur, t, "quest not open", func() { ClaimQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(cur, t, "only hunter can submit proof", func() { SubmitProof(cross(cur), id, "proof") })
	mustPanic(cur, t, "only hunter can abandon", func() { AbandonQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(hunter))
	mustPanic(cur, t, "proof required", func() { SubmitProof(cross(cur), id, " ") })
	SubmitProof(cross(cur), id, "proof1")
	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(cur, t, "only poster can approve", func() { ApproveQuest(cross(cur), id) })
	mustPanic(cur, t, "quest not found", func() { ClaimQuest(cross(cur), 999999) })
}

func TestRejectAbandonAndViews(cur realm, t *testing.T) {
	id := post(cur, "Retry *quest* [x]", 250)
	if out := Render("open"); !strings.Contains(out, "Retry \\*quest\\* \\[x\\]") {
		t.Errorf("markdown not escaped:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	AbandonQuest(cross(cur), id)
	if find(id).Status != "open" || string(find(id).Hunter) != "" {
		t.Errorf("abandon failed: %+v", find(id))
	}
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "bad proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	RejectQuest(cross(cur), id)
	if find(id).Status != "claimed" || find(id).Proof != "" {
		t.Errorf("after reject: %+v", find(id))
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	SubmitProof(cross(cur), id, "good proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)
	for _, want := range []string{"Stats:", "locked in escrow", "Hunter leaderboard", "Activity log"} {
		if !strings.Contains(Render(""), want) {
			t.Errorf("board missing %q", want)
		}
	}
	if !strings.Contains(Render("leaderboard"), string(hunter)) {
		t.Errorf("leaderboard missing hunter")
	}
	if !strings.Contains(Render("events"), "abandoned") {
		t.Errorf("events missing abandoned")
	}
	if !strings.Contains(Render("hunter/"+string(hunter)), "Approved:") {
		t.Errorf("hunter profile wrong")
	}
	if !strings.Contains(GetQuest(id), "approved") {
		t.Errorf("GetQuest wrong: %s", GetQuest(id))
	}
}
