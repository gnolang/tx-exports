package tavernboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	posterAddr = address("g1jg8mtutu9khhfwc07hxhtcxt8kqmkxmpg33c6u")
	hunterAddr = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	thirdAddr  = address("g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j")
)

func resetTestState() {
	quests = nil
	notes = nil
	mugs = 0
	tips = 0
	nextQuestID = 0
	nextNoteID = 0
}

// expectPanic fails the test unless fn panics. Panics from crossing
// calls are aborts, caught with Gno's revive() (recover cannot catch
// them); see gno.land/p/nt/uassert/v0.
func expectPanic(t *testing.T, msg string, fn func()) {
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic (%s), got none", msg)
	}
}

// NOTE: testing.SetRealm / testing.SetOriginSend set the realm for the
// CURRENT frame, so they must be called directly in the test function
// body (as below), never through a helper — a helper's frame is gone
// by the time the realm function runs. See
// gnovm/tests/stdlibs/testing/context_testing.gno.

// realmAddr is this realm's own address in the test machine.
func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard")
}

// balanceOf returns the ugnot balance of addr in the test machine.
func balanceOf(addr address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(addr, "ugnot")
}

// fundRealm gives the realm coins so escrow payouts can be tested.
func fundRealm() {
	testing.IssueCoins(realmAddr(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
}

func TestPostQuest(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	id := PostQuest(cross(cur), "Fix the tavern sign", "Repaint the wooden sign by the door.")
	if id != 1 {
		t.Fatalf("PostQuest id: %d != 1", id)
	}
	if QuestCount(cross(cur)) != 1 {
		t.Fatalf("QuestCount: %d != 1", QuestCount(cross(cur)))
	}
	if OpenQuestCount(cross(cur)) != 1 {
		t.Fatalf("OpenQuestCount: %d != 1", OpenQuestCount(cross(cur)))
	}
	got := GetQuest(cross(cur), 1)
	if !strings.Contains(got, "Fix the tavern sign") || !strings.Contains(got, "5000ugnot") || !strings.Contains(got, "open") {
		t.Fatalf("GetQuest unexpected: %q", got)
	}
}

func TestPostQuestRequiresSend(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "post without send", func() {
		PostQuest(cross(cur), "No reward quest", "details")
	})
}

func TestPostQuestValidation(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	expectPanic(t, "empty title", func() {
		PostQuest(cross(cur), "   ", "details")
	})
	longDetails := ""
	for i := 0; i < 501; i++ {
		longDetails += "x"
	}
	expectPanic(t, "details too long", func() {
		PostQuest(cross(cur), "Title", longDetails)
	})
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 999)))
	expectPanic(t, "reward below minimum", func() {
		PostQuest(cross(cur), "Title", "details")
	})
}

func TestClaimFlow(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	PostQuest(cross(cur), "Find the lost lute", "A gnome lost his lute in the cellar.")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "poster claims own quest", func() {
		ClaimQuest(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	msg := ClaimQuest(cross(cur), 1)
	if !strings.Contains(msg, "claimed") {
		t.Fatalf("ClaimQuest msg unexpected: %q", msg)
	}
	if OpenQuestCount(cross(cur)) != 0 {
		t.Fatalf("OpenQuestCount after claim: %d != 0", OpenQuestCount(cross(cur)))
	}
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "claim already claimed quest", func() {
		ClaimQuest(cross(cur), 1)
	})
}

func TestCompleteFlowPaysHunter(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	PostQuest(cross(cur), "Brew a strong ale", "Needs a master brewer.")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), 1)
	before := balanceOf(hunterAddr)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	msg := CompleteQuest(cross(cur), 1)
	if !strings.Contains(msg, "5000ugnot") {
		t.Fatalf("CompleteQuest msg unexpected: %q", msg)
	}
	after := balanceOf(hunterAddr)
	if after-before != 5000 {
		t.Fatalf("hunter balance delta: %d != 5000", after-before)
	}
	if !strings.Contains(GetQuest(cross(cur), 1), "completed") {
		t.Fatalf("quest not completed: %q", GetQuest(cross(cur), 1))
	}
	expectPanic(t, "complete already completed quest", func() {
		CompleteQuest(cross(cur), 1)
	})
}

