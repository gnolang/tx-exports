package radar

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	pradar "gno.land/p/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	testAdmin   = address("g1admin000000000000000000000000000000000")
	testKeeper  = address("g1keeper00000000000000000000000000000000")
	testAlice   = address("g1alice000000000000000000000000000000000")
	testBob     = address("g1bob00000000000000000000000000000000000")
	examplePath = "gno.land/r/g1example0000000000000000000000000000/demo"
	alicePath   = "gno.land/r/g1alice000000000000000000000000000000000/app"
)

func resetState(t *testing.T, day int64) {
	t.Helper()
	admin = testAdmin
	keeper = testAdmin
	nextID = 1
	watchesByPath = avl.NewTree()
	watchesByID = avl.NewTree()
	perCaller = avl.NewTree()

	ctx := testing.GetContext()
	ctx.OriginCaller = testAdmin
	ctx.CurrentRealm = testing.NewUserRealm(testAdmin)
	ctx.OriginSend = nil
	ctx.Height = 100
	ctx.Time = time.Unix(day*86400+3600, 0).UTC()
	testing.SetContext(ctx)
}

func setCaller(addr address) {
	ctx := testing.GetContext()
	ctx.OriginCaller = addr
	ctx.CurrentRealm = testing.NewUserRealm(addr)
	ctx.OriginSend = nil
	testing.SetContext(ctx)
}

func setCallerWithCoins(addr address, coins chain.Coins) {
	ctx := testing.GetContext()
	ctx.OriginCaller = addr
	ctx.CurrentRealm = testing.NewUserRealm(addr)
	ctx.OriginSend = coins
	testing.SetContext(ctx)
}

func assertSameRealmPanicsWith(t *testing.T, label, substr string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("%s: expected panic containing %q, but did not panic", label, substr)
		}
		checkPanicMsg(t, label, substr, r)
	}()
	fn()
}

func assertPanicsWith(t *testing.T, label, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected abort containing %q, but did not abort", label, substr)
	}
	checkPanicMsg(t, label, substr, r)
}

func checkPanicMsg(t *testing.T, label, substr string, r any) {
	t.Helper()
	msg := ""
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("%s: panic %q does not contain %q", label, msg, substr)
	}
}

func TestWatchAuthAndValidation(cur realm, t *testing.T) {
	resetState(t, 20805)

	// Spoofed realm handle (not current) must be rejected by requireDirectUserCall.
	// (Note: the Gno preprocessor also rejects passing a non-cur/cross(rlm) handle directly to Watch.)
	spoofed := testing.MakeRealm(testAlice, "gno.land/r/evil/spoof", testing.OriginRealm())
	assertSameRealmPanicsWith(t, "spoofed cur", "realm handle must be current", func() {
		requireDirectUserCall(0, spoofed)
	})

	// Non-user caller (code realm) must be rejected.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsWith(t, "code realm caller", "direct user call", func() {
		Watch(cross(cur), alicePath)
	})

	// Coins attached must be rejected.
	setCallerWithCoins(testAlice, chain.Coins{{Denom: "ugnot", Amount: 1}})
	assertPanicsWith(t, "coins attached", "does not accept coins", func() {
		Watch(cross(cur), alicePath)
	})
	setCaller(testAlice)

	// Invalid path rejected.
	assertPanicsWith(t, "invalid path", "invalid realm path", func() {
		Watch(cross(cur), "gno.land/p/demo/bad")
	})

	// Valid watch succeeds.
	id := Watch(cross(cur), alicePath)
	if id != 1 {
		t.Fatalf("got id %d, want 1", id)
	}
	if Count() != 1 {
		t.Fatalf("got Count()=%d, want 1", Count())
	}

	// Duplicate path rejected.
	assertPanicsWith(t, "duplicate path", "already watched", func() {
		Watch(cross(cur), alicePath)
	})
}

func TestWatchCaps(cur realm, t *testing.T) {
	resetState(t, 20805)

	// Normal caller hits MaxPerCaller (20).
	setCaller(testAlice)
	for i := 0; i < MaxPerCaller; i++ {
		Watch(cross(cur), "gno.land/r/demo/alice_"+strconv.Itoa(i))
	}
	assertPanicsWith(t, "per-caller cap", "caller limit reached", func() {
		Watch(cross(cur), "gno.land/r/demo/alice_overflow")
	})

	// Admin/keeper is exempt from per-caller cap and can reach MaxWatches (200).
	setCaller(testAdmin)
	for i := MaxPerCaller; i < MaxWatches; i++ {
		Watch(cross(cur), "gno.land/r/demo/admin_"+strconv.Itoa(i))
	}
	if Count() != MaxWatches {
		t.Fatalf("got Count()=%d, want %d", Count(), MaxWatches)
	}

	// Global MaxWatches cap enforced even for admin.
	assertPanicsWith(t, "global cap", "maximum watch limit reached", func() {
		Watch(cross(cur), "gno.land/r/demo/global_overflow")
	})
}

