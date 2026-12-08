package lanternpost

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	sender = testutils.TestAddress("sender")
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	carol  = testutils.TestAddress("carol")
)

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g1wnt7866vwpzjnrjk00dnuglg8c9avqffrjh6ul/lanternpost")
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf(Denom)
}

// createAs stages a direct user call with -send, mirroring the chain
// moving the coins into the realm before the call.
func createAs(cur realm, from address, msg, hash string, slots, mode int, expiry, send int64) uint64 {
	coins := chain.NewCoins(chain.NewCoin(Denom, send))
	testing.IssueCoins(realmAddr(), coins)
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(coins)
	id := CreateDrop(cross(cur), msg, hash, slots, mode, expiry)
	testing.SetOriginSend(nil)
	return id
}

func claimAs(cur realm, from address, id uint64, answer string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return Claim(cross(cur), id, answer)
}

func TestEqualSplitAndClaim(cur realm, t *testing.T) {
	id := createAs(cur, sender, "happy new year", HashAnswer("Mochi Moon"), 3, ModeEqual, 3600, 1000000)
	// shares: 333334, 333333, 333333
	if got := claimAs(cur, alice, id, "  mochi   moon "); got != 333334 {
		t.Fatalf("alice share %d != 333334", got)
	}
	if balance(alice) != 333334 {
		t.Fatalf("alice balance %d", balance(alice))
	}
	if got := claimAs(cur, bob, id, "mochi moon"); got != 333333 {
		t.Fatalf("bob share %d", got)
	}
	if got := claimAs(cur, carol, id, "mochi moon"); got != 333333 {
		t.Fatalf("carol share %d", got)
	}
	if Held() != 0 {
		t.Fatalf("held %d != 0 after full claim", Held())
	}
}

func TestWrongAnswerAndDoubleClaim(cur realm, t *testing.T) {
	id := createAs(cur, sender, "secret", HashAnswer("open sesame"), 2, ModeEqual, 3600, 2000)
	uassert.AbortsContains(t, cur, "wrong pass-phrase", func() { claimAs(cur, alice, id, "wrong") })
}

func TestDoubleClaimPanics(cur realm, t *testing.T) {
	id := createAs(cur, sender, "public", "", 2, ModeEqual, 3600, 2000)
	claimAs(cur, alice, id, "")
	uassert.AbortsContains(t, cur, "already claimed", func() { claimAs(cur, alice, id, "") })
}

func TestSenderCannotClaim(cur realm, t *testing.T) {
	id := createAs(cur, sender, "public", "", 1, ModeEqual, 3600, 1000)
	uassert.AbortsContains(t, cur, "sender cannot claim", func() { claimAs(cur, sender, id, "") })
}

func TestLuckySharesSumExact(t *testing.T) {
	for _, total := range []int64{100, 999999, 1000000, 123456789} {
		for _, slots := range []int{1, 2, 5, 10, 100} {
			if total < int64(slots) {
				continue
			}
			shares := luckyShares(total, slots, sender, 7, 42)
			var sum int64
			for _, s := range shares {
				if s < 1 {
					t.Fatalf("share < 1: total=%d slots=%d", total, slots)
				}
				sum += s
			}
			if sum != total {
				t.Fatalf("sum %d != total %d (slots %d)", sum, total, slots)
			}
		}
	}
}

func TestCancelRefundsSender(cur realm, t *testing.T) {
	before := balance(sender)
	id := createAs(cur, sender, "oops", "", 5, ModeLucky, 3600, 500000)
	testing.SetRealm(testing.NewUserRealm(sender))
	testing.SetOriginCaller(sender)
	testing.SetOriginSend(nil)
	if got := Cancel(cross(cur), id); got != 500000 {
		t.Fatalf("cancel refund %d", got)
	}
	if balance(sender) != before+500000 {
		t.Fatalf("sender balance %d want %d", balance(sender), before+500000)
	}
}

func TestRefundAfterExpiry(cur realm, t *testing.T) {
	id := createAs(cur, sender, "short", "", 2, ModeEqual, 60, 10000)
	claimAs(cur, alice, id, "")
	testing.SkipHeights(100) // advance block time past expiry
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	before := balance(sender)
	if got := Refund(cross(cur), id); got != 5000 {
		t.Fatalf("refund %d != 5000", got)
	}
	if balance(sender) != before+5000 {
		t.Fatalf("sender not refunded")
	}
}

func TestRender(t *testing.T) {
	out := Render("")
	if len(out) == 0 {
		t.Fatalf("empty render")
	}
	if Render("999999") == "" {
		t.Fatalf("missing drop render empty")
	}
}
