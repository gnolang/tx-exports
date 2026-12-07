package assets

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W1D-1, W5C-1,
// W2B-1 and W5C-2. Each is a port of an independent reviewer's test that
// FAILED on v1's bytes (audit_w1_assets_test.gno, audit_w5_assets_test.gno,
// audit_w2_test.gno); here each asserts the fixed behaviour.
//
// This file sorts after assets_test.gno and follows its HARNESS NOTES: this
// realm has no delete path, so every test uses its own owner address, and
// every call that crosses is staged in the frame that makes it.

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/depreciation"
	"gno.land/p/nt/uassert/v0"
)

const az12MaxInt64 = int64(9223372036854775807)

// --- W1D-1: a cost cap that keeps every journal total in range ---

// The refusal and its boundary, on both placement entrypoints. The audit's
// own figure, MaxInt64/2+1, is refused before anything is stored.
func TestAudit202612_W1D1_CostAboveTheCapIsRefused(cur realm, t *testing.T) {
	owner := addr("az12-w1d1-cap")
	openAs(cur, owner)

	for _, cost := range []int64{MaxAssetCost + 1, az12MaxInt64/2 + 1, az12MaxInt64} {
		testing.SetRealm(testing.NewUserRealm(owner))
		uassert.AbortsContains(t, cur, "cost exceeds MaxAssetCost", func() {
			Place(cross(cur), "too dear", cost, 0, 1, slPeriod)
		}, "Place at "+strconv.FormatInt(cost, 10))
	}
	// Declining balance: a rate denominator of 2 keeps p/depreciation's own
	// overflow precondition (Cost <= MaxInt64/RateDen) satisfied above the
	// cap, so the refusal seen is this realm's and not the primitive's.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "cost exceeds MaxAssetCost", func() {
		PlaceDeclining(cross(cur), "too dear", MaxAssetCost+1, 0, 2, 1, 2, slPeriod)
	})
	uassert.Equal(t, 0, AssetCount(owner), "nothing was placed by a refusal")

	// Exactly at the cap is accepted, by both.
	a := placeAs(cur, owner, "at cap", MaxAssetCost, 0, 1, slPeriod)
	b := placeDecliningAs(cur, owner, "at cap d", MaxAssetCost, 0, 2, 1, 2, slPeriod)
	_, cost, _, _, _, _, _, _, _, _, _, _, _ := AssetInfo(owner, a)
	uassert.Equal(t, MaxAssetCost, cost)
	_, cost, _, _, _, _, _, _, _, _, _, _, _ = AssetInfo(owner, b)
	uassert.Equal(t, MaxAssetCost, cost)

	// The bound is published on the index page.
	uassert.True(t, strings.Contains(Render(""),
		"| cost per asset | at most "+strconv.FormatInt(MaxAssetCost, 10)+" |"))
}

