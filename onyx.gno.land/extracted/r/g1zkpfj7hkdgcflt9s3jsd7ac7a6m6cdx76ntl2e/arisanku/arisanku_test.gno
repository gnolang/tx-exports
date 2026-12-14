package arisanku

import (
	"strings"
	"testing"

	"chain"
)

func eqInt(t *testing.T, want, got int) {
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
func aborts(t *testing.T, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("expected panic, got none")
	}
}
func reset() { circles = nil; completedCnt = 0; paidOutVol = 0 }

func TestFullRotation(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxap3ta047h6lta047h6lta047h6l29pntm")
	alice := address("g1v9kxjcm9x9047h6lta047h6lta047h6l888u6k")
	bob := address("g1vfhkyv2lta047h6lta047h6lta047h6layw7nj")
	pkgAddr := chain.PackageAddress("gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/arisanku")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10000000}})
	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateCircle(cross(cur), "Arisan RT 04", 100000, 3)
	eqInt(t, 1, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	JoinCircle(cross(cur), id)
	aborts(t, func() { JoinCircle(cross(cur), id) }) // double seat
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	aborts(t, func() { StartCircle(cross(cur), id) }) // not creator
	testing.SetRealm(testing.NewUserRealm(host))
	StartCircle(cross(cur), id)
	members := []address{host, alice, bob}
	for round := 0; round < 3; round++ {
		for _, m := range members {
			testing.SetRealm(testing.NewUserRealm(m))
			testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
			Contribute(cross(cur), id)
		}
		// wrong member cannot claim
		other := members[(round+1)%3]
		testing.SetRealm(testing.NewUserRealm(other))
		aborts(t, func() { ClaimPot(cross(cur), id) })
		testing.SetRealm(testing.NewUserRealm(members[round]))
		ClaimPot(cross(cur), id)
		isTrue(t, circles[0].members[round].paidOut, "paidOut")
	}
	isTrue(t, circles[0].completed, "completed")
	eqInt(t, 1, completedCnt)
	if paidOutVol != 900000 {
		t.Fatalf("paidOutVol want 900000 got %d", paidOutVol)
	}
}

func TestGuardsAndCancel(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxapjta047h6lta047h6lta047h6lz7syvs")
	alice := address("g1v9kxjcm9xf047h6lta047h6lta047h6l07mkhk")
	bob := address("g1vfhkyv2lta047h6lta047h6lta047h6layw7nj")
	pkgAddr := chain.PackageAddress("gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/arisanku")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10000000}})
	testing.SetRealm(testing.NewUserRealm(host))
	aborts(t, func() { CreateCircle(cross(cur), "X", 0, 3) })
	aborts(t, func() { CreateCircle(cross(cur), "X", 1000, 2) })
	id := CreateCircle(cross(cur), "Kantor", 50000, 3)
	aborts(t, func() { StartCircle(cross(cur), id) }) // <3 members
	testing.SetRealm(testing.NewUserRealm(alice))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(host))
	StartCircle(cross(cur), id)
	testing.SetOriginSend(chain.Coins{{"ugnot", 49999}})
	aborts(t, func() { Contribute(cross(cur), id) }) // exact amount only
	testing.SetOriginSend(chain.Coins{{"ugnot", 50000}})
	Contribute(cross(cur), id)
	aborts(t, func() { Contribute(cross(cur), id) }) // double pay
	aborts(t, func() { ClaimPot(cross(cur), id) })   // waiting for all
	CancelCircle(cross(cur), id)
	isTrue(t, circles[0].cancelled, "cancelled")
	eqInt(t, 0, len(circles[0].paid))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	host := address("g1dphhxap4ta047h6lta047h6lta047h6ldg5wcc")
	testing.SetRealm(testing.NewUserRealm(host))
	CreateCircle(cross(cur), "Arisan Keluarga", 100000, 5)
	board := Render("")
	isTrue(t, strings.Contains(board, "ArisanKu"), "board title")
	isTrue(t, strings.Contains(board, "Arisan Keluarga"), "board circle")
	isTrue(t, strings.Contains(Render("1"), "0.1 GNOT"), "detail")
	isTrue(t, strings.Contains(Render("42"), "No such circle"), "missing")
	isTrue(t, strings.Contains(CircleInfo(1), "status=open"), "info")
	isTrue(t, strings.Contains(Stats(), "circles=1"), "stats")
}
