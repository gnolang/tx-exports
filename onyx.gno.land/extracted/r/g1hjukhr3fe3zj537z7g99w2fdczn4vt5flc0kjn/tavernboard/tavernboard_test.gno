package tavernboard

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strings"
	"testing"
)

// NOTE: module path in gnomod.toml is a placeholder until the deploy key
// exists; chain.PackageAddress below must match it exactly.
const pkgPath = "gno.land/r/g1hjukhr3fe3zj537z7g99w2fdczn4vt5flc0kjn/tavernboard"

// Stdlib-only test helpers (the p/nt testutils + uassert packages cannot be
// fetched in this VM: gno's RPC client bypasses the egress proxy).

func testAddr(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func eqInt(t *testing.T, want, got int) {
	t.Helper()
	if want != got {
		t.Fatalf("want %d, got %d", want, got)
	}
}

func eqInt64(t *testing.T, want, got int64) {
	t.Helper()
	if want != got {
		t.Fatalf("want %d, got %d", want, got)
	}
}

func eqStr(t *testing.T, want, got string) {
	t.Helper()
	if want != got {
		t.Fatalf("want %q, got %q", want, got)
	}
}

func assertTrue(t *testing.T, cond bool, what string) {
	t.Helper()
	if !cond {
		t.Fatalf("expected true: %s", what)
	}
}

// assertAborts checks that f aborts (cross-realm panic) with a message
// containing substr. Uses the revive builtin, like p/nt/uassert.
func assertAborts(t *testing.T, rlm realm, substr string, f func(realm)) {
	t.Helper()
	r := revive(func() { f(cross(rlm)) })
	if r == nil {
		t.Fatalf("expected abort containing %q, got none", substr)
	}
	msg := ""
	if s, ok := r.(string); ok {
		msg = s
	} else if err, ok := r.(error); ok {
		msg = err.Error()
	} else {
		t.Fatalf("abort value is not a string/error: %v", r)
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, msg)
	}
}

func resetState() {
	tasks = nil
	nextID = 0
	totalEscrowed = 0
	totalPaidOut = 0
}

func TestPostAndClaimAndComplete(cur realm, t *testing.T) {
	defer resetState()
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testAddr("poster1")
	claimer := testAddr("claimer1")
	bounty := chain.Coins{{Denom: "ugnot", Amount: 5000000}}

	// Fund the realm so the later payout has backing in the test env.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})

	// Post with bounty attached.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(bounty)
	id := PostTask(cross(cur), "Fix the tavern sign", "Repaint the wooden sign")
	eqInt(t, 0, id)
	eqInt(t, 1, TaskCount())
	eqInt64(t, 5000000, TotalEscrowed())

	// Poster cannot claim their own task.
	assertAborts(t, cur, "poster cannot claim", func(cur realm) { ClaimTask(cur, id) })

	// Someone else claims.
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimTask(cross(cur), id)
	eqStr(t, "claimed", statusString(tasks[id].Status))

	// Double claim fails.
	assertAborts(t, cur, "not open", func(cur realm) { ClaimTask(cur, id) })

	// Only the poster can confirm completion.
	assertAborts(t, cur, "only the poster", func(cur realm) { CompleteTask(cur, id) })

	// Poster confirms; claimer is paid.
	testing.SetRealm(testing.NewUserRealm(poster))
	CompleteTask(cross(cur), id)
	eqStr(t, "done", statusString(tasks[id].Status))
	eqInt64(t, 0, TotalEscrowed())
	eqInt64(t, 5000000, TotalPaidOut())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	eqInt64(t, 5000000, b.GetCoin(claimer, "ugnot"))
}

func TestPostValidation(cur realm, t *testing.T) {
	defer resetState()
	poster := testAddr("poster2")

	// No bounty attached.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "attach a bounty", func(cur realm) { PostTask(cur, "Title", "Desc") })

	// Empty title.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	assertAborts(t, cur, "title must be", func(cur realm) { PostTask(cur, "  ", "Desc") })

	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "gnot", Amount: 1000}})
	assertAborts(t, cur, "attach a bounty", func(cur realm) { PostTask(cur, "Title", "Desc") })
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	defer resetState()
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testAddr("poster3")
	claimer := testAddr("claimer3")

	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	id := PostTask(cross(cur), "Sweep the floor", "")
	eqInt64(t, 2000000, TotalEscrowed())

	// Non-poster cannot cancel.
	testing.SetRealm(testing.NewUserRealm(claimer))
	assertAborts(t, cur, "only the poster", func(cur realm) { CancelTask(cur, id) })

	// Poster cancels; bounty refunded.
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelTask(cross(cur), id)
	eqStr(t, "cancelled", statusString(tasks[id].Status))
	eqInt64(t, 0, TotalEscrowed())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	eqInt64(t, 2000000, b.GetCoin(poster, "ugnot"))
}

func TestCancelClaimedFails(cur realm, t *testing.T) {
	defer resetState()
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testAddr("poster4")
	claimer := testAddr("claimer4")

	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id := PostTask(cross(cur), "Task", "")
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimTask(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(poster))
	assertAborts(t, cur, "only an open task", func(cur realm) { CancelTask(cur, id) })
}

func TestRenderListsTasks(cur realm, t *testing.T) {
	defer resetState()
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testAddr("poster5")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 3000000}})
	PostTask(cross(cur), "Polish the mugs", "All of them")
	out := Render("")
	assertTrue(t, strings.Contains(out, "Polish the mugs"), "render contains title")
	assertTrue(t, strings.Contains(out, "3000000 ugnot"), "render contains bounty")
	assertTrue(t, strings.Contains(out, "3 GNOT"), "render contains GNOT amount")
}
