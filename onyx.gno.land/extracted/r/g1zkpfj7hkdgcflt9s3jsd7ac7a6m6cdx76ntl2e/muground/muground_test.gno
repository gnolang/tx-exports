package muground

import (
	"strings"
	"testing"

	"chain"
)

// minimal local asserts (avoid external test packages)
func eqInt(t *testing.T, want, got int) {
	t.Helper()
	if want != got {
		t.Fatalf("want %d got %d", want, got)
	}
}
func eqI64(t *testing.T, want, got int64) {
	t.Helper()
	if want != got {
		t.Fatalf("want %d got %d", want, got)
	}
}
func isTrue(t *testing.T, cond bool, msg string) {
	t.Helper()
	if !cond {
		t.Fatalf("expected true: %s", msg)
	}
}
func aborts(t *testing.T, _ realm, want string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic %q, got none", want)
	}
}


func reset() {
	rounds = nil
	settledCount = 0
	settledVol = 0
}

func TestCreateAndSettle(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxap3ta047h6lta047h6lta047h6l29pntm")
	alice := address("g1v9kxjcm9x9047h6lta047h6lta047h6l888u6k")
	bob := address("g1vfhkyv2lta047h6lta047h6lta047h6layw7nj")
	pkgAddr := chain.PackageAddress("gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})

	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateRound(cross(cur), "Team dinner", 300000, 3)
	eqInt(t, 1, id)
	eqI64(t, int64(100000), rounds[0].PerShare())

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	Contribute(cross(cur), id)
	isTrue(t, statusOpen == rounds[0].status, "status")
	eqI64(t, int64(100000), rounds[0].collected)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	Contribute(cross(cur), id)

	// Host chips in last; round settles and pays host in same tx.
	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	Contribute(cross(cur), id)
	isTrue(t, statusSettled == rounds[0].status, "status")
	eqI64(t, int64(0), rounds[0].collected)
	eqInt(t, 1, settledCount)
	eqI64(t, int64(300000), settledVol)
}

func TestOverpayRefundedAndCapped(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxapjta047h6lta047h6lta047h6lz7syvs")
	alice := address("g1v9kxjcm9xf047h6lta047h6lta047h6l07mkhk")
	pkgAddr := chain.PackageAddress("gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})

	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateRound(cross(cur), "Taxi", 100001, 2) // per-share ceil = 50001
	eqI64(t, int64(50001), rounds[0].PerShare())

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 999999}}) // way over
	Contribute(cross(cur), id)
	isTrue(t, statusSettled == rounds[0].status, "status")
	eqI64(t, int64(100001), rounds[0].parts[0].amount)
}

func TestCancelRefundsEveryone(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxapnta047h6lta047h6lta047h6lahlfkw")
	alice := address("g1v9kxjcm9xd047h6lta047h6lta047h6lswgstk")
	pkgAddr := chain.PackageAddress("gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})

	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateRound(cross(cur), "Trip", 400000, 4)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	Contribute(cross(cur), id)

	// Non-host cannot cancel.
	aborts(t, cur, "only the host can cancel", func() {
		CancelRound(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(host))
	CancelRound(cross(cur), id)
	isTrue(t, statusCancelled == rounds[0].status, "status")
	eqI64(t, int64(0), rounds[0].collected)

	// Cancelled round rejects contributions.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	aborts(t, cur, "round is not open", func() {
		Contribute(cross(cur), id)
	})
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxap5ta047h6lta047h6lta047h6ljpmrzx")
	testing.SetRealm(testing.NewUserRealm(host))
	aborts(t, cur, "people must be 2-100", func() {
		CreateRound(cross(cur), "Solo", 1000, 1)
	})
	aborts(t, cur, "total must be positive", func() {
		CreateRound(cross(cur), "Free", 0, 2)
	})
	aborts(t, cur, "title must be 1-80 chars", func() {
		CreateRound(cross(cur), "  ", 1000, 2)
	})
	id := CreateRound(cross(cur), "Ok", 1000, 2)
	testing.SetOriginSend(nil)
	aborts(t, cur, "send ugnot with the call", func() {
		Contribute(cross(cur), id)
	})
	aborts(t, cur, "no such round", func() {
		Contribute(cross(cur), 99)
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxap4ta047h6lta047h6lta047h6ldg5wcc")
	testing.SetRealm(testing.NewUserRealm(host))
	CreateRound(cross(cur), "Board game night", 250000, 5)
	board := Render("")
	isTrue(t, strings.Contains(board, "MugRound"), "check")
	isTrue(t, strings.Contains(board, "Board game night"), "check")
	detail := Render("1")
	isTrue(t, strings.Contains(detail, "0.05 GNOT"), "check")
	isTrue(t, strings.Contains(Render("42"), "No such round"), "check")
	isTrue(t, strings.Contains(RoundInfo(1), "status=open"), "check")
	isTrue(t, strings.Contains(Stats(), "rounds=1"), "check")
}
