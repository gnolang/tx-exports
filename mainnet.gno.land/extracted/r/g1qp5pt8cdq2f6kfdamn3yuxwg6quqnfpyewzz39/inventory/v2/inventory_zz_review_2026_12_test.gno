package inventory

// Independent pre-deploy review tests. VERSION-AGNOSTIC on purpose: they use
// only API present in both v1 and v2, so the same bytes can be run against
// v1's inventory.gno to show which ones distinguish the two.

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// W5B-1 as a property, not as v2's chosen message: goods the realm ACCEPTS
// must be shippable. A refusal is also fine, as long as it leaves nothing.
func TestReview_W5B1_AcceptedGoodsAreShippable(cur realm, t *testing.T) {
	o := addr("rv_inv_ship")
	openAs(cur, o)
	addFIFOAs(cur, o, "X", "x")

	testing.SetRealm(testing.NewUserRealm(o))
	r := revive(func() { Receive(cross(cur), "X", 1, maxInt64/2+1) })
	if r == nil {
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.NotAborts(t, cur, func() { Ship(cross(cur), "X", 1) },
			"a receipt the realm accepted must be shippable")
	} else {
		uassert.Equal(t, int64(0), OnHand(o, "X"), "a refused receipt leaves no goods")
		uassert.Equal(t, 0, EntryCount(o), "and posts nothing")
	}
}

// W5B-1, second symptom: whatever happens to one oversized receipt, an
// unrelated item must keep receiving and shipping.
func TestReview_W5B1_OneItemCannotBlockAnother(cur realm, t *testing.T) {
	o := addr("rv_inv_block")
	openAs(cur, o)
	addFIFOAs(cur, o, "BIG", "big")
	addFIFOAs(cur, o, "OTHER", "other")

	testing.SetRealm(testing.NewUserRealm(o))
	_ = revive(func() { Receive(cross(cur), "BIG", 1, maxInt64) })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Receive(cross(cur), "OTHER", 1, 1) }, "other item receives")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { Ship(cross(cur), "OTHER", 1) }, "other item ships")
}

// W5B-3: the uppercase spelling of an owner reads that owner's register.
func TestReview_W5B3_UppercaseSpellingReads(cur realm, t *testing.T) {
	o := addr("rv_inv_upper")
	openAs(cur, o)
	up := address(strings.ToUpper(o.String()))
	uassert.True(t, up.IsValid(), "precondition")
	uassert.True(t, HasRegister(up), "uppercase spelling finds the register")
	uassert.False(t, strings.Contains(Render(up.String()), "No register exists"), "and Render shows it")
}

// RESIDUAL of the W5B-3 fix (not a v2 regression). address.IsValid decodes
// with btcutil's bech32.DecodeNoLimit, which accepts BOTH the bech32 and the
// bech32m checksum. So one 20-byte address has a second valid lowercase
// spelling that ownerKey's case fold does not reach. The two strings below
// were computed off-chain from the same 20 bytes as addr("rv_inv_m"); the
// first assertion checks that encoder against the toolchain.
func TestReview_W5B3_Bech32mSpellingIsValidButMisses(cur realm, t *testing.T) {
	o := addr("rv_inv_m")
	uassert.Equal(t, "g1wfm976twwe0k6h6lta047h6lta047h6lea3szd", o.String(), "encoder self-check")
	m := address("g1wfm976twwe0k6h6lta047h6lta047h6lvppu80")
	uassert.True(t, m.IsValid(), "the bech32m spelling passes IsValid")
	uassert.True(t, m != o, "and is a different string")

	openAs(cur, o)
	uassert.True(t, HasRegister(o), "control: canonical spelling reads")
	// Pin of the residual: the bech32m spelling (either case) reads no register.
	uassert.False(t, HasRegister(m), "bech32m spelling misses the register")
	uassert.False(t, HasRegister(address(strings.ToUpper(m.String()))), "so does its uppercase")
	uassert.True(t, strings.Contains(Render(m.String()), "No register exists"), "Render denies it")
}

// The overflow proof's load-bearing step is C <= R per pool, for every
// method including WAVG's truncating re-anchor. Pseudo-random interleavings
// of receipts and shipments, with awkward quantities and costs, checking
// after EVERY operation that charged <= received, that the pool cross-foots,
// that every single charge is <= the cost on hand before it, and that the
// realm's posted counters agree with the pool.
func TestReview_CostConservationFuzz(cur realm, t *testing.T) {
	o := addr("rv_inv_fuzz")
	openAs(cur, o)
	addFIFOAs(cur, o, "F", "fifo")
	addLIFOAs(cur, o, "L", "lifo")
	addWAVGAs(cur, o, "W", "wavg")

	seed := uint64(0x9e3779b97f4a7c15)
	next := func(n uint64) int64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int64((seed >> 33) % n)
	}
	costs := []int64{0, 1, 2, 3, 7, 10, 97, 1000003, 999999999937}
	for _, sku := range []string{"F", "L", "W"} {
		ships, recvs, truncated := 0, 0, 0
		defer func(s string, sp, rp, tp *int) {
			if *sp < 50 || *rp < 50 || *tp < 10 {
				t.Errorf("%s vacuous: ships=%d receipts=%d truncating-ships=%d", s, *sp, *rp, *tp)
			}
		}(sku, &ships, &recvs, &truncated)
		for step := 0; step < 250; step++ {
			onHand := OnHand(o, sku)
			doShip := onHand > 0 && (next(2) == 0 || LotCount(o, sku) >= MaxLotsPerItem)
			if doShip {
				q := 1 + next(uint64(onHand))
				before := CostOnHand(o, sku)
				ch := shipAs(cur, o, sku, q)
				if ch < 0 || ch > before {
					t.Fatalf("%s step %d: charge %d outside [0, %d]", sku, step, ch, before)
				}
				ships++
				// A ship whose charge is not proportional in exact arithmetic
				// exercised integer truncation.
				if q < onHand && (ch*onHand != before*q) {
					truncated++
				}
			} else {
				q := 1 + next(13)
				c := costs[next(uint64(len(costs)))] + next(5)
				receiveAs(cur, o, sku, q, c)
				recvs++
			}
			_, rc := Received(o, sku)
			_, cc := Charged(o, sku)
			if cc > rc {
				t.Fatalf("%s step %d: charged %d > received %d", sku, step, cc, rc)
			}
			if _, _, _, ok := ItemCrossFoot(o, sku); !ok {
				t.Fatalf("%s step %d: cost cross-foot fails", sku, step)
			}
			if _, _, ok := Invariant(o, sku); !ok {
				t.Fatalf("%s step %d: posted COGS disagrees", sku, step)
			}
			if _, _, ok := InvariantReceipts(o, sku); !ok {
				t.Fatalf("%s step %d: posted receipts disagree", sku, step)
			}
		}
		// Drain: shipping everything charges exactly what remains.
		if q := OnHand(o, sku); q > 0 {
			before := CostOnHand(o, sku)
			uassert.Equal(t, before, shipAs(cur, o, sku, q), sku+": drain charges exactly cost on hand")
		}
		_, rc := Received(o, sku)
		_, cc := Charged(o, sku)
		uassert.Equal(t, rc, cc, sku+": once drained, charged == received exactly")
	}
	assertSound(t, o)
}
