package nftmarket

import (
	"strings"
	"testing"
)

func TestEstimateFeeFlat(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	SetFee(cross(cur), "flat", 250000)
	if got := EstimateFee(1000000); got != 250000 {
		t.Fatalf("expected 250000 flat fee, got %d", got)
	}
	if got := EstimateFee(100000); got != 100000 {
		t.Fatalf("expected 100000 (price cap), got %d", got)
	}
}

func TestEstimateFeePercent(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	SetFee(cross(cur), "percent", 500)
	if got := EstimateFee(1000000); got != 50000 {
		t.Fatalf("expected 50000 fee for 1 GNOT at 500 bps, got %d", got)
	}
	if got := EstimateFee(0); got != 0 {
		t.Fatalf("expected 0 for zero price, got %d", got)
	}
}

func TestGetFee(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	SetFee(cross(cur), "percent", 250)
	got := GetFee()
	if !strings.Contains(got, "percent|250") {
		t.Fatalf("expected 'percent|250', got %q", got)
	}
}

func TestGetListingsPageEmpty(cur realm, t *testing.T) {
	got := GetListingsPage(0, 10)
	if got != "" {
		t.Fatalf("expected empty page, got %q", got)
	}
}

func TestSetPausedAdminOnly(cur realm, t *testing.T) {
	nonAdmin := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	testing.SetRealm(testing.NewUserRealm(nonAdmin))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected SetPaused to fail for non-admin")
		}
	}()
	SetPaused(cross(cur), true)
	t.Fatal("unreachable: SetPaused should have panicked")
}

func TestRegisterCollectionAdminOnly(cur realm, t *testing.T) {
	nonAdmin := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	testing.SetRealm(testing.NewUserRealm(nonAdmin))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected RegisterCollection to fail for non-admin")
		}
	}()
	RegisterCollection(cross(cur), "testcoll", "gno.land/r/test/collection")
	t.Fatal("unreachable: RegisterCollection should have panicked")
}

func TestRegisterCollectionValid(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	RegisterCollection(cross(cur), "mycoll", "gno.land/r/g1t2mur5wq232ynst7tn2dfvq3qvppp3s0rkk6xm/nftcollection")
}

func TestRegisterCollectionEmptyID(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected RegisterCollection to fail for empty collection ID")
		}
	}()
	RegisterCollection(cross(cur), "", "gno.land/r/test/collection")
	t.Fatal("unreachable: RegisterCollection should have panicked")
}

func TestRegisterCollectionEmptyRealm(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected RegisterCollection to fail for empty realm path")
		}
	}()
	RegisterCollection(cross(cur), "mycoll", "")
	t.Fatal("unreachable: RegisterCollection should have panicked")
}

func TestGetOffersPageEmpty(cur realm, t *testing.T) {
	got := GetOffersPage(0, 10)
	if got != "" {
		t.Fatalf("expected empty offers page, got %q", got)
	}
}

func TestMakeOfferRequiresValidPrice(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected MakeOffer to fail for zero price")
		}
	}()
	MakeOffer(cross(cur), "default", 1, 0, 9999999999)
	t.Fatal("unreachable: MakeOffer should have panicked")
}

func TestCancelOfferNoOffer(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected CancelOffer to fail when no offer exists")
		}
	}()
	CancelOffer(cross(cur), "default", 1)
	t.Fatal("unreachable: CancelOffer should have panicked")
}

func TestTakeOfferNoOffer(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected TakeOffer to fail when no offer exists")
		}
	}()
	TakeOffer(cross(cur), "default", 1)
	t.Fatal("unreachable: TakeOffer should have panicked")
}

// --- Quote and median tests ---

func TestCalculateMedianOdd(cur realm, t *testing.T) {
	amounts := []int64{100, 200, 300}
	if got := calculateMedian(amounts); got != 200 {
		t.Fatalf("expected median 200, got %d", got)
	}
}

func TestCalculateMedianEven(cur realm, t *testing.T) {
	amounts := []int64{100, 200, 300, 400}
	if got := calculateMedian(amounts); got != 250 {
		t.Fatalf("expected median 250 (midpoint of 200 and 300), got %d", got)
	}
}

func TestCalculateMedianEvenRounding(cur realm, t *testing.T) {
	amounts := []int64{100, 200, 300, 301}
	if got := calculateMedian(amounts); got != 250 {
		t.Fatalf("expected median 250 (midpoint of 200 and 300, rounded down), got %d", got)
	}
}

func TestCalculateMedianSingle(cur realm, t *testing.T) {
	amounts := []int64{42}
	if got := calculateMedian(amounts); got != 42 {
		t.Fatalf("expected median 42, got %d", got)
	}
}

func TestCalculateMedianEmpty(cur realm, t *testing.T) {
	amounts := []int64{}
	if got := calculateMedian(amounts); got != 0 {
		t.Fatalf("expected median 0 for empty list, got %d", got)
	}
}

func TestCalculateMedianOverflowSafe(cur realm, t *testing.T) {
	// Large values near int64 max - addition would overflow, subtraction is safe
	max := int64(9223372036854775807)
	amounts := []int64{max - 100, max}
	if got := calculateMedian(amounts); got != max - 50 {
		t.Fatalf("expected overflow-safe median %d, got %d", max-50, got)
	}
}

func TestSelectQuoteSeedNoSales(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	quote := selectQuote("mycoll", 1)
	if quote.Source != "seed" {
		t.Fatalf("expected seed source, got %s", quote.Source)
	}
	if quote.Amount != seedPriceUGNOT {
		t.Fatalf("expected seed amount %d, got %d", seedPriceUGNOT, quote.Amount)
	}
	if quote.VeryStale {
		t.Fatal("expected fresh seed, not very stale")
	}
}

func TestSelectQuoteBlockStaleSeed(cur realm, t *testing.T) {
	// With no sales and realm init time in the past, seed should be fresh
	// This test just verifies the block path returns the right shape
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	quote := selectQuote("mycoll", 999999)
	if quote.Source == "block" && quote.Amount != 0 {
		t.Fatal("block quote should have amount 0")
	}
	if quote.Source != "block" && quote.Source != "seed" {
		t.Fatalf("unexpected source: %s", quote.Source)
	}
}

func TestRecordSaleExcludesWashTrade(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	// Sale where buyer == seller should be excluded
	recordSale(cross(cur), "mycoll", 1, 1000000, owner, owner)
	if len(sales) != 0 {
		t.Fatalf("expected 0 sales (wash trade excluded), got %d", len(sales))
	}
}

func TestRecordSaleDistinctBuyers(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(owner))
	buyer1 := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	buyer2 := address("g1a2s3d4f5g6h7j8k9l0q1w2e3r4t5y6u7i8o9p0")

	// Record sales with 2 distinct buyers
	recordSale(cross(cur), "mycoll", 1, 1000000, buyer1, owner)
	recordSale(cross(cur), "mycoll", 1, 2000000, buyer2, owner)

	if len(sales) != 2 {
		t.Fatalf("expected 2 sales, got %d", len(sales))
	}

	// With only 2 distinct buyers (< minDistinctBuyers=3), token median should not be valid
	quote := selectQuote("mycoll", 1)
	if quote.Source == "token" {
		t.Fatal("expected not-token source with only 2 distinct buyers")
	}
}
