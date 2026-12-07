package assets

// Independent pre-deploy review tests (reviewer-added, TestReview_*).

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/depreciation"
	"gno.land/p/nt/uassert/v0"
)

// tiny deterministic LCG
type rvLCG struct{ s uint64 }

func (r *rvLCG) next() uint64 {
	r.s = r.s*6364136223846793005 + 1442695040888963407
	return r.s >> 11
}
func (r *rvLCG) in(lo, hi int64) int64 { // inclusive
	return lo + int64(r.next()%uint64(hi-lo+1))
}

// (c) floorPeriod against a linear scan, and CarryingAt monotonicity, over
// pseudo-random declining schedules including salvage 0, near-cost salvage,
// Life 1, den up to the overflow precondition, and costs at MaxAssetCost.
func TestReview_FloorPeriodVsLinearScanRandom(t *testing.T) {
	r := &rvLCG{s: 0x5eed}
	checked, early := 0, 0
	for i := 0; i < 400; i++ {
		var cost int64
		switch i % 4 {
		case 0:
			cost = r.in(1, 50)
		case 1:
			cost = r.in(51, 100000)
		case 2:
			cost = r.in(100000, 1_000_000_000)
		default:
			cost = MaxAssetCost - r.in(0, 1000)
		}
		var salvage int64
		switch r.in(0, 3) {
		case 0:
			salvage = 0
		case 1:
			salvage = cost - 1
		default:
			salvage = r.in(0, cost-1)
		}
		life := int32(r.in(1, 40))
		den := r.in(2, 9000)
		num := r.in(1, den-1)
		if r.in(0, 2) == 0 {
			num = den - 1 // aggressive rate
		}
		s, err := depreciation.NewDeclining(cost, salvage, life, num, den)
		if err != nil {
			continue
		}
		// linear scan + monotonicity
		scan := int32(-1)
		prev, _ := s.CarryingAt(0)
		uassert.Equal(t, cost, prev)
		for n := int32(1); n <= life+2; n++ {
			c, err := s.CarryingAt(n)
			uassert.NoError(t, err)
			if c > prev || c < salvage {
				t.Fatalf("non-monotone or below salvage: cost=%d salv=%d life=%d %d/%d n=%d c=%d prev=%d",
					cost, salvage, life, num, den, n, c, prev)
			}
			if c == salvage && scan < 0 {
				scan = n
			}
			prev = c
		}
		got := floorPeriod(s)
		if got != scan {
			t.Fatalf("floorPeriod=%d scan=%d cost=%d salv=%d life=%d %d/%d",
				got, scan, cost, salvage, life, num, den)
		}
		if got < life {
			early++
		}
		checked++
	}
	t.Logf("checked %d schedules, %d with floor before Life", checked, early)
	uassert.True(t, checked > 300, "enough schedules ran")
	uassert.True(t, early > 20, "the early-floor branch was exercised")

	// Straight-line: the floor is always Life (so delegating to
	// p/depreciation's FullyDepreciatedAt is right).
	for i := 0; i < 200; i++ {
		cost := r.in(1, MaxAssetCost)
		salvage := r.in(0, cost-1)
		life := int32(r.in(1, 60))
		s, err := depreciation.New(cost, salvage, life)
		if err != nil {
			continue
		}
		for n := int32(1); n < life; n++ {
			c, _ := s.CarryingAt(n)
			if c == salvage {
				t.Fatalf("straight-line at salvage before Life: %d %d %d n=%d", cost, salvage, life, n)
			}
		}
	}
}

