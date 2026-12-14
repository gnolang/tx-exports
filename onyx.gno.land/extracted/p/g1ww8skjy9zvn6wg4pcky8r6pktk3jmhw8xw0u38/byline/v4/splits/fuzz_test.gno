package splits

import (
	"testing"
)

// Deterministic 1,000-iteration property-based fuzz suite for zero-dust conservation,
// non-negativity, and overflow safety across arbitrary prime/composite totals and
// multi-recipient basis-point partitions.

func TestPropertyBasedFuzzZeroDustConservation1000Cases(t *testing.T) {
	addrs := []address{
		address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38"),
		address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c"),
		address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"),
		address("g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x"),
		address("g1234567890abcdefghijklmnopqrstuvwxyz01"),
	}
	// Keep only valid Gno addresses
	var validAddrs []address
	for _, a := range addrs {
		if a.IsValid() {
			validAddrs = append(validAddrs, a)
		}
	}
	if len(validAddrs) < 4 {
		t.Fatalf("expected at least 4 valid test addresses")
	}

	// Deterministic LCG PRNG (reproducible across GnoVM runs)
	var seed uint64 = 0x5EED123456789ABC
	next := func() uint64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return seed >> 16
	}

	for iter := 0; iter < 1000; iter++ {
		n := 2 + int(next()%uint64(len(validAddrs)-1)) // 2..5 recipients
		// Choose totals spanning tiny primes (1, 3, 7), realistic ugnot, and large values
		var total int64
		switch iter % 5 {
		case 0:
			total = 1 + int64(next()%97)
		case 1:
			total = 1_000_003 + int64(next()%5_000_000)
		case 2:
			total = 10_000_000_007 + int64(next()%999_999_999)
		case 3:
			total = MaxSafeTotal - int64(next()%10_000)
		default:
			total = 100 + int64(next()%1_000_000_000)
		}

		// Partition 10,000 bps across n recipients (each >= 1 bps)
		rem := BpsDenominator - int64(n)
		recs := make([]Recipient, n)
		for i := 0; i < n; i++ {
			extra := int64(0)
			if i == n-1 {
				extra = rem
			} else if rem > 0 {
				extra = int64(next() % uint64(rem/2+1))
				rem -= extra
			}
			recs[i] = Recipient{
				Addr: validAddrs[i%len(validAddrs)],
				Bps:  1 + extra,
				Role: "fuzz",
			}
		}

		allocs, err := Compute(total, recs)
		if err != nil {
			t.Fatalf("iter %d failed unexpectedly: total=%d err=%v", iter, total, err)
		}
		if len(allocs) != n {
			t.Fatalf("iter %d: expected %d allocations, got %d", iter, n, len(allocs))
		}

		var sum int64
		for i, a := range allocs {
			if a.Amount < 0 {
				t.Fatalf("iter %d: negative allocation at %d: %d", iter, i, a.Amount)
			}
			sum += a.Amount
		}
		if sum != total {
			t.Fatalf("iter %d: conservation violated: sum=%d != total=%d", iter, sum, total)
		}
	}
}

func TestBoundaryOverflowAndMaxRecipientsRejected(t *testing.T) {
	a := address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	b := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")

	// MaxSafeTotal must succeed; MaxSafeTotal + 1 must fail
	if _, err := Compute(MaxSafeTotal, []Recipient{{Addr: a, Bps: 7000}, {Addr: b, Bps: 3000}}); err != nil {
		t.Fatalf("MaxSafeTotal rejected: %v", err)
	}
	if _, err := Compute(MaxSafeTotal+1, []Recipient{{Addr: a, Bps: 7000}, {Addr: b, Bps: 3000}}); err == nil {
		t.Fatalf("MaxSafeTotal+1 unexpectedly accepted")
	}

	// MaxRecipients + 1 must fail
	tooMany := make([]Recipient, MaxRecipients+1)
	for i := range tooMany {
		tooMany[i] = Recipient{Addr: a, Bps: 100}
	}
	if _, err := Compute(1_000_000, tooMany); err == nil {
		t.Fatalf("MaxRecipients+1 unexpectedly accepted")
	}
}

func TestPropertyBasedFuzz2HopDAGConservation1000Cases(t *testing.T) {
	author := address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	coAuthor := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	buyer := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	ref := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	hopAddrs := []address{
		address("g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x"),
		address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c"),
		address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"),
	}

	var seed uint64 = 0x2A0F9876543210EF
	next := func() uint64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return seed >> 16
	}

	for iter := 0; iter < 1000; iter++ {
		total := 1 + int64(next()%5_000_000)
		if iter%4 == 0 {
			total = 2_000_003 + int64(next()%997)
		}
		n1 := 1 + int(next()%4)
		n2 := int(next() % 5)
		hop1 := make([]CitationShare, n1)
		for i := 0; i < n1; i++ {
			hop1[i] = CitationShare{PostID: uint64(10 + i), Author: hopAddrs[i%len(hopAddrs)]}
		}
		hop2 := make([]CitationShare, n2)
		for i := 0; i < n2; i++ {
			hop2[i] = CitationShare{PostID: uint64(1 + i), Author: hopAddrs[(i+1)%len(hopAddrs)]}
		}
		citBps := int64(400 + (next() % 1601))
		coBps := int64(next() % 3001)
		refBps := int64(next() % 501)

		recs, err := BuildEditionSplits2Hop(author, coAuthor, coBps, buyer, ref, refBps, hop1, hop2, citBps)
		if err != nil {
			t.Fatalf("iter %d BuildEditionSplits2Hop failed: %v", iter, err)
		}
		allocs, err := Compute(total, recs)
		if err != nil {
			t.Fatalf("iter %d Compute failed: %v", iter, err)
		}
		var sum int64
		for i, a := range allocs {
			if a.Amount < 0 {
				t.Fatalf("iter %d negative allocation at %d", iter, i)
			}
			sum += a.Amount
		}
		if sum != total {
			t.Fatalf("iter %d 2-hop conservation violated: sum=%d total=%d", iter, sum, total)
		}
	}
}

func TestSecondarySaleSplitsPerpetual2HopConservation500Cases(t *testing.T) {
	seller := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	author := address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	coAuthor := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	hop1 := []CitationShare{{PostID: 2, Author: address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")}}
	hop2 := []CitationShare{{PostID: 1, Author: address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")}}

	var seed uint64 = 0x5EC0AD42
	for iter := 0; iter < 500; iter++ {
		seed = seed*6364136223846793005 + 1442695040888963407
		total := int64(100000 + (seed>>16)%9_999_991)
		royaltyBps := int64(500 + (seed>>8)%1500)
		recs, err := BuildSecondarySaleSplits(seller, royaltyBps, author, coAuthor, 2000, hop1, hop2, 1500)
		if err != nil {
			t.Fatalf("iter %d BuildSecondarySaleSplits failed: %v", iter, err)
		}
		allocs, err := Compute(total, recs)
		if err != nil {
			t.Fatalf("iter %d Compute failed: %v", iter, err)
		}
		var sum int64
		for _, a := range allocs {
			sum += a.Amount
		}
		if sum != total {
			t.Fatalf("iter %d conservation failed: %d != %d", iter, sum, total)
		}
	}
}
