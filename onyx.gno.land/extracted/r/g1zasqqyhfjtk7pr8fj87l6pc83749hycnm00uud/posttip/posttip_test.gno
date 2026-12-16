package posttip

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	supporter1 = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	supporter2 = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	creator1   = address("g1zasqqyhfjtk7pr8fj87l6pc83749hycnm00uud")
)

func reset() {
	tips = nil
	profiles = map[address]Profile{}
}

func tipFrom(cur realm, t *testing.T, from address, creator address, amount int64, msg string, link string) int64 {
	t.Helper()
	realmAddr := chain.PackageAddress("gno.land/r/g1zasqqyhfjtk7pr8fj87l6pc83749hycnm00uud/posttip")
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: Denom, Amount: amount}})
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: amount}})
	testing.SetRealm(testing.NewUserRealm(from))
	return SendTip(cross(cur), creator, msg, link)
}

func TestSendTipForwardsToCreator(cur realm, t *testing.T) {
	reset()
	id := tipFrom(cur, t, supporter1, creator1, 2000000, "great post", "https://x.com/example/status/1")
	if id != 1 {
		t.Fatalf("tip id %d != 1", id)
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if got := banker_.GetCoin(creator1, Denom); got != 2000000 {
		t.Fatalf("creator balance %d != 2000000", got)
	}
	if got := banker_.GetCoin(chain.PackageAddress("gno.land/r/g1zasqqyhfjtk7pr8fj87l6pc83749hycnm00uud/posttip"), Denom); got != 0 {
		t.Fatalf("jar should hold nothing, holds %d", got)
	}
	if TipCount() != 1 || TotalTipped() != 2000000 || CreatorTotal(creator1) != 2000000 {
		t.Fatalf("totals wrong: count=%d total=%d creator=%d", TipCount(), TotalTipped(), CreatorTotal(creator1))
	}
}

func TestLeaderboardAndRender(cur realm, t *testing.T) {
	reset()
	tipFrom(cur, t, supporter1, creator1, 1000000, "first", "")
	tipFrom(cur, t, supporter2, creator1, 3000000, "bigger", "https://x.com/example/status/2")
	tipFrom(cur, t, supporter1, creator1, 500000, "again", "")

	board := topSupporters(creator1)
	if len(board) != 2 {
		t.Fatalf("supporters %d != 2", len(board))
	}
	if board[0].Addr != supporter2 || board[0].Total != 3000000 {
		t.Fatalf("rank 1 wrong: %+v", board[0])
	}
	if board[1].Addr != supporter1 || board[1].Total != 1500000 || board[1].Count != 2 {
		t.Fatalf("rank 2 wrong: %+v", board[1])
	}

	home := Render("")
	if !strings.Contains(home, "PostTip Jar") || !strings.Contains(home, "4.5 GNOT") {
		t.Fatalf("home render missing totals:\n%s", home)
	}
	page := Render("creator/" + creator1.String())
	if !strings.Contains(page, "Top supporters") || !strings.Contains(page, "view post") {
		t.Fatalf("creator render missing sections:\n%s", page)
	}
}

func TestProfile(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(creator1))
	SetProfile(cross(cur), "Ayush", "building in public")
	name, bio := ProfileOf(creator1)
	if name != "Ayush" || bio != "building in public" {
		t.Fatalf("profile wrong: %q %q", name, bio)
	}
}

func TestCleanAndFormat(t *testing.T) {
	if got := clean("a|b\nc<d>", 280); got != "a/b c(d)" {
		t.Fatalf("clean wrong: %q", got)
	}
	if got := gnot(1500000); got != "1.5 GNOT" {
		t.Fatalf("gnot wrong: %q", got)
	}
	if got := gnot(2000000); got != "2 GNOT" {
		t.Fatalf("gnot wrong: %q", got)
	}
}
