package luckparcel

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testModule = "gno.land/r/g13rw568d8ln3a52x70r8syk4yxk4ue9k7rgkes3/luckparcel"

// NOTE on test mechanics (learned from gnovm/pkg/test/test.go + the
// atomicswap tests): testing.SetRealm mutates the CURRENT FRAME's realm in
// place, so it must be called directly in the test function body — never
// inside a helper — or cross(cur) will cross from the wrong realm and
// cur.Previous().IsUserCall() will be false. Same for SetOriginSend.
// Helpers below therefore never touch the realm; every crossing call is
// preceded by the two testing.* lines, in the test body.

func resetTestState() {
	parcels = nil
	gifts = nil
	grabs = nil
	grabbed = avl.Tree{}
	totalEscrow = 0
	totalGifted = 0
	totalGrabs = 0
	luckiestAmt = 0
	luckiestWho = address("")
}

func testSetup(t *testing.T) (pkgAddr, creator, alice, bob, carol, dave, erin address) {
	_ = t
	pkgAddr = chain.PackageAddress(testModule)
	creator = testutils.TestAddress("creator")
	alice = testutils.TestAddress("alice")
	bob = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave = testutils.TestAddress("dave")
	erin = testutils.TestAddress("erin")
	// The realm pays grabs and refunds out of its own balance in tests:
	// SetOriginSend only simulates the receipt, it does not move coins.
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1_000_000_000}})
	return
}

func balanceOf(cur realm, who address) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoins(who).AmountOf("ugnot")
}

func futureExpiry() int64 {
	return time.Now().Unix() + 86400 // 1 day from the fixed test clock
}

func TestHashSecret(t *testing.T) {
	// sha256("abc") — the well-known test vector.
	uassert.Equal(t, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", HashSecret("abc"))
	uassert.Equal(t, HashSecret("tavern-secret"), HashSecret("tavern-secret"))
	if HashSecret("tavern-secret") == HashSecret("tavern-secreT") {
		t.Fatalf("different secrets must hash differently")
	}
}

func TestLuckyShareSumsToPot(t *testing.T) {
	// Property: lucky grabs always sum to exactly the pot, every grab >= 1.
	for _, tc := range []struct {
		pot    int64
		shares int
	}{
		{10_000_000, 5},
		{100, 100},
		{7, 3},
		{1_000_001, 7},
		{3, 3},
	} {
		remaining := tc.pot
		total := int64(0)
		for i := 0; i < tc.shares; i++ {
			amt := luckyShare(remaining, tc.shares-i, int64(12345+i*99991))
			if amt < 1 {
				t.Fatalf("pot %d shares %d grab %d: amount %d < 1", tc.pot, tc.shares, i, amt)
			}
			if amt > remaining {
				t.Fatalf("pot %d shares %d grab %d: amount %d > remaining %d", tc.pot, tc.shares, i, amt, remaining)
			}
			remaining -= amt
			total += amt
		}
		if remaining != 0 || total != tc.pot {
			t.Fatalf("pot %d shares %d: total %d remaining %d, want total == pot and remaining == 0", tc.pot, tc.shares, total, remaining)
		}
	}
}

func TestEqualSplit(cur realm, t *testing.T) {
	defer resetTestState()
	pkgAddr, creator, alice, bob, carol, dave, erin := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_000}}) // 10 GNOT, 4 shares
	id := CreateParcel(cross(cur), "tavern night", 4, ModeEqual, futureExpiry())
	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(10_000_000), totalEscrow)
	uassert.Equal(t, int64(0), totalGifted)

	// Four different grabbers, 2.5 GNOT each.
	for _, who := range []address{alice, bob, carol, dave} {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		amt := Grab(cross(cur), id)
		uassert.Equal(t, int64(2_500_000), amt)
		uassert.Equal(t, int64(2_500_000), balanceOf(cur, who))
		uassert.Equal(t, int64(2_500_000), GrabbedOf(id, who))
	}
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(10_000_000), totalGifted)
	uassert.Equal(t, 4, totalGrabs)

	// A grab on a finished parcel aborts.
	testing.SetRealm(testing.NewUserRealm(erin))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: parcel is finished", func() { Grab(cross(cur), id) })

	// Realm balance reconciles: issued 1000 GNOT, paid out 10, escrow 0.
	uassert.Equal(t, int64(990_000_000), balanceOf(cur, pkgAddr))
}

func TestEqualSplitDustToLast(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, bob, carol, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_001}}) // 10 GNOT + 1, 3 shares
	id := CreateParcel(cross(cur), "dusty", 3, ModeEqual, futureExpiry())
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(3_333_333), Grab(cross(cur), id))
	// A second grab by the same address aborts while the parcel is still open.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: you already grabbed this parcel", func() { Grab(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(3_333_333), Grab(cross(cur), id))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	// Last grabber takes the remainder, dust included: 10,000,001 - 2*3,333,333.
	uassert.Equal(t, int64(3_333_335), Grab(cross(cur), id))
	uassert.Equal(t, int64(0), totalEscrow)
}

func TestLuckySplit(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, bob, carol, dave, erin := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_000}}) // 10 GNOT, 5 lucky shares
	id := CreateParcel(cross(cur), "lucky night", 5, ModeLucky, futureExpiry())

	total := int64(0)
	for _, who := range []address{alice, bob, carol, dave, erin} {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		amt := Grab(cross(cur), id)
		if amt < 1 {
			t.Fatalf("lucky grab paid %d, want >= 1", amt)
		}
		total += amt
		uassert.Equal(t, amt, balanceOf(cur, who))
	}
	uassert.Equal(t, int64(10_000_000), total)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(10_000_000), totalGifted)
	if luckiestAmt < 1 || luckiestAmt > 10_000_000 {
		t.Fatalf("luckiest %d out of range", luckiestAmt)
	}
}