// The audit's scenario (ported from audit_w1_assets_test.gno), at the cap and
// then filled to the worst case: MaxAssetsPerRegister assets, every one at
// MaxAssetCost with no salvage, fully booked — the largest total any register
// can reach. In v1 the second of two large assets could never be retired;
// here the 64th is retired after 63 were booked, and every journal figure the
// MaxAssetCost doc reasons about is read back and checked.
func TestAudit202612_W1D1_WorstCaseRegisterStaysInRange(cur realm, t *testing.T) {
	owner := addr("az12-w1d1-full")
	openAs(cur, owner)
	ids := make([]uint64, 0, MaxAssetsPerRegister)
	for i := 0; i < MaxAssetsPerRegister; i++ {
		ids = append(ids, placeAs(cur, owner, "w"+strconv.Itoa(i), MaxAssetCost, 0, 1, slPeriod))
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "register is full", func() {
		Place(cross(cur), "one more", 1, 0, 1, slPeriod)
	})

	testing.SkipHeights(slPeriod)
	for _, id := range ids[:len(ids)-1] {
		uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	}
	last := ids[len(ids)-1]
	var posted int64
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.NotAborts(t, cur, func() { posted = Retire(cross(cur), last) },
		"the last asset retires: no total can overflow")
	uassert.Equal(t, MaxAssetCost, posted)

	total := int64(MaxAssetsPerRegister) * MaxAssetCost
	uassert.True(t, total <= az12MaxInt64/2, "2T fits in int64")
	d, c := Totals(owner)
	uassert.Equal(t, total, d)
	uassert.Equal(t, total, c)
	uassert.Equal(t, total, AccumulatedCredit(owner))
	uassert.Equal(t, total, ExpenseDebit(owner))
	dn, cn, offsets := Equation(owner)
	uassert.Equal(t, int64(0), dn)
	uassert.Equal(t, int64(0), cn)
	uassert.True(t, offsets)
	rd, rc, agrees := Rederive(owner)
	uassert.True(t, agrees)
	uassert.Equal(t, total, rd)
	uassert.Equal(t, total, rc)
	sum, credit, ok := CrossFoot(owner)
	uassert.True(t, ok)
	uassert.Equal(t, total, sum)
	uassert.Equal(t, total, credit)
	uassert.Equal(t, MaxAssetsPerRegister, EntryCount(owner))
	assertSound(t, owner)
}

// --- W5C-1: Retire books through the current period ---

