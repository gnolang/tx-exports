package batchauction

import (
	"testing"
)

var (
	alice = address("g1alice")
	bob   = address("g1bob")
	carol = address("g1carol")
	dave  = address("g1dave")
)

func b(id uint64, who address, price, qty int64) *Order {
	return &Order{ID: id, Owner: who, Side: Buy, Price: price, Qty: qty}
}

func s(id uint64, who address, price, qty int64) *Order {
	return &Order{ID: id, Owner: who, Side: Sell, Price: price, Qty: qty}
}

func fillQty(r Result, id uint64) int64 {
	var q int64
	for _, f := range r.Fills {
		if f.OrderID == id {
			q += f.Qty
		}
	}
	return q
}

func TestEmptyAndOneSided(t *testing.T) {
	if r := Clear(nil, 0); r.Volume != 0 || len(r.Fills) != 0 {
		t.Fatalf("empty book should not clear: %+v", r)
	}
	if r := Clear([]*Order{b(1, alice, 10, 5), b(2, bob, 11, 5)}, 0); r.Volume != 0 {
		t.Fatalf("buys only should not clear")
	}
}

func TestNoCross(t *testing.T) {
	r := Clear([]*Order{b(1, alice, 9, 5), s(2, bob, 10, 5)}, 0)
	if r.Volume != 0 || len(r.Fills) != 0 {
		t.Fatalf("book does not cross, got volume %d", r.Volume)
	}
}

func TestIgnoresInvalidOrders(t *testing.T) {
	r := Clear([]*Order{
		b(1, alice, 10, 0),
		b(2, alice, 0, 5),
		{ID: 3, Owner: alice, Side: Side(9), Price: 10, Qty: 5},
		nil,
		s(4, bob, 10, 5),
	}, 0)
	if r.Volume != 0 {
		t.Fatalf("only invalid buys present, expected no clear, got %d", r.Volume)
	}
}

func TestSimpleCrossUsesLowerMedianWithoutReference(t *testing.T) {
	r := Clear([]*Order{b(1, alice, 12, 10), s(2, bob, 10, 10)}, 0)
	if r.Volume != 10 || r.Price != 10 {
		t.Fatalf("want 10@10, got %d@%d", r.Volume, r.Price)
	}
	if fillQty(r, 1) != 10 || fillQty(r, 2) != 10 {
		t.Fatalf("both orders should fill fully: %+v", r.Fills)
	}
}

func TestReferencePriceBreaksTies(t *testing.T) {
	book := []*Order{b(1, alice, 12, 10), s(2, bob, 10, 10)}
	if r := Clear(book, 12); r.Price != 12 {
		t.Fatalf("ref 12 should pick 12, got %d", r.Price)
	}
	if r := Clear(book, 100); r.Price != 12 {
		t.Fatalf("ref far above should pick 12, got %d", r.Price)
	}
	if r := Clear(book, 11); r.Price != 10 {
		t.Fatalf("equidistant ref should pick the lower price, got %d", r.Price)
	}
}

func TestMaximisesVolume(t *testing.T) {
	// Demand: >=13:5, >=12:15, >=11:30. Supply: <=11:10, <=12:25, <=13:40.
	// Volumes: 11->10, 12->15, 13->5. Max at 12.
	book := []*Order{
		b(1, alice, 13, 5), b(2, bob, 12, 10), b(3, carol, 11, 15),
		s(4, dave, 11, 10), s(5, alice, 12, 15), s(6, bob, 13, 15),
	}
	r := Clear(book, 0)
	if r.Price != 12 || r.Volume != 15 {
		t.Fatalf("want 15@12, got %d@%d", r.Volume, r.Price)
	}
	if r.Demand != 15 || r.Supply != 25 {
		t.Fatalf("want demand 15 supply 25, got %d/%d", r.Demand, r.Supply)
	}
	// Buyers 1 and 2 fill fully; buyer 3 (limit 11 < 12) gets nothing.
	if fillQty(r, 1) != 5 || fillQty(r, 2) != 10 || fillQty(r, 3) != 0 {
		t.Fatalf("buy fills wrong: %+v", r.Fills)
	}
	// Seller 4 (limit 11) is strictly better: full 10. Seller 5 at the
	// marginal level gets the remaining 5. Seller 6 (limit 13) is out.
	if fillQty(r, 4) != 10 || fillQty(r, 5) != 5 || fillQty(r, 6) != 0 {
		t.Fatalf("sell fills wrong: %+v", r.Fills)
	}
}

