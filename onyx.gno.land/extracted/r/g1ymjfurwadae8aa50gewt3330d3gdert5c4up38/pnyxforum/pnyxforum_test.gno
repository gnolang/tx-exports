package pnyxforum

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
	dao "gno.land/r/gov/dao"
	initv0 "gno.land/r/gov/dao/init/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const forumModule = "gno.land/r/g1ymjfurwadae8aa50gewt3330d3gdert5c4up38/pnyxforum"

var daoReady bool
var testProposalID int64 = -1

func resetState() {
	comments = nil
	nextCommentID = 0
	burned = 0
}

// setupDAO initialises the real GovDAO once per test run with alice
// as a member, and creates one real proposal. The DAO init can only
// run once: after the first init its allowlist no longer admits the
// init realm, so later tests reuse the proposal created here.
func setupDAO(cur realm, t *testing.T) int64 {
	t.Helper()
	if daoReady {
		return testProposalID
	}
	initv0.InitWithUsers(cross(cur), alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	pid, err := dao.CreateProposal(cross(cur), dao.NewProposalRequest("Raise validator rewards", "Pay validators more.", nil))
	if err != nil {
		t.Fatalf("creating test proposal should work, got: %v", err)
	}
	testProposalID = int64(pid)
	daoReady = true
	return testProposalID
}

// payAs simulates a direct maketx call that sends amount ugnot: it
// declares the send envelope and moves the coins to the forum realm,
// which is what the chain does before the called function runs. The
// caller's own balance is never read by the realm, so it needs no
// funding here.
func payAs(cur realm, t *testing.T, caller address, amount int64) {
	t.Helper()
	testing.IssueCoins(chain.PackageAddress(forumModule), chain.Coins{chain.NewCoin(denom, amount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, amount)})
	testing.SetRealm(testing.NewUserRealm(caller))
}

// realmBalance returns the forum realm's ugnot balance.
func realmBalance(cur realm) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(chain.PackageAddress(forumModule), denom)
}

// balanceOf returns one address's ugnot balance.
func balanceOf(addr address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(addr, denom)
}

func TestPostComment(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	balBefore := realmBalance(cur)

	payAs(cur, t, alice, postFee)
	id := PostComment(cross(cur), pid, "This is a thoughtful take on the proposal.")
	if id != 0 {
		t.Fatalf("first comment id should be 0, got %d", id)
	}
	if CommentCount() != 1 {
		t.Fatalf("CommentCount should be 1, got %d", CommentCount())
	}
	if CommentCountFor(pid) != 1 {
		t.Fatalf("CommentCountFor should be 1, got %d", CommentCountFor(pid))
	}
	if Burned() != postFee {
		t.Fatalf("Burned should be the post fee %d, got %d", postFee, Burned())
	}
	if realmBalance(cur) != balBefore+postFee {
		t.Fatalf("realm balance should have grown by the post fee, got %d, want %d", realmBalance(cur), balBefore+postFee)
	}
	c := GetComment(0)
	if c.ProposalID != pid || c.Author != alice || c.Text != "This is a thoughtful take on the proposal." || c.Tips != 0 {
		t.Fatalf("stored comment does not match what was posted: %+v", c)
	}

	payAs(cur, t, bob, postFee)
	id = PostComment(cross(cur), pid, "Second voice, disagreeing politely.")
	if id != 1 {
		t.Fatalf("second comment id should be 1, got %d", id)
	}
	if Burned() != 2*postFee {
		t.Fatalf("Burned should be two post fees, got %d", Burned())
	}
	latest := LatestComments(1)
	if len(latest) != 1 || latest[0].ID != 1 {
		t.Fatal("LatestComments(1) should return the newest comment first")
	}
	forProposal := CommentsFor(pid, 0, 10)
	if len(forProposal) != 2 || forProposal[0].ID != 1 || forProposal[1].ID != 0 {
		t.Fatal("CommentsFor should return the proposal thread newest first")
	}
}

func TestPostCommentNonexistentProposalPanics(cur realm, t *testing.T) {
	resetState()
	setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	urequire.AbortsWithMessage(t, cur, "proposal does not exist", func() {
		PostComment(cross(cur), 9999, "No such proposal.")
	})
	if CommentCount() != 0 {
		t.Fatal("failed post must not store a comment")
	}
	if Burned() != 0 {
		t.Fatal("failed post must not burn the fee")
	}
}

func TestPostCommentBadInputPanics(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	urequire.AbortsWithMessage(t, cur, "proposal id must be positive", func() {
		PostComment(cross(cur), -1, "Bad proposal id.")
	})
	urequire.AbortsWithMessage(t, cur, "comment text must not be empty", func() {
		PostComment(cross(cur), pid, "")
	})
	urequire.AbortsWithMessage(t, cur, "comment is too long", func() {
		PostComment(cross(cur), pid, strings.Repeat("x", maxCommentLen+1))
	})
	if CommentCount() != 0 {
		t.Fatal("failed posts must not store comments")
	}
}

