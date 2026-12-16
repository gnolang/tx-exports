package questpot

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1qztfjrc8snk7u566gxze8q7228hx498fsf6wk2/questpot"

func TestOpenEscrowsAndPays(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testutils.TestAddress("poster")
	hunter := testutils.TestAddress("hunter")

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 500_000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500_000}})
	id := Open(cross(cur), "audit the tavern", 100_000, time.Now().Add(time.Hour).Unix())

	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, PotsCount())
	uassert.Equal(t, int64(500_000), GetBudget(id))

	testing.SetRealm(testing.NewUserRealm(hunter))
	idx := Submit(cross(cur), id, "ipfs://report", "sha256:abc")
	uassert.Equal(t, 0, idx)
	uassert.Equal(t, 1, FindingsCount(id))
	uassert.Equal(t, false, IsAccepted(id, 0))
	uassert.Equal(t, hunter, GetHunter(id, 0))

	testing.SetRealm(testing.NewUserRealm(poster))
	Accept(cross(cur), id, 0)

	uassert.Equal(t, true, IsAccepted(id, 0))
	uassert.Equal(t, int64(400_000), GetBudget(id))
	uassert.Equal(t, int64(100_000), GetPaid(id))
}

func TestCloseReturnsRemainder(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testutils.TestAddress("poster2")

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 300_000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300_000}})
	id := Open(cross(cur), "second pot", 50_000, time.Now().Add(time.Hour).Unix())

	Close(cross(cur), id)

	uassert.Equal(t, int64(0), GetBudget(id))
	uassert.Equal(t, int64(0), GetPaid(id))
}

func TestRender(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress(pkgPath)
	poster := testutils.TestAddress("poster7")
	hunter := testutils.TestAddress("hunter7")

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 400_000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 400_000}})
	id := Open(cross(cur), "render me", 200_000, time.Now().Add(time.Hour).Unix())

	testing.SetRealm(testing.NewUserRealm(hunter))
	Submit(cross(cur), id, "ipfs://render", "sha256:opq")

	home := Render("")
	uassert.True(t, strings.Contains(home, "render me"))
	uassert.True(t, strings.Contains(home, "400000 ugnot escrowed"))

	detail := Render(strconv.Itoa(id))
	uassert.True(t, strings.Contains(detail, "render me"))
	uassert.True(t, strings.Contains(detail, "ipfs://render"))
	uassert.True(t, strings.Contains(detail, "pending"))
}