// (b) Retire convention as a property: for each (life, offset, pre-book)
// combination the mark lands exactly where the spec says, never past
// max(Life, elapsed), and both invariants hold.
func TestReview_RetireConventionProperty(cur realm, t *testing.T) {
	type tc struct {
		life    int32
		decl    bool
		prebook int64 // blocks before an intermediate BookThrough (0 = none)
		offset  int64 // total blocks from placement to Retire
	}
	var cases []tc
	for _, life := range []int32{1, 2, 3} {
		for _, decl := range []bool{false, true} {
			for _, off := range []int64{0, 1, 99, 100, 101, 199, 200, 201, 299, 300, 301, 450} {
				cases = append(cases, tc{life, decl, 0, off})
				if off > 100 {
					cases = append(cases, tc{life, decl, 100, off})
					cases = append(cases, tc{life, decl, off, off}) // book in same block, then retire
				}
			}
		}
	}
	for i, c := range cases {
		owner := addr("rv-ret-" + strconv.Itoa(i))
		openAs(cur, owner)
		var id uint64
		if c.decl {
			id = placeDecliningAs(cur, owner, "d", 10000, 7, c.life, 1, 10, slPeriod)
		} else {
			id = placeAs(cur, owner, "s", 10000, 7, c.life, slPeriod)
		}
		done := int64(0)
		if c.prebook > 0 {
			testing.SkipHeights(c.prebook)
			done = c.prebook
			bookAs(cur, owner, id)
		}
		testing.SkipHeights(c.offset - done)
		n := int32(c.offset / slPeriod)
		want := n
		if n < c.life && c.offset%slPeriod != 0 {
			want = n + 1
		}
		before := BookedAmount(owner, id)
		posted := retireAs(cur, owner, id)
		got := BookedThrough(owner, id)
		name := "case " + strconv.Itoa(i) + " life=" + strconv.Itoa(int(c.life)) +
			" off=" + strconv.FormatInt(c.offset, 10)
		uassert.Equal(t, want, got, name)
		max := c.life
		if n > max {
			max = n
		}
		uassert.True(t, got <= max, name+": not past max(Life, elapsed)")
		acc := AccumulatedAt(owner, id, got)
		uassert.Equal(t, acc, BookedAmount(owner, id), name)
		uassert.Equal(t, acc-before, posted, name)
		assertSound(t, owner)
		uassert.Equal(t, int64(0), Due(owner, id), name)
	}
}

// (d) An uppercase CALLER (if the harness admits one) must not open a second
// register for the same owner, and must land on the lowercase register.
func TestReview_UppercaseCallerNoSecondRegister(cur realm, t *testing.T) {
	owner := addr("rv-upper-caller")
	openAs(cur, owner)
	up := address(strings.ToUpper(owner.String()))
	n0 := Registers()

	testing.SetRealm(testing.NewUserRealm(up))
	uassert.AbortsContains(t, cur, "already has a register", func() {
		OpenRegister(cross(cur))
	})
	uassert.Equal(t, n0, Registers())

	// a fresh owner that first appears in uppercase: the register is stored
	// under the lowercase key and found by both spellings, once.
	fresh := addr("rv-upper-fresh")
	freshUp := address(strings.ToUpper(fresh.String()))
	testing.SetRealm(testing.NewUserRealm(freshUp))
	OpenRegister(cross(cur))
	uassert.True(t, HasRegister(fresh))
	uassert.True(t, HasRegister(freshUp))
	testing.SetRealm(testing.NewUserRealm(fresh))
	uassert.AbortsContains(t, cur, "already has a register", func() {
		OpenRegister(cross(cur))
	})
	uassert.Equal(t, n0+1, Registers())
}

// (d) A Unicode spelling whose ToLower is a real owner's address (KELVIN SIGN
// U+212A lowercases to ASCII 'k') must NOT be folded onto the register.
func TestReview_UnicodeFoldNotAccepted(cur realm, t *testing.T) {
	var owner address
	for i := 0; i < 200; i++ {
		a := addr("rv-kelvin-" + strconv.Itoa(i))
		if strings.Contains(a.String()[2:], "k") {
			owner = a
			break
		}
	}
	uassert.True(t, owner != "", "precondition: an address with a k")
	openAs(cur, owner)
	s := owner.String()
	idx := strings.Index(s[2:], "k") + 2
	kelvin := address(s[:idx] + "K" + s[idx+1:])
	uassert.Equal(t, s, strings.ToLower(string(kelvin)), "precondition: ToLower folds Kelvin to k")
	uassert.False(t, kelvin.IsValid(), "precondition: not a valid address")
	uassert.False(t, HasRegister(kelvin))
	uassert.True(t, strings.Contains(Render("/"+string(kelvin)), "No register exists"))
	// all-uppercase with a Kelvin in it
	upk := address(strings.ToUpper(s[:idx]) + "K" + strings.ToUpper(s[idx+1:]))
	uassert.False(t, HasRegister(upk))
}
