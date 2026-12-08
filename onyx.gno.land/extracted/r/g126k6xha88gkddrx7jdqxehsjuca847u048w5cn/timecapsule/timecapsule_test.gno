package timecapsule

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/uassert/v0"
)

const realmPkgPath = "gno.land/r/g126k6xha88gkddrx7jdqxehsjuca847u048w5cn/timecapsule"

var (
	author = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	other  = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
)

// check fails the test with msg when cond is false.
// It does not touch any testing.Set* function or realm function.
func check(t *testing.T, cond bool, msg string) {
	t.Helper()
	if !cond {
		t.Fatalf("%s", msg)
	}
}

// (1) A sealed capsule's message is hidden from everyone except its author.
func TestSealHidesMessageFromOthers(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	id := Seal(cross(cur), "hello future", 150)
	uassert.Equal(t, "1", id)

	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginCaller(other)
	testing.SetOriginSend(chain.Coins{})

	out := GetCapsule(cross(cur), 1)
	check(t, strings.Contains(out, "<sealed>"), "other should see <sealed>, got: "+out)
	check(t, !strings.Contains(out, "hello future"), "other must not see message, got: "+out)
	check(t, strings.Contains(out, "SEALED"), "status should be SEALED, got: "+out)

	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	out = GetCapsule(cross(cur), 1)
	check(t, strings.Contains(out, "hello future"), "author should see message, got: "+out)

	home := Render("")
	check(t, !strings.Contains(home, "hello future"), "home view must not leak sealed message")
	check(t, strings.Contains(home, "(:capsule/1)"), "home view should link capsule 1")

	detail := Render("capsule/1")
	check(t, !strings.Contains(detail, "hello future"), "detail view must not leak sealed message")
	check(t, strings.Contains(detail, "blocks remaining"), "detail should show blocks remaining")
}

// (2) Reveal before the unlock height aborts.
func TestRevealTooEarly(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	Seal(cross(cur), "not yet", 150)

	testing.SetHeight(149)
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginCaller(other)
	testing.SetOriginSend(chain.Coins{})

	uassert.AbortsContains(t, cur, "sealed until", func() {
		Reveal(cross(cur), 1)
	})
	uassert.False(t, capsules[0].Revealed)
}

// (3) Reveal at the unlock height succeeds and exposes the message.
func TestRevealAtUnlockHeight(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	Seal(cross(cur), "hello future", 150)

	testing.SetHeight(150)
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginCaller(other)
	testing.SetOriginSend(chain.Coins{})

	Reveal(cross(cur), 1)

	out := GetCapsule(cross(cur), 1)
	check(t, strings.Contains(out, "hello future"), "revealed message should be visible, got: "+out)
	check(t, strings.Contains(out, "REVEALED"), "status should be REVEALED, got: "+out)

	detail := Render("capsule/1")
	check(t, strings.Contains(detail, "hello future"), "detail should show revealed message")
}

// (4) Locked ugnot is paid to the author on reveal.
func TestLockedPayout(cur realm, t *testing.T) {
	const amount int64 = 5000000

	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amount)))

	// The test framework does not move OriginSend coins, so simulate the
	// sent coins landing in the realm before Seal runs.
	testing.IssueCoins(chain.PackageAddress(realmPkgPath), chain.NewCoins(chain.NewCoin("ugnot", amount)))

	Seal(cross(cur), "with coins", 150)
	uassert.Equal(t, amount, capsules[0].Locked)

	authorBalBefore := banker.NewReadonlyBanker().GetCoin(author, "ugnot")

	testing.SetHeight(150)
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginCaller(other)
	testing.SetOriginSend(chain.Coins{})

	Reveal(cross(cur), 1)

	authorBalAfter := banker.NewReadonlyBanker().GetCoin(author, "ugnot")
	uassert.True(t, capsules[0].Paid)
	uassert.True(t, capsules[0].Revealed)
	uassert.Equal(t, authorBalBefore+amount, authorBalAfter)
}

// (5) Seal rejects declared coins that never reached the realm.
func TestSealWithoutArrivedCoinsPanics(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000000)))

	// No IssueCoins: the declared envelope never landed in the realm.
	uassert.AbortsContains(t, cur, "does not cover", func() {
		Seal(cross(cur), "x", 150)
	})
	uassert.Equal(t, 0, len(capsules))
}

// (6) Input validation.
func TestSealValidation(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	uassert.AbortsContains(t, cur, "must be greater", func() {
		Seal(cross(cur), "too soon", 100)
	})
	uassert.AbortsContains(t, cur, "empty", func() {
		Seal(cross(cur), "  ", 150)
	})
	uassert.Equal(t, 0, len(capsules))
}

// (7) A capsule can only be revealed once.
func TestDoubleRevealPanics(cur realm, t *testing.T) {
	capsules = nil
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(author))
	testing.SetOriginCaller(author)
	testing.SetOriginSend(chain.Coins{})

	Seal(cross(cur), "once", 150)

	testing.SetHeight(150)
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginCaller(other)
	testing.SetOriginSend(chain.Coins{})

	Reveal(cross(cur), 1)
	uassert.AbortsContains(t, cur, "already revealed", func() {
		Reveal(cross(cur), 1)
	})
}