func TestLogUpdate(cur realm, t *testing.T) {
	resetState(t, 20805)

	setCaller(testAlice)
	Watch(cross(cur), alicePath)
	Watch(cross(cur), "gno.land/r/demo/nonpersonal")

	// Unwatched path rejected.
	assertPanicsWith(t, "unwatched", "not watched", func() {
		LogUpdate(cross(cur), "gno.land/r/demo/missing", "release", "https://example.com/r1")
	})

	// Non-personal namespace rejected.
	assertPanicsWith(t, "non-personal", "only personal namespaces are supported in v1", func() {
		LogUpdate(cross(cur), "gno.land/r/demo/nonpersonal", "release", "https://example.com/r1")
	})

	// Wrong caller rejected.
	setCaller(testBob)
	assertPanicsWith(t, "wrong caller", "only the realm owner", func() {
		LogUpdate(cross(cur), alicePath, "release", "https://example.com/r1")
	})

	// Invalid kind and bad URLs rejected.
	setCaller(testAlice)
	assertPanicsWith(t, "bad kind", "kind must be", func() {
		LogUpdate(cross(cur), alicePath, "tweet", "https://example.com/t1")
	})
	assertPanicsWith(t, "http url", "must start with https://", func() {
		LogUpdate(cross(cur), alicePath, "update", "http://example.com/u1")
	})
	assertPanicsWith(t, "long url", "maximum length", func() {
		LogUpdate(cross(cur), alicePath, "update", "https://example.com/"+strings.Repeat("a", MaxURLLen))
	})

	// Valid release + update succeed.
	LogUpdate(cross(cur), alicePath, "release", "https://github.com/alice/app/releases/tag/v1")
	LogUpdate(cross(cur), alicePath, "update", "https://example.com/post-1")

	latest := Latest(alicePath)
	if !strings.Contains(latest, `"releases":1,"updates":1`) {
		t.Fatalf("unexpected Latest JSON after LogUpdate: %s", latest)
	}

	// Monthly cap (20 total) enforced.
	for i := 2; i < MaxUpdatesPerPathPerMonth; i++ {
		LogUpdate(cross(cur), alicePath, "update", "https://example.com/post-"+strconv.Itoa(i))
	}
	assertPanicsWith(t, "monthly cap", "monthly limit reached", func() {
		LogUpdate(cross(cur), alicePath, "update", "https://example.com/overflow")
	})
}

func TestPostSnapshotAndHashChain(cur realm, t *testing.T) {
	resetState(t, 20805)

	// Admin updates keeper to testKeeper.
	setCaller(testBob)
	assertPanicsWith(t, "non-admin SetKeeper", "only admin", func() {
		SetKeeper(cross(cur), testKeeper)
	})
	setCaller(testAdmin)
	SetKeeper(cross(cur), testKeeper)

	// Watch the golden vector path.
	setCaller(testAlice)
	Watch(cross(cur), examplePath)

	// Non-keeper cannot post snapshot.
	assertPanicsWith(t, "non-keeper PostSnapshot", "only the keeper", func() {
		PostSnapshot(cross(cur), examplePath, 20800, 3, 7, 2)
	})

	setCaller(testKeeper)

	// Unwatched path rejected.
	assertPanicsWith(t, "unwatched path", "not watched", func() {
		PostSnapshot(cross(cur), "gno.land/r/demo/missing", 20800, 1, 1, 1)
	})

	// Future day rejected (today is 20805).
	assertPanicsWith(t, "future day", "cannot be in the future", func() {
		PostSnapshot(cross(cur), examplePath, 20806, 3, 7, 2)
	})

	// Invariant violations rejected.
	assertPanicsWith(t, "negative users", "cannot be negative", func() {
		PostSnapshot(cross(cur), examplePath, 20800, -1, 0, 0)
	})
	assertPanicsWith(t, "users > directTxs", "cannot exceed direct transactions", func() {
		PostSnapshot(cross(cur), examplePath, 20800, 12, 9, 5)
	})
	assertPanicsWith(t, "mau > users", "cannot exceed users", func() {
		PostSnapshot(cross(cur), examplePath, 20800, 5, 10, 6)
	})

	// Post 3 valid snapshots and verify hash chain against pradar.Hash and golden vectors.
	h1 := PostSnapshot(cross(cur), examplePath, 20800, 3, 7, 2)
	wantH1 := "6003f5ea5fbc24b0719bf6540b2de03245f812b5866f1d6d5a7e702b9afe6247"
	if h1 != wantH1 {
		t.Fatalf("h1 = %s, want %s", h1, wantH1)
	}

	// Repeated day rejected.
	assertPanicsWith(t, "repeated day", "must be greater than previous day", func() {
		PostSnapshot(cross(cur), examplePath, 20800, 3, 7, 2)
	})

	// Decreasing users or txs rejected.
	assertPanicsWith(t, "users decreased", "cannot decrease", func() {
		PostSnapshot(cross(cur), examplePath, 20801, 2, 12, 2)
	})
	assertPanicsWith(t, "txs decreased", "cannot decrease", func() {
		PostSnapshot(cross(cur), examplePath, 20801, 5, 6, 4)
	})

	// Second snapshot matches golden vector 2.
	h2 := PostSnapshot(cross(cur), examplePath, 20801, 5, 12, 4)
	wantH2 := "991a58f9caec7c0bd7a0fe9f12dce82cdcc6e31916d68328a4a5be1bbbf855a0"
	if h2 != wantH2 {
		t.Fatalf("h2 = %s, want %s", h2, wantH2)
	}

	// Third snapshot: MAU decreases (allowed for rolling window).
	h3 := PostSnapshot(cross(cur), examplePath, 20802, 5, 15, 2)
	wantH3 := pradar.Hash(pradar.Snapshot{
		Path:      examplePath,
		Day:       20802,
		Users:     5,
		DirectTxs: 15,
		MAU:       2,
		PrevHash:  h2,
	})
	if h3 != wantH3 {
		t.Fatalf("h3 = %s, want %s", h3, wantH3)
	}

	// Verify SnapshotJSON and SnapshotDaysJSON.
	s1JSON := SnapshotJSON(examplePath, 20800)
	if !strings.Contains(s1JSON, `"prevHash":"`+pradar.GenesisHash+`"`) || !strings.Contains(s1JSON, `"hash":"`+h1+`"`) {
		t.Fatalf("unexpected SnapshotJSON day 20800: %s", s1JSON)
	}
	s3JSON := SnapshotJSON(examplePath, 20802)
	if !strings.Contains(s3JSON, `"prevHash":"`+h2+`"`) || !strings.Contains(s3JSON, `"hash":"`+h3+`"`) {
		t.Fatalf("unexpected SnapshotJSON day 20802: %s", s3JSON)
	}
	if days := SnapshotDaysJSON(examplePath, 0, 10); days != "[20800,20801,20802]" {
		t.Fatalf("got SnapshotDaysJSON=%s, want [20800,20801,20802]", days)
	}
}

