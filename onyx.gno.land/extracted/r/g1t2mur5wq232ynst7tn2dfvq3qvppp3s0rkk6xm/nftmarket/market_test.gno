package nftmarket

import (
	"strings"
	"testing"
)

func TestEstimateFeeFlat(cur realm, t *testing.T) {
	SetFee(cross(cur), "flat", 250000)
	if got := EstimateFee(1000000); got != 250000 {
		t.Fatalf("expected 250000 flat fee, got %d", got)
	}
	if got := EstimateFee(100000); got != 100000 {
		t.Fatalf("expected 100000 (price cap), got %d", got)
	}
}

func TestEstimateFeePercent(cur realm, t *testing.T) {
	SetFee(cross(cur), "percent", 500)
	if got := EstimateFee(1000000); got != 50000 {
		t.Fatalf("expected 50000 fee for 1 GNOT at 500 bps, got %d", got)
	}
	if got := EstimateFee(0); got != 0 {
		t.Fatalf("expected 0 for zero price, got %d", got)
	}
}

func TestGetFee(cur realm, t *testing.T) {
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