func TestImbalanceBreaksVolumeTies(t *testing.T) {
	// Volume is 10 at both 10 and 11; imbalance is 30 at 10, 0 at 11.
	book := []*Order{
		b(1, alice, 11, 10), b(2, bob, 10, 30),
		s(3, carol, 10, 10),
	}
	// At 10: demand 40, supply 10 -> vol 10, imb 30.
	// At 11: demand 10, supply 10 -> vol 10, imb 0.
	r := Clear(book, 0)
	if r.Price != 11 || r.Volume != 10 {
		t.Fatalf("want 10@11, got %d@%d", r.Volume, r.Price)
	}
	if fillQty(r, 1) != 10 || fillQty(r, 2) != 0 {
		t.Fatalf("only the 11 bid should fill: %+v", r.Fills)
	}
}

func TestProRataAtMarginalLevel(t *testing.T) {
	// One seller of 60@10 meets three bids of 40, 40, 20 at 10: pro rata 24/24/12.
	book := []*Order{
		s(1, alice, 10, 60),
		b(2, bob, 10, 40), b(3, carol, 10, 40), b(4, dave, 10, 20),
	}
	r := Clear(book, 0)
	if r.Volume != 60 || r.Price != 10 {
		t.Fatalf("want 60@10, got %d@%d", r.Volume, r.Price)
	}
	if fillQty(r, 2) != 24 || fillQty(r, 3) != 24 || fillQty(r, 4) != 12 {
		t.Fatalf("pro rata wrong: %d %d %d", fillQty(r, 2), fillQty(r, 3), fillQty(r, 4))
	}
}

func TestRoundingLeftoversGoToOldest(t *testing.T) {
	// 2 units across three bids of 1: floor shares are 0, leftovers to ids 5 and 7.
	book := []*Order{
		s(1, alice, 10, 2),
		b(9, bob, 10, 1), b(5, carol, 10, 1), b(7, dave, 10, 1),
	}
	r := Clear(book, 0)
	if fillQty(r, 5) != 1 || fillQty(r, 7) != 1 || fillQty(r, 9) != 0 {
		t.Fatalf("leftovers should go to lowest ids: %+v", r.Fills)
	}
}

func TestMulDivNoOverflow(t *testing.T) {
	big := int64(4_000_000_000_000_000_000) // 4e18
	if got := mulDiv(big, big, big); got != big {
		t.Fatalf("mulDiv(%d,%d,%d) = %d", big, big, big, got)
	}
	if got := mulDiv(7, 3, 2); got != 10 {
		t.Fatalf("floor(21/2) = 10, got %d", got)
	}
}

func TestSideString(t *testing.T) {
	if Buy.String() != "buy" || Sell.String() != "sell" || Side(0).String() != "invalid" {
		t.Fatal("side strings")
	}
}

// --- property test ---------------------------------------------------------

type rng struct{ x uint64 }

func (r *rng) next() uint64 {
	r.x ^= r.x << 13
	r.x ^= r.x >> 7
	r.x ^= r.x << 17
	return r.x
}

func (r *rng) intn(n int64) int64 { return int64(r.next() % uint64(n)) }

var owners = []address{alice, bob, carol, dave}

