package ulatbulu

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1kc4zsnmkapq3x04up4m9ezh0ggyhflyeq6rp0h/ulatbulu"

func reset() {
	circles = nil
	nextID = 0
	testing.SetHeight(100)
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{"ugnot", 100000000}})
}

func as(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginSend(chain.Coins{})
}

func asPaying(cur realm, addr address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

func saltHashOf(salt string) string {
	sum := sha256.Sum256([]byte(salt))
	return hex.EncodeToString(sum[:])
}

func checkInvariant(t *testing.T, c *Circle) {
	t.Helper()
	uassert.True(t, c.TotalOut <= c.TotalIn, "total out must never exceed total in")
	uassert.Equal(t, c.CustodyHeld(), c.TotalIn-c.TotalOut)
}

// setupStarted creates a circle with n members joined and started.
func setupStarted(cur realm, t *testing.T, n int, contribution int64) (int, address, []address) {
	t.Helper()
	org := testutils.TestAddress("organizer")
	members := make([]address, n)
	for i := 0; i < n; i++ {
		members[i] = testutils.TestAddress("member" + string(rune('a'+i)))
	}
	as(cur, org)
	id := CreateCircle(cross(cur), "arisan test", contribution, n, 10, saltHashOf("rahasia"))
	for _, m := range members {
		asPaying(cur, m, contribution)
		Join(cross(cur), id)
	}
	as(cur, org)
	Start(cross(cur), id, "rahasia")
	return id, org, members
}

func payAll(cur realm, id int, members []address, contribution int64, skip address) {
	for _, m := range members {
		if m == skip {
			continue
		}
		asPaying(cur, m, contribution)
		Pay(cross(cur), id)
	}
}

func TestHappyPathFourMembers(cur realm, t *testing.T) {
	reset()
	id, _, members := setupStarted(cur, t, 4, 1000)
	c := mustCircle(id)
	checkInvariant(t, c)
	uassert.Equal(t, StatusActive, c.Status)

	seen := map[address]bool{}
	for round := 1; round <= 4; round++ {
		payAll(cur, id, members, 1000, "")
		checkInvariant(t, c)
		uassert.Equal(t, round, len(c.Rounds))
		r := c.Rounds[round-1]
		uassert.Equal(t, RoundPaidOut, r.Status)
		uassert.Equal(t, int64(4000), r.Payout)
		uassert.False(t, seen[r.Recipient], "recipient must not receive twice")
		seen[r.Recipient] = true
	}
	uassert.Equal(t, StatusCompleted, c.Status)
	uassert.Equal(t, 4, len(seen))

	for _, m := range members {
		as(cur, m)
		ClaimCollateral(cross(cur), id)
		checkInvariant(t, c)
	}
	uassert.Equal(t, int64(0), c.CustodyHeld())
	uassert.Equal(t, c.TotalIn, c.TotalOut)
}

func TestOrderCommitment(cur realm, t *testing.T) {
	reset()
	org := testutils.TestAddress("organizer")
	members := []address{
		testutils.TestAddress("membera"), testutils.TestAddress("memberb"),
		testutils.TestAddress("memberc"), testutils.TestAddress("memberd"),
	}
	as(cur, org)
	id := CreateCircle(cross(cur), "komitmen", 500, 4, 10, saltHashOf("garam"))
	for _, m := range members {
		asPaying(cur, m, 500)
		Join(cross(cur), id)
	}
	as(cur, org)
	uassert.AbortsWithMessage(t, cur, "salt does not match the locked commitment",
		func() { Start(cross(cur), id, "salah") })
	Start(cross(cur), id, "garam")
	c := mustCircle(id)

	// Recompute the expected order independently.
	type keyed struct {
		addr address
		key  string
	}
	ks := make([]keyed, len(members))
	for i, m := range members {
		sum := sha256.Sum256([]byte("garam" + string(m)))
		ks[i] = keyed{m, hex.EncodeToString(sum[:])}
	}
	for i := 0; i < len(ks); i++ {
		for j := i + 1; j < len(ks); j++ {
			if ks[j].key < ks[i].key {
				ks[i], ks[j] = ks[j], ks[i]
			}
		}
	}
	uassert.Equal(t, len(ks), len(c.Order))
	for i := range ks {
		uassert.Equal(t, ks[i].addr, c.Order[i])
	}
	// Starting twice is rejected: the order can never be reshuffled.
	uassert.AbortsWithMessage(t, cur, "circle already started or finished",
		func() { Start(cross(cur), id, "garam") })
}

func TestJoinValidationAndCancel(cur realm, t *testing.T) {
	reset()
	org := testutils.TestAddress("organizer")
	a := testutils.TestAddress("membera")
	b := testutils.TestAddress("memberb")
	cc := testutils.TestAddress("memberc")
	d := testutils.TestAddress("memberd")

	as(cur, org)
	uassert.AbortsWithMessage(t, cur, "capacity must be 3-20",
		func() { CreateCircle(cross(cur), "x", 100, 2, 10, saltHashOf("s")) })
	uassert.AbortsWithMessage(t, cur, "saltHash must be 64 lowercase hex chars (sha256)",
		func() { CreateCircle(cross(cur), "x", 100, 3, 10, "bukan-hash") })
	id := CreateCircle(cross(cur), "batal", 100, 3, 10, saltHashOf("s"))

	asPaying(cur, a, 99)
	uassert.AbortsWithMessage(t, cur, "payment must be exactly 100ugnot",
		func() { Join(cross(cur), id) })
	asPaying(cur, a, 100)
	Join(cross(cur), id)
	asPaying(cur, a, 100)
	uassert.AbortsWithMessage(t, cur, "address already joined this circle",
		func() { Join(cross(cur), id) })
	asPaying(cur, b, 100)
	Join(cross(cur), id)
	asPaying(cur, cc, 100)
	Join(cross(cur), id)
	asPaying(cur, d, 100)
	uassert.AbortsWithMessage(t, cur, "circle is full",
		func() { Join(cross(cur), id) })

	c := mustCircle(id)
	checkInvariant(t, c)
	as(cur, a)
	uassert.AbortsWithMessage(t, cur, "only the organizer can cancel",
		func() { Cancel(cross(cur), id) })
	as(cur, org)
	Cancel(cross(cur), id)
	uassert.Equal(t, StatusCancelled, c.Status)
	uassert.Equal(t, int64(300), c.TotalOut)
	uassert.Equal(t, int64(0), c.CustodyHeld())
	checkInvariant(t, c)
}

func TestLateCoveredByCollateral(cur realm, t *testing.T) {
	reset()
	id, _, members := setupStarted(cur, t, 4, 1000)
	c := mustCircle(id)
	recipient := c.Order[0]
	var late address
	for _, m := range members {
		if m != recipient {
			late = m
			break
		}
	}
	payAll(cur, id, members, 1000, late)

	anyone := testutils.TestAddress("anyone")
	as(cur, anyone)
	uassert.AbortsWithMessage(t, cur, "round deadline has not passed yet",
		func() { CloseRound(cross(cur), id) })
	testing.SetHeight(111) // deadline was 110
	CloseRound(cross(cur), id)
	checkInvariant(t, c)

	uassert.Equal(t, 1, len(c.Rounds))
	uassert.Equal(t, RoundClosedShort, c.Rounds[0].Status)
	uassert.Equal(t, int64(4000), c.Rounds[0].Payout) // pot kept whole by collateral
	lm := c.member(late)
	uassert.Equal(t, 1, lm.Strikes)
	uassert.Equal(t, int64(0), lm.Collateral)
	uassert.Equal(t, 0, len(c.Debts))

	asPaying(cur, late, 1000)
	TopUpCollateral(cross(cur), id)
	uassert.Equal(t, int64(1000), lm.Collateral)
	checkInvariant(t, c)

	for round := 2; round <= 4; round++ {
		payAll(cur, id, members, 1000, "")
		checkInvariant(t, c)
	}
	uassert.Equal(t, StatusCompleted, c.Status)
}

func TestDebtAndExpulsion(cur realm, t *testing.T) {
	reset()
	id, _, members := setupStarted(cur, t, 4, 1000)
	c := mustCircle(id)
	// Last in order: two strikes land before their payout turn.
	late := c.Order[3]

	// Round 1: miss, collateral covers, strike 1, no top-up.
	payAll(cur, id, members, 1000, late)
	testing.SetHeight(111)
	as(cur, testutils.TestAddress("anyone"))
	CloseRound(cross(cur), id)
	checkInvariant(t, c)
	uassert.Equal(t, int64(4000), c.Rounds[0].Payout)

	// Round 2: miss again with empty collateral -> debt + strike 2 -> expelled.
	payAll(cur, id, members, 1000, late)
	testing.SetHeight(122)
	as(cur, testutils.TestAddress("anyone"))
	CloseRound(cross(cur), id)
	checkInvariant(t, c)

	lm := c.member(late)
	uassert.Equal(t, 2, lm.Strikes)
	uassert.True(t, lm.Expelled)
	uassert.Equal(t, int64(3000), c.Rounds[1].Payout) // short by the missing contribution
	uassert.Equal(t, 1, len(c.Debts))
	uassert.Equal(t, late, c.Debts[0].From)
	uassert.Equal(t, c.Order[1], c.Debts[0].To)
	uassert.Equal(t, int64(1000), c.Debts[0].Amount)

	// Remaining 3 members finish; expelled member is skipped.
	remaining := []address{c.Order[0], c.Order[1], c.Order[2]}
	payAll(cur, id, remaining, 1000, "")
	checkInvariant(t, c)
	uassert.Equal(t, StatusCompleted, c.Status)
	uassert.Equal(t, 3, len(c.Rounds))
	uassert.Equal(t, int64(3000), c.Rounds[2].Payout)

	for _, m := range remaining {
		as(cur, m)
		ClaimCollateral(cross(cur), id)
	}
	checkInvariant(t, c)
	uassert.Equal(t, int64(0), c.CustodyHeld())
	uassert.Equal(t, c.TotalIn, c.TotalOut)
}

func TestAbuseRejected(cur realm, t *testing.T) {
	reset()
	id, org, members := setupStarted(cur, t, 3, 100)
	c := mustCircle(id)

	asPaying(cur, members[0], 100)
	Pay(cross(cur), id)
	asPaying(cur, members[0], 100)
	uassert.AbortsWithMessage(t, cur, "already paid this round",
		func() { Pay(cross(cur), id) })

	outsider := testutils.TestAddress("outsider")
	asPaying(cur, outsider, 100)
	uassert.AbortsWithMessage(t, cur, "caller is not a member of this circle",
		func() { Pay(cross(cur), id) })

	as(cur, members[1])
	uassert.AbortsWithMessage(t, cur, "collateral is claimable after the circle completes",
		func() { ClaimCollateral(cross(cur), id) })

	// Coins attached to a non-payable call are rejected, never trapped.
	asPaying(cur, org, 50)
	uassert.AbortsWithMessage(t, cur, "this call does not accept coins",
		func() { Cancel(cross(cur), id) })

	payAll(cur, id, members[1:], 100, "")
	payAll(cur, id, members, 100, "")
	payAll(cur, id, members, 100, "")
	uassert.Equal(t, StatusCompleted, c.Status)
	as(cur, members[0])
	ClaimCollateral(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "no collateral left to claim",
		func() { ClaimCollateral(cross(cur), id) })
	checkInvariant(t, c)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	id, _, members := setupStarted(cur, t, 3, 100)
	payAll(cur, id, members, 100, "")

	home := Render("")
	uassert.True(t, strings.Contains(home, "ulat bulu"))
	uassert.True(t, strings.Contains(home, "circle/1"))
	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, "arisan test"))
	uassert.True(t, strings.Contains(detail, "Payout order (locked)"))
	uassert.True(t, strings.Contains(detail, "Ledger"))
	uassert.True(t, strings.Contains(Render("circle/99"), "Unknown circle"))
}
