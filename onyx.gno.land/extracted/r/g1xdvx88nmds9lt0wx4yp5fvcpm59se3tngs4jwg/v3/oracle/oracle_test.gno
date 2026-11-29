package oracle

import (
	"chain"
	"testing"
)

// Fake addresses for Phase 2 tests (separate admin and 3 reporters + 1 outsider).
var (
	testAdmin = chain.PackageAddress("testAdmin")
	rep1      = chain.PackageAddress("rep1")
	rep2      = chain.PackageAddress("rep2")
	rep3      = chain.PackageAddress("rep3")
	outsider  = chain.PackageAddress("outsider")
)

func init() {
	if admin == "" {
		admin = testAdmin
	}
}

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, but did not panic", label)
	}
}

func setupReporters(t *testing.T) {
	t.Helper()
	paused = false
	quorum = 2
	maxAge = 300
	maxDeviationBps = 1000 // 10%
	reporters[rep1] = true
	reporters[rep2] = true
	reporters[rep3] = true
}

func TestAccessControlAndSeparateAdminKey(cur realm, t *testing.T) {
	// Admin can add/remove reporters and update config via crossing calls.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetQuorum(cross(cur), 2)
	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetMaxAge(cross(cur), 300)
	testing.SetRealm(testing.NewUserRealm(Admin()))
	AddReporter(cross(cur), rep1)
	testing.SetRealm(testing.NewUserRealm(Admin()))
	AddReporter(cross(cur), rep2)
	testing.SetRealm(testing.NewUserRealm(Admin()))
	AddReporter(cross(cur), rep3)

	// Admin key is separate from reporter keys and cannot post unless added.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	if IsReporter(Admin()) {
		t.Fatalf("admin should not be a reporter by default")
	}
	assertPanics(t, "admin PostPrice", func() {
		PostPrice(cross(cur), "BTC", 1000)
	})

	// Non-allowlisted outsider cannot post or call admin functions.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider PostPrice", func() {
		PostPrice(cross(cur), "BTC", 1000)
	})
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider AddReporter", func() {
		AddReporter(cross(cur), outsider)
	})
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider RemoveReporter", func() {
		RemoveReporter(cross(cur), rep1)
	})
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider SetQuorum", func() {
		SetQuorum(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider SetMaxAge", func() {
		SetMaxAge(cross(cur), 10)
	})
}

func TestBelowQuorumReturnsFalse(cur realm, t *testing.T) {
	setupReporters(t)

	// 0 reports -> ok=false
	if _, _, ok := PriceGNOT("NOQUORUM"); ok {
		t.Fatalf("expected ok=false with 0 reports")
	}

	// 1 report when quorum=2 -> ok=false
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "NOQUORUM", 500000)
	if _, _, ok := PriceGNOT("NOQUORUM"); ok {
		t.Fatalf("expected ok=false with 1 report below quorum=2")
	}
}

func TestOneSilentReporterTolerated(cur realm, t *testing.T) {
	setupReporters(t)

	// 3 allowlisted reporters, rep3 stays silent; rep1 and rep2 post.
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "ETH", 2000000)

	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "ETH", 2000200)

	price, updatedAt, ok := PriceGNOT("ETH")
	if !ok {
		t.Fatalf("expected ok=true with 2/3 reporters (1 silent)")
	}
	if price != 2000100 {
		t.Fatalf("expected median 2000100, got %d", price)
	}
	if updatedAt <= 0 {
		t.Fatalf("expected positive updatedAt, got %d", updatedAt)
	}
}

func TestOneLiarDoesNotMoveMedian(cur realm, t *testing.T) {
	setupReporters(t)

	// Honest reporters post 1000000 and 1000000; liar (rep3) posts 1080000 (+8%, within 10% bound).
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "SOL", 1000000)

	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "SOL", 1000000)

	testing.SetRealm(testing.NewUserRealm(rep3))
	PostPrice(cross(cur), "SOL", 1080000)

	price, _, ok := PriceGNOT("SOL")
	if !ok {
		t.Fatalf("expected ok=true")
	}
	if price != 1000000 {
		t.Fatalf("expected median 1000000 unaffected by liar, got %d", price)
	}
}