func TestCompleteByNonPosterPanics(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 4000)))
	PostQuest(cross(cur), "Sweep the floor", "")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), 1)
	expectPanic(t, "hunter completes quest", func() {
		CompleteQuest(cross(cur), 1)
	})
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3000)))
	PostQuest(cross(cur), "Polish the mugs", "")
	before := balanceOf(posterAddr)
	testing.SetOriginSend(chain.Coins{})
	msg := CancelQuest(cross(cur), 1)
	if !strings.Contains(msg, "refunded") {
		t.Fatalf("CancelQuest msg unexpected: %q", msg)
	}
	after := balanceOf(posterAddr)
	if after-before != 3000 {
		t.Fatalf("poster refund delta: %d != 3000", after-before)
	}
	if !strings.Contains(GetQuest(cross(cur), 1), "cancelled") {
		t.Fatalf("quest not cancelled: %q", GetQuest(cross(cur), 1))
	}
}

func TestCancelClaimedPanics(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3000)))
	PostQuest(cross(cur), "Tune the piano", "")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	expectPanic(t, "cancel claimed quest", func() {
		CancelQuest(cross(cur), 1)
	})
}

func TestUnclaimFlow(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000)))
	PostQuest(cross(cur), "Count the barrels", "")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	expectPanic(t, "poster unclaims", func() {
		UnclaimQuest(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	UnclaimQuest(cross(cur), 1)
	if OpenQuestCount(cross(cur)) != 1 {
		t.Fatalf("OpenQuestCount after unclaim: %d != 1", OpenQuestCount(cross(cur)))
	}
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	ClaimQuest(cross(cur), 1)
	if !strings.Contains(GetQuest(cross(cur), 1), "claimed") {
		t.Fatalf("re-claim failed: %q", GetQuest(cross(cur), 1))
	}
}

func TestNotes(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{})
	id := PostNote(cross(cur), "Best mead on the chain!")
	if id != 1 {
		t.Fatalf("PostNote id: %d != 1", id)
	}
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	PostNote(cross(cur), "The bard plays at dusk.")
	if NoteCount(cross(cur)) != 2 {
		t.Fatalf("NoteCount: %d != 2", NoteCount(cross(cur)))
	}
	expectPanic(t, "empty note", func() {
		PostNote(cross(cur), "   ")
	})
}

func TestMugsAndTips(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{})
	if ServeMug(cross(cur)) != 1 || ServeMug(cross(cur)) != 2 {
		t.Fatalf("ServeMug counts wrong")
	}
	if MugsServed(cross(cur)) != 2 {
		t.Fatalf("MugsServed: %d != 2", MugsServed(cross(cur)))
	}
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 700)))
	if TipTavern(cross(cur)) != 700 {
		t.Fatalf("TipsTotal after first tip wrong")
	}
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 300)))
	if TipTavern(cross(cur)) != 1000 {
		t.Fatalf("TipsTotal after second tip wrong")
	}
	if TipsTotal(cross(cur)) != 1000 {
		t.Fatalf("TipsTotal: %d != 1000", TipsTotal(cross(cur)))
	}
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	PostQuest(cross(cur), "Find the lost lute", "A gnome lost his lute in the cellar.")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CompleteQuest(cross(cur), 1)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000)))
	PostQuest(cross(cur), "Second quest", "")
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	testing.SetOriginSend(chain.Coins{})
	PostNote(cross(cur), "Best mead on the chain!")
	ServeMug(cross(cur))
	out := Render("")
	for _, want := range []string{
		"Tavern Board", "Find the lost lute", "Second quest",
		"Hall of fame", "Leaderboard", "Best mead on the chain!",
		"Mugs served: 1", "Completed: 1",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render missing %q\n---\n%s", want, out)
		}
	}
}