func TestPostCommentWrongFeePanics(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)

	// No payment at all.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	urequire.AbortsWithMessage(t, cur, "payment must be at least 250000ugnot", func() {
		PostComment(cross(cur), pid, "Free post.")
	})

	// Underpaid.
	payAs(cur, t, alice, postFee-1)
	urequire.AbortsWithMessage(t, cur, "payment must be at least 250000ugnot", func() {
		PostComment(cross(cur), pid, "Cheap post.")
	})

	// Overpaid: exact fee only, so nothing strands in the realm.
	payAs(cur, t, alice, postFee+1)
	urequire.AbortsWithMessage(t, cur, "post fee is exactly 250000ugnot", func() {
		PostComment(cross(cur), pid, "Generous post.")
	})

	if CommentCount() != 0 {
		t.Fatal("failed posts must not store comments")
	}
	if Burned() != 0 {
		t.Fatal("failed posts must not burn anything")
	}
}

func TestTipComment(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	PostComment(cross(cur), pid, "Worth tipping.")

	tip := int64(150000)
	balBefore := realmBalance(cur)
	aliceBefore := balanceOf(alice)
	payAs(cur, t, bob, tip)
	total := TipComment(cross(cur), 0)
	if total != tip {
		t.Fatalf("tip total should be %d, got %d", tip, total)
	}
	c := GetComment(0)
	if c.Tips != tip {
		t.Fatalf("comment Tips should be %d, got %d", tip, c.Tips)
	}
	// The tip passed through the realm in full: its balance is unchanged.
	if realmBalance(cur) != balBefore {
		t.Fatalf("realm balance should be unchanged by a tip, got %d, want %d", realmBalance(cur), balBefore)
	}
	// The author actually received the tip.
	if balanceOf(alice) != aliceBefore+tip {
		t.Fatalf("author balance should have grown by the %d tip, got %d", tip, balanceOf(alice)-aliceBefore)
	}
	if TotalTips() != tip {
		t.Fatalf("TotalTips should be %d, got %d", tip, TotalTips())
	}

	// A second tip adds up.
	payAs(cur, t, carol, tip)
	total = TipComment(cross(cur), 0)
	if total != 2*tip {
		t.Fatalf("tip total should be %d after the second tip, got %d", 2*tip, total)
	}
}

func TestTipOwnCommentPanics(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	PostComment(cross(cur), pid, "My own words.")
	payAs(cur, t, alice, 150000)
	urequire.AbortsWithMessage(t, cur, "cannot tip your own comment", func() {
		TipComment(cross(cur), 0)
	})
	if GetComment(0).Tips != 0 {
		t.Fatal("failed tip must not change the tip total")
	}
}

func TestTipBadInputPanics(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	PostComment(cross(cur), pid, "Tippable.")

	payAs(cur, t, bob, minTip-1)
	urequire.AbortsWithMessage(t, cur, "payment must be at least 100000ugnot", func() {
		TipComment(cross(cur), 0)
	})
	urequire.AbortsWithMessage(t, cur, "comment id out of range", func() {
		TipComment(cross(cur), 99)
	})
	if GetComment(0).Tips != 0 {
		t.Fatal("failed tips must not change the tip total")
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	pid := setupDAO(cur, t)
	payAs(cur, t, alice, postFee)
	PostComment(cross(cur), pid, "Render me, please")
	payAs(cur, t, bob, 150000)
	TipComment(cross(cur), 0)

	home := Render("")
	if !strings.Contains(home, "Pnyx Forum") {
		t.Fatal("home render should carry the title")
	}
	if !strings.Contains(home, "Comments: 1") {
		t.Fatal("home render should show the comment count")
	}
	if !strings.Contains(home, "Burned: 0.250000 GNOT") {
		t.Fatal("home render should show the burned fee")
	}
	if !strings.Contains(home, "Render me, please") {
		t.Fatal("home render should list the comment")
	}

	thread := Render("proposal/" + int64String(pid))
	if !strings.Contains(thread, "Render me, please") {
		t.Fatal("proposal thread should show the comment")
	}
	if !strings.Contains(thread, "Tips: 0.150000 GNOT") {
		t.Fatal("proposal thread should show the tip total")
	}

	one := Render("comment/0")
	if !strings.Contains(one, "Render me, please") || !strings.Contains(one, alice.String()) {
		t.Fatal("comment render should show the text and the author")
	}

	missing := Render("comment/99")
	if !strings.Contains(missing, "Not found") {
		t.Fatal("unknown comment id should render Not found")
	}

	// Attacker-controlled path segments must never come back raw.
	nasty := Render("proposal/<script>alert(1)</script>")
	if strings.Contains(nasty, "<script>") {
		t.Fatal("render must not echo raw markup from the path")
	}
	nasty = Render("<img src=x onerror=alert(1)>")
	if strings.Contains(nasty, "<img") {
		t.Fatal("render must not echo raw markup from an unknown path")
	}
}

func TestRenderEmpty(t *testing.T) {
	resetState()
	home := Render("")
	if !strings.Contains(home, "No comments yet") {
		t.Fatal("empty home render should say no comments yet")
	}
	thread := Render("proposal/43")
	if !strings.Contains(thread, "No comments yet") {
		t.Fatal("empty proposal thread should say no comments yet")
	}
}

func int64String(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	if neg {
		return "-" + digits
	}
	return digits
}