func TestStaleReportIgnored(cur realm, t *testing.T) {
	setupReporters(t)

	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetMaxAge(cross(cur), 60) // 60 seconds

	// rep1 posts an old price (111111) at t0.
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "USDC", 111111)

	// Advance chain time by 13 * 5s = 65s (> maxAge=60s).
	testing.SkipHeights(13)

	// rep2 posts a fresh price; rep1 is now stale so only 1 fresh report -> ok=false.
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "USDC", 500000)

	if _, _, ok := PriceGNOT("USDC"); ok {
		t.Fatalf("expected ok=false when 1 of 2 reports is stale")
	}

	// rep3 posts a fresh price -> 2 fresh reports (500000, 500200), rep1's 111111 is ignored.
	testing.SetRealm(testing.NewUserRealm(rep3))
	PostPrice(cross(cur), "USDC", 500200)

	price, _, ok := PriceGNOT("USDC")
	if !ok {
		t.Fatalf("expected ok=true with 2 fresh reports")
	}
	if price != 500100 {
		t.Fatalf("expected median 500100 (stale report ignored), got %d", price)
	}
}

func TestRemovedReporterIgnored(cur realm, t *testing.T) {
	setupReporters(t)

	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "BTC", 42000000)

	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "BTC", 42000000)

	// Remove rep2 -> only 1 active reporter's report remains -> below quorum=2 -> ok=false.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	RemoveReporter(cross(cur), rep2)

	if _, _, ok := PriceGNOT("BTC"); ok {
		t.Fatalf("expected ok=false after removing rep2 leaves only 1 active report")
	}

	// Removed rep2 can no longer post.
	testing.SetRealm(testing.NewUserRealm(rep2))
	assertPanics(t, "removed reporter PostPrice", func() {
		PostPrice(cross(cur), "BTC", 42000000)
	})
}

func TestDeviationBoundRejectsAbsurdValue(cur realm, t *testing.T) {
	setupReporters(t)

	// Non-admin cannot change deviation bound.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider SetMaxDeviationBps", func() {
		SetMaxDeviationBps(cross(cur), 500)
	})

	// Admin sets 10% (1000 bps) bound.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetMaxDeviationBps(cross(cur), 1000)

	// Bootstrap GUARD_DEV at 1_000_000 (quorum=2).
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "GUARD_DEV", 1000000)
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "GUARD_DEV", 1000000)

	// Absurd spike (+400%) is rejected, not averaged in.
	testing.SetRealm(testing.NewUserRealm(rep3))
	assertPanics(t, "absurd spike rejected", func() {
		PostPrice(cross(cur), "GUARD_DEV", 5000000)
	})

	// Absurd crash (-90%) is rejected, not averaged in.
	testing.SetRealm(testing.NewUserRealm(rep3))
	assertPanics(t, "absurd crash rejected", func() {
		PostPrice(cross(cur), "GUARD_DEV", 100000)
	})

	// Update within 10% (+5%) is accepted.
	testing.SetRealm(testing.NewUserRealm(rep3))
	PostPrice(cross(cur), "GUARD_DEV", 1050000)

	price, _, ok := PriceGNOT("GUARD_DEV")
	if !ok {
		t.Fatalf("expected ok=true")
	}
	if price != 1000000 {
		t.Fatalf("expected median 1000000, got %d", price)
	}
}