// Ported from audit_w5_assets_test.gno. Declining balance, cost 10000,
// salvage 0, life 2, rate 1/10: period 1 charges 1000 and the final period
// absorbs the other 9000. Retired one block before the end of life, v1 booked
// 1000 and lost 9000 for good.
func TestAudit202612_W5C1_RetireMidPeriodBooksTheCurrentPeriod(cur realm, t *testing.T) {
	owner := addr("az12-w5c1-mid")
	openAs(cur, owner)
	const period = int64(1000)
	id := placeDecliningAs(cur, owner, "press", 10000, 0, 2, 1, 10, period)

	testing.SkipHeights(2*period - 1)
	uassert.Equal(t, int32(1), PeriodsElapsed(owner, id)) // precondition

	posted := retireAs(cur, owner, id)
	uassert.Equal(t, AccumulatedAt(owner, id, 2), posted,
		"Retire books through the current (in-progress) period")
	uassert.Equal(t, int64(10000), posted)
	uassert.Equal(t, int32(2), BookedThrough(owner, id))
	uassert.Equal(t, int64(10000), BookedAmount(owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	booked, derived, agrees := Invariant(owner, id)
	uassert.True(t, agrees)
	uassert.Equal(t, booked, derived)
	assertSound(t, owner)

	// Nothing is left unbooked and nothing further accrues.
	testing.SkipHeights(10 * period)
	uassert.Equal(t, int64(0), Due(owner, id))
	uassert.Equal(t, int64(10000), BookedAmount(owner, id))
	uassert.Equal(t, int32(2), BookedThrough(owner, id))
	uassert.Equal(t, int32(11), PeriodsElapsed(owner, id)) // 1999 + 10000 blocks
	assertSound(t, owner)
}

// The full-period convention on a straight-line asset, after an earlier
// booking: exactly one whole period is added, and BookedThrough runs one
// ahead of PeriodsElapsed until that period completes.
func TestAudit202612_W5C1_RetireChargesTheWholePeriodInProgress(cur realm, t *testing.T) {
	owner := addr("az12-w5c1-sl")
	openAs(cur, owner)
	id := placeAs(cur, owner, "lathe", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(2 * slPeriod)
	uassert.Equal(t, int32(2), bookAs(cur, owner, id))

	testing.SkipHeights(slPeriod / 2)
	uassert.Equal(t, int32(2), PeriodsElapsed(owner, id)) // precondition
	uassert.Equal(t, slPerStep, retireAs(cur, owner, id))
	uassert.Equal(t, int32(3), BookedThrough(owner, id))
	uassert.Equal(t, 3*slPerStep, BookedAmount(owner, id))
	uassert.Equal(t, 2, EntryCount(owner))
	assertSound(t, owner)

	// One ahead until period 3 completes, then level, then behind.
	uassert.Equal(t, int32(2), PeriodsElapsed(owner, id))
	testing.SkipHeights(slPeriod / 2)
	uassert.Equal(t, int32(3), PeriodsElapsed(owner, id))
	testing.SkipHeights(slPeriod)
	uassert.Equal(t, int32(4), PeriodsElapsed(owner, id))
	uassert.Equal(t, int32(3), BookedThrough(owner, id))
	uassert.Equal(t, int64(0), Due(owner, id))
	assertSound(t, owner)
}

// Where the convention adds nothing, and its two edges. Each case is its own
// asset in one register, placed at the same height.
func TestAudit202612_W5C1_RetireBoundariesAndEdges(cur realm, t *testing.T) {
	owner := addr("az12-w5c1-edges")
	openAs(cur, owner)

	// Retired in the block it was placed: zero blocks served, nothing booked.
	atPlace := placeAs(cur, owner, "same block", slCost, slSalvage, slLife, slPeriod)
	uassert.Equal(t, int64(0), retireAs(cur, owner, atPlace))
	uassert.Equal(t, int32(0), BookedThrough(owner, atPlace))

	oneBlock := placeAs(cur, owner, "one block", slCost, slSalvage, slLife, slPeriod)
	onBoundary := placeAs(cur, owner, "boundary", slCost, slSalvage, slLife, slPeriod)
	lastPeriod := placeAs(cur, owner, "last period", slCost, slSalvage, slLife, slPeriod)
	pastLife := placeAs(cur, owner, "past life", slCost, slSalvage, slLife, slPeriod)

	// One block into the first period: that whole period is charged.
	testing.SkipHeights(1)
	uassert.Equal(t, slPerStep, retireAs(cur, owner, oneBlock))
	uassert.Equal(t, int32(1), BookedThrough(owner, oneBlock))

	// Exactly on a boundary (4 periods since placement): no extra period.
	testing.SkipHeights(4*slPeriod - 1)
	uassert.Equal(t, int32(4), PeriodsElapsed(owner, onBoundary)) // precondition
	uassert.Equal(t, 4*slPerStep, retireAs(cur, owner, onBoundary))
	uassert.Equal(t, int32(4), BookedThrough(owner, onBoundary))

	// Inside the last period of the life: booked through Life, the whole basis.
	testing.SkipHeights(int64(slLife-5)*slPeriod + 1)
	uassert.Equal(t, slLife-1, PeriodsElapsed(owner, lastPeriod)) // precondition
	uassert.Equal(t, slCost-slSalvage, retireAs(cur, owner, lastPeriod))
	uassert.Equal(t, slLife, BookedThrough(owner, lastPeriod))

	// Past the life and mid-period: booked through the periods elapsed, not
	// one more. The amount is clamped either way; the MARK is what differs.
	testing.SkipHeights(2 * slPeriod)
	uassert.Equal(t, slLife+1, PeriodsElapsed(owner, pastLife)) // precondition
	uassert.Equal(t, slCost-slSalvage, retireAs(cur, owner, pastLife))
	uassert.Equal(t, slLife+1, BookedThrough(owner, pastLife))

	assertSound(t, owner)
}

// --- W2B-1: FullyDepreciatedAt for declining balance ---

// Ported from audit_w2_test.gno. Cost 100000, salvage 15000, rate 9/10: the
// first period's charge would take the carrying amount to 10000, so it is
// floored at salvage in period 1. v1 reported placedAt + 20 periods, 1900
// blocks after the asset already carried only salvage.
func TestAudit202612_W2B1_FullyDepreciatedAtIsTheFloorPeriod(cur realm, t *testing.T) {
	owner := addr("az12-w2b1")
	openAs(cur, owner)
	const period = int64(100)
	id := placeDecliningAs(cur, owner, "lathe", 100000, 15000, 20, 9, 10, period)
	_, _, _, _, _, _, _, placedAt, _, _, _, _, _ := AssetInfo(owner, id)

	fda := FullyDepreciatedAt(owner, id)
	uassert.Equal(t, placedAt+period, fda)

	testing.SkipHeights(period - 1)
	uassert.True(t, CarryingAt(owner, id, PeriodsElapsed(owner, id)) > 15000,
		"one block before the reported height the asset is above salvage")
	testing.SkipHeights(1)
	uassert.Equal(t, fda, Height())
	uassert.Equal(t, int64(15000), CarryingAt(owner, id, PeriodsElapsed(owner, id)))
	bookAs(cur, owner, id)
	uassert.Equal(t, int64(85000), BookedAmount(owner, id))
	testing.SkipHeights(5 * period)
	uassert.Equal(t, int64(0), Due(owner, id))
	assertSound(t, owner)
}

// FullyDepreciatedAt against the definition, over schedules that reach the
// floor early, at Life, never before Life (a halving that stalls at 1), the
// degenerate zero-charge shape, and a MaxLife degenerate schedule (the
// search's cost bound). For each, k is checked two independent ways: the
// definition (CarryingAt(k) is salvage and CarryingAt(k-1) is not) and, for
// short lives, a linear scan. Straight-line stays at Life.
func TestAudit202612_W2B1_FloorPeriodMatchesTheSchedule(cur realm, t *testing.T) {
	owner := addr("az12-w2b1-table")
	openAs(cur, owner)

	cases := []struct {
		name          string
		cost, salvage int64
		life          int32
		num, den      int64
		wantK         int32
	}{
		{"early floor at 1", 100000, 15000, 20, 9, 10, 1},
		{"early floor at 4", 1000, 100, 50, 1, 2, 4},
		{"double declining reaches Life", slCost, slSalvage, slLife, 2, 10, slLife},
		{"stalls at 1 above salvage 0", 1000, 0, 50, 1, 2, 50},
		{"zero charge until Life", 10, 0, 5, 1, 100, 5},
		{"MaxLife degenerate", 10, 0, depreciation.MaxLife, 1, 100, depreciation.MaxLife},
		{"at the cost cap", MaxAssetCost, 1000, 30, 1, 2, 0}, // k from the scan
	}
	for _, c := range cases {
		id := placeDecliningAs(cur, owner, "d", c.cost, c.salvage, c.life, c.num, c.den, slPeriod)
		_, _, _, _, _, _, _, placedAt, _, _, _, _, _ := AssetInfo(owner, id)
		s, err := depreciation.NewDeclining(c.cost, c.salvage, c.life, c.num, c.den)
		uassert.NoError(t, err)

		got := FullyDepreciatedAt(owner, id)
		uassert.Equal(t, int64(0), (got-placedAt)%slPeriod, c.name+": whole periods")
		k := int32((got - placedAt) / slPeriod)

		// The definition.
		ck, err := s.CarryingAt(k)
		uassert.NoError(t, err)
		uassert.Equal(t, c.salvage, ck, c.name+": salvage at k")
		if k > 1 {
			prev, err := s.CarryingAt(k - 1)
			uassert.NoError(t, err)
			uassert.True(t, prev != c.salvage, c.name+": not salvage at k-1")
		}
		uassert.True(t, k >= 1 && k <= c.life, c.name+": k in [1, Life]")

		// The scan, where it is cheap.
		if c.life <= 50 {
			scan := c.life
			for n := int32(1); n <= c.life; n++ {
				cn, err := s.CarryingAt(n)
				uassert.NoError(t, err)
				if cn == c.salvage {
					scan = n
					break
				}
			}
			uassert.Equal(t, scan, k, c.name+": linear scan")
		}
		if c.wantK != 0 {
			uassert.Equal(t, c.wantK, k, c.name)
		}
	}

	// The floor at EVERY period of a 10-period life. Cost 1024 halving gives
	// 512, 256, ..., 2 before the clamp; salvage (1024>>k)+1 is first crossed
	// in period k, and salvage 0 is reached only at Life. A search that is
	// right only at the ends of the range (the planted defect that sharpened
	// this test: `hi = mid - 1` passed every case above) fails in the middle.
	for k := int32(1); k <= 10; k++ {
		salvage := int64(0)
		if k < 10 {
			salvage = int64(1024>>uint(k)) + 1
		}
		id := placeDecliningAs(cur, owner, "h", 1024, salvage, 10, 1, 2, slPeriod)
		_, _, _, _, _, _, _, placedAt, _, _, _, _, _ := AssetInfo(owner, id)
		uassert.Equal(t, placedAt+int64(k)*slPeriod, FullyDepreciatedAt(owner, id),
			"floor in period "+strconv.FormatInt(int64(k), 10))
	}

	sl := placeAs(cur, owner, "sl", slCost, slSalvage, slLife, slPeriod)
	_, _, _, _, _, _, _, placedAt, _, _, _, _, _ := AssetInfo(owner, sl)
	uassert.Equal(t, placedAt+int64(slLife)*slPeriod, FullyDepreciatedAt(owner, sl))
}

// --- W5C-2: the uppercase spelling of an owner ---

// Ported from audit_w5_assets_test.gno, widened to every read shape: the
// boolean, a panicking read, and Render. A mixed-case spelling is NOT a valid
// address and must not be folded onto the register.
func TestAudit202612_W5C2_UppercaseOwnerFindsTheRegister(cur realm, t *testing.T) {
	owner := addr("az12-w5c2-upper")
	openAs(cur, owner)
	id := placeAs(cur, owner, "scale", slCost, slSalvage, slLife, slPeriod)
	testing.SkipHeights(slPeriod)
	bookAs(cur, owner, id)

	up := address(strings.ToUpper(owner.String()))
	uassert.True(t, up.IsValid(), "precondition: the uppercase form is a valid address")
	uassert.True(t, up != owner, "precondition: it is a different address value")

	uassert.True(t, HasRegister(up))
	uassert.Equal(t, AssetCount(owner), AssetCount(up))
	uassert.Equal(t, BookedAmount(owner, id), BookedAmount(up, id))
	uassert.Equal(t, Label(owner, id), Label(up, id))
	uassert.Equal(t, FullyDepreciatedAt(owner, id), FullyDepreciatedAt(up, id))
	s1, c1, ok1 := CrossFoot(up)
	uassert.True(t, ok1)
	uassert.Equal(t, slPerStep, s1)
	uassert.Equal(t, slPerStep, c1)

	out := Render("/" + up.String())
	uassert.False(t, strings.Contains(out, "No register exists"))
	uassert.True(t, strings.Contains(out, "# Register of "+owner.String()),
		"the page names the canonical (lowercase) owner")
	uassert.Equal(t, Render("/"+owner.String()), out)

	// Mixed case: flip one letter after the "g1" prefix.
	s := owner.String()
	var mixed address
	for i := 2; i < len(s); i++ {
		if s[i] >= 'a' && s[i] <= 'z' {
			mixed = address(s[:i] + strings.ToUpper(s[i:i+1]) + s[i+1:])
			break
		}
	}
	uassert.True(t, mixed != "", "precondition: a letter to flip")
	uassert.False(t, mixed.IsValid(), "precondition: mixed case is not a valid address")
	uassert.False(t, HasRegister(mixed))
	uassert.True(t, strings.Contains(Render("/"+mixed.String()), "No register exists"))
	uassert.PanicsContains(t, cur, "no register for", func() { AssetCount(mixed) })

	// The uppercase spelling of an address with NO register still has none.
	other := address(strings.ToUpper(addr("az12-w5c2-none").String()))
	uassert.True(t, other.IsValid())
	uassert.False(t, HasRegister(other))
}