func TestGiftFlow(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, _, _, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	hash := HashSecret("open-sesame")
	id := CreateGift(cross(cur), hash, "for alice", futureExpiry())
	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(5_000_000), totalEscrow)

	// Wrong secret aborts; nothing is paid.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: wrong secret", func() { ClaimGift(cross(cur), id, "open-sesam") })
	uassert.Equal(t, int64(0), balanceOf(cur, alice))

	// Right secret pays the whole gift, once only.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(5_000_000), ClaimGift(cross(cur), id, "open-sesame"))
	uassert.Equal(t, int64(5_000_000), balanceOf(cur, alice))
	uassert.Equal(t, int64(0), totalEscrow)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: gift already claimed", func() { ClaimGift(cross(cur), id, "open-sesame") })
}

func TestCancelAndReclaim(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, _, _, _, _ := testSetup(t)

	// Cancel before any grab refunds in full.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 4_000_000}})
	id := CreateParcel(cross(cur), "cancel me", 2, ModeEqual, futureExpiry())
	uassert.Equal(t, int64(4_000_000), totalEscrow)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	Cancel(cross(cur), id)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(4_000_000), balanceOf(cur, creator))
	uassert.Equal(t, true, parcels[0].Cancelled)

	// A parcel with a grab cannot be cancelled; after expiry it can be reclaimed.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 6_000_000}})
	id2 := CreateParcel(cross(cur), "reclaim me", 2, ModeEqual, futureExpiry())
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(3_000_000), Grab(cross(cur), id2))
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: parcel already has grabs; wait for expiry to reclaim", func() { Cancel(cross(cur), id2) })
	uassert.AbortsWithMessage(t, cur, "luckparcel: not expired yet", func() { Reclaim(cross(cur), id2) })
	// Fast-forward: tests may mutate package state directly.
	parcels[id2-1].Expiry = time.Now().Unix() - 1
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	Reclaim(cross(cur), id2)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(7_000_000), balanceOf(cur, creator)) // 4M cancel + 3M reclaim
}

func TestGiftReclaim(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, _, _, _, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	id := CreateGift(cross(cur), HashSecret("late"), "too late", futureExpiry())
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: not expired yet", func() { ReclaimGift(cross(cur), id) })
	gifts[id-1].Expiry = time.Now().Unix() - 1
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	ReclaimGift(cross(cur), id)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(2_000_000), balanceOf(cur, creator))
}

func TestValidation(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, _, _, _, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "luckparcel: shares must be 1..100", func() {
		CreateParcel(cross(cur), "bad", 0, ModeEqual, futureExpiry())
	})
	uassert.AbortsWithMessage(t, cur, "luckparcel: mode must be 0 (equal) or 1 (lucky)", func() {
		CreateParcel(cross(cur), "bad", 2, 7, futureExpiry())
	})
	uassert.AbortsWithMessage(t, cur, "luckparcel: expiry must be 1 hour to 30 days from now", func() {
		CreateParcel(cross(cur), "bad", 2, ModeEqual, time.Now().Unix()+60)
	})
	// Pot smaller than shares aborts.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2}})
	uassert.AbortsWithMessage(t, cur, "luckparcel: pot must be >= shares ugnot and <= 1e15 ugnot", func() {
		CreateParcel(cross(cur), "bad", 5, ModeEqual, futureExpiry())
	})
	// Bad gift hash aborts.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "luckparcel: secret hash must be 64 hex chars", func() {
		CreateGift(cross(cur), "not-hex", "bad", futureExpiry())
	})
	// Missing parcel aborts.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "luckparcel: no such parcel", func() {
		Grab(cross(cur), 99)
	})
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, _, _, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	CreateParcel(cross(cur), "render party", 2, ModeLucky, futureExpiry())
	home := Render("")
	if !strings.Contains(home, "Lucky Parcel") || !strings.Contains(home, "render party") {
		t.Fatalf("home render missing title/message:\n%s", home)
	}
	page := Render("parcel/1")
	if !strings.Contains(page, "Parcel #1") || !strings.Contains(page, "render party") {
		t.Fatalf("parcel render missing details:\n%s", page)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Grab(cross(cur), 1)
	page = Render("parcel/1")
	if !strings.Contains(page, "1 / 2") {
		t.Fatalf("parcel render missing grab count:\n%s", page)
	}
	help := Render("help")
	if !strings.Contains(help, "How Lucky Parcel works") {
		t.Fatalf("help render missing heading:\n%s", help)
	}
	_ = cur
}

func TestStatsJSON(cur realm, t *testing.T) {
	defer resetTestState()
	_, creator, alice, _, _, _, _ := testSetup(t)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	CreateParcel(cross(cur), "stats", 2, ModeEqual, futureExpiry())
	stats := StatsJSON()
	if !strings.Contains(stats, "\"parcels\":1") || !strings.Contains(stats, "\"escrowed\":2000000") {
		t.Fatalf("stats mismatch: %s", stats)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Grab(cross(cur), 1)
	stats = StatsJSON()
	if !strings.Contains(stats, "\"grabs\":1") || !strings.Contains(stats, "\"escrowed\":1000000") {
		t.Fatalf("stats after grab mismatch: %s", stats)
	}
	_ = cur
}