func TestReadJSONAndRender(cur realm, t *testing.T) {
	resetState(t, 20805)

	// Unwatched path returns "{}".
	if got := Latest(examplePath); got != "{}" {
		t.Fatalf("unwatched Latest = %q, want {}", got)
	}
	if got := SnapshotJSON(examplePath, 20800); got != "{}" {
		t.Fatalf("unwatched SnapshotJSON = %q, want {}", got)
	}

	// Empty Render does not panic and shows empty copy.
	empty := Render("")
	if !strings.Contains(empty, "No realms watched yet.") || !strings.Contains(empty, "Not affiliated with Gno.land.") {
		t.Fatalf("unexpected empty Render: %s", empty)
	}

	// Watch one realm, post zero snapshot, check Latest and detail/criteria/verify pages.
	setCaller(testAdmin)
	Watch(cross(cur), examplePath)
	PostSnapshot(cross(cur), examplePath, 20800, 0, 0, 0)

	latest := Latest(examplePath)
	if !strings.Contains(latest, `"id":1`) || !strings.Contains(latest, `"day":20800`) || !strings.Contains(latest, `"users":0`) {
		t.Fatalf("unexpected Latest JSON: %s", latest)
	}

	detail := Render("w/1")
	if !strings.Contains(detail, examplePath) || !strings.Contains(detail, "reported") || !strings.Contains(detail, "/api/badge?realm=") {
		t.Fatalf("unexpected detail Render: %s", detail)
	}
	if crit := Render("criteria"); !strings.Contains(crit, "1,500") {
		t.Fatalf("unexpected criteria Render: %s", crit)
	}
	if ver := Render("verify"); !strings.Contains(ver, "ALL MATCH") {
		t.Fatalf("unexpected verify Render: %s", ver)
	}

	// Add 29 more realms (total 30) and verify pagination bounds (25 rows on page 1, 5 on page 2).
	for i := 2; i <= 30; i++ {
		Watch(cross(cur), "gno.land/r/demo/realm_"+strconv.Itoa(i))
	}
	if Count() != 30 {
		t.Fatalf("got Count()=%d, want 30", Count())
	}

	page1 := Render("")
	// Count table data rows: each realm link has ":w/"
	if rows1 := strings.Count(page1, ":w/"); rows1 != 25 {
		t.Fatalf("page 1 rendered %d rows, want 25", rows1)
	}
	page2 := Render("page/2")
	if rows2 := strings.Count(page2, ":w/"); rows2 != 5 {
		t.Fatalf("page 2 rendered %d rows, want 5", rows2)
	}

	list1 := ListJSON(1)
	if count1 := strings.Count(list1, `"id":`); count1 != 25 {
		t.Fatalf("ListJSON(1) returned %d items, want 25", count1)
	}
	list2 := ListJSON(2)
	if count2 := strings.Count(list2, `"id":`); count2 != 5 {
		t.Fatalf("ListJSON(2) returned %d items, want 5", count2)
	}
}