func TestPauseSwitchMakesPriceGNOTFalse(cur realm, t *testing.T) {
	setupReporters(t)

	// Bootstrap GUARD_PAUSE.
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "GUARD_PAUSE", 2000000)
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "GUARD_PAUSE", 2000000)

	if _, _, ok := PriceGNOT("GUARD_PAUSE"); !ok {
		t.Fatalf("expected ok=true before pause")
	}

	// Non-admin cannot pause.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider Pause", func() {
		Pause(cross(cur))
	})

	// Admin pauses -> PriceGNOT returns ok=false and PostPrice is rejected.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	Pause(cross(cur))
	if !Paused() {
		t.Fatalf("expected Paused()=true")
	}
	if price, updatedAt, ok := PriceGNOT("GUARD_PAUSE"); ok || price != 0 || updatedAt != 0 {
		t.Fatalf("expected (0, 0, false) when paused, got (%d, %d, %v)", price, updatedAt, ok)
	}
	testing.SetRealm(testing.NewUserRealm(rep1))
	assertPanics(t, "PostPrice while paused", func() {
		PostPrice(cross(cur), "GUARD_PAUSE", 2000000)
	})

	// Admin unpauses -> PriceGNOT returns ok=true again.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	Unpause(cross(cur))
	if Paused() {
		t.Fatalf("expected Paused()=false after unpause")
	}
	price, _, ok := PriceGNOT("GUARD_PAUSE")
	if !ok || price != 2000000 {
		t.Fatalf("expected (2000000, true) after unpause, got (%d, %v)", price, ok)
	}
}

func TestResetTokenRecoveryAfter15PctMove(cur realm, t *testing.T) {
	setupReporters(t)

	// Bootstrap at 1_000_000.
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "GUARD_RESET", 1000000)
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "GUARD_RESET", 1000000)

	// Genuine -15% crash (850_000) is blocked by 10% guard.
	testing.SetRealm(testing.NewUserRealm(rep1))
	assertPanics(t, "-15% blocked by 10% guard", func() {
		PostPrice(cross(cur), "GUARD_RESET", 850000)
	})

	// Non-admin cannot reset.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanics(t, "outsider ResetToken", func() {
		ResetToken(cross(cur), "GUARD_RESET")
	})

	// Admin resets token -> ok=false, then reporters immediately bootstrap 850_000.
	testing.SetRealm(testing.NewUserRealm(Admin()))
	ResetToken(cross(cur), "GUARD_RESET")
	if _, _, ok := PriceGNOT("GUARD_RESET"); ok {
		t.Fatalf("expected ok=false right after ResetToken")
	}

	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "GUARD_RESET", 850000)
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "GUARD_RESET", 850000)

	price, _, ok := PriceGNOT("GUARD_RESET")
	if !ok || price != 850000 {
		t.Fatalf("expected (850000, true) after ResetToken recovery, got (%d, %v)", price, ok)
	}
}

func TestOldestUpdatedAtPreventsChattyReporterMasking(cur realm, t *testing.T) {
	setupReporters(t)

	// rep1 posts at t0.
	testing.SetRealm(testing.NewUserRealm(rep1))
	PostPrice(cross(cur), "OLDEST_TS", 1000000)
	_, _, latest1, _, _ := PriceGNOTDetails("OLDEST_TS")
	t0 := reports["OLDEST_TS"][rep1].updatedAt

	// Advance 50s (10 heights * 5s), then rep2 posts.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(rep2))
	PostPrice(cross(cur), "OLDEST_TS", 1000000)
	t1 := reports["OLDEST_TS"][rep2].updatedAt
	if t1 <= t0 {
		t.Fatalf("expected t1 > t0, got t0=%d t1=%d", t0, t1)
	}
	_ = latest1

	_, updatedAt, ok := PriceGNOT("OLDEST_TS")
	if !ok {
		t.Fatalf("expected ok=true")
	}
	if updatedAt != t0 {
		t.Fatalf("expected PriceGNOT updatedAt to equal oldest (%d), got %d (latest=%d)", t0, updatedAt, t1)
	}
	_, oldest, latest, count, ok2 := PriceGNOTDetails("OLDEST_TS")
	if !ok2 || oldest != t0 || latest != t1 || count != 2 {
		t.Fatalf("unexpected PriceGNOTDetails: oldest=%d latest=%d count=%d ok=%v", oldest, latest, count, ok2)
	}
}