func randomBook(r *rng) []*Order {
	n := 1 + r.intn(24)
	var book []*Order
	for i := int64(0); i < n; i++ {
		side := Buy
		if r.intn(2) == 0 {
			side = Sell
		}
		book = append(book, &Order{
			ID:    uint64(i + 1),
			Owner: owners[r.intn(4)],
			Side:  side,
			Price: 90 + r.intn(21), // 90..110: lots of crossing and shared levels
			Qty:   1 + r.intn(50),
		})
	}
	return book
}

func copyBook(book []*Order) []*Order {
	out := make([]*Order, len(book))
	for i, o := range book {
		c := *o
		out[i] = &c
	}
	return out
}

func bruteMaxVolume(book []*Order) int64 {
	var best int64
	for _, p := range book {
		var d, sp int64
		for _, o := range book {
			if o.Side == Buy && o.Price >= p.Price {
				d += o.Qty
			}
			if o.Side == Sell && o.Price <= p.Price {
				sp += o.Qty
			}
		}
		if v := min64(d, sp); v > best {
			best = v
		}
	}
	return best
}

func TestPropertiesOnRandomBooks(t *testing.T) {
	r := &rng{x: 0x9E3779B97F4A7C15}
	for iter := 0; iter < 150; iter++ {
		book := randomBook(r)
		ref := int64(0)
		if r.intn(2) == 0 {
			ref = 90 + r.intn(21)
		}
		res := Clear(copyBook(book), ref)

		// 1. Volume is the maximum achievable at any single price.
		if want := bruteMaxVolume(book); res.Volume != want {
			t.Fatalf("iter %d: volume %d, brute-force max %d", iter, res.Volume, want)
		}

		// 2. Conservation and limit-price respect.
		byID := map[uint64]*Order{}
		for _, o := range book {
			byID[o.ID] = o
		}
		var bought, sold int64
		for _, f := range res.Fills {
			o := byID[f.OrderID]
			if f.Qty <= 0 || f.Qty > o.Qty {
				t.Fatalf("iter %d: fill %d outside (0, %d]", iter, f.Qty, o.Qty)
			}
			if f.Side == Buy {
				bought += f.Qty
				if o.Price < res.Price {
					t.Fatalf("iter %d: buy limit %d filled at %d", iter, o.Price, res.Price)
				}
			} else {
				sold += f.Qty
				if o.Price > res.Price {
					t.Fatalf("iter %d: sell limit %d filled at %d", iter, o.Price, res.Price)
				}
			}
		}
		if bought != res.Volume || sold != res.Volume {
			t.Fatalf("iter %d: bought %d sold %d volume %d", iter, bought, sold, res.Volume)
		}

		// 3. Price priority: an order better than the clearing price never
		// fills less than its full size while a worse-priced order fills.
		for _, f := range res.Fills {
			o := byID[f.OrderID]
			for _, other := range book {
				if other.Side != o.Side {
					continue
				}
				better := (o.Side == Buy && other.Price > o.Price) || (o.Side == Sell && other.Price < o.Price)
				if better && fillQtyOf(res, other.ID) != other.Qty {
					t.Fatalf("iter %d: order %d filled while better order %d was not full", iter, o.ID, other.ID)
				}
			}
		}

		// 4. Input order is irrelevant: reversing the slice changes nothing.
		rev := copyBook(book)
		for i, j := 0, len(rev)-1; i < j; i, j = i+1, j-1 {
			rev[i], rev[j] = rev[j], rev[i]
		}
		res2 := Clear(rev, ref)
		if res2.Price != res.Price || res2.Volume != res.Volume {
			t.Fatalf("iter %d: reordering changed the result", iter)
		}
		for _, o := range book {
			if fillQtyOf(res, o.ID) != fillQtyOf(res2, o.ID) {
				t.Fatalf("iter %d: reordering changed the fill of order %d", iter, o.ID)
			}
		}
	}
}

func fillQtyOf(r Result, id uint64) int64 { return fillQty(r, id) }
