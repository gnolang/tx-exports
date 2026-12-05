package oracle

import (
	"chain"
	"testing"
)

// Calling a package's own exported function from that same package's own
// test file always presents as "oracle calling oracle": Gno runs a
// function's body under its own declaring realm regardless of who crosses
// in (borrow rule #1), so cur.Previous() here can never look like a
// distinct EOA the way a real gnokey call from the deployer or a real
// attester would in production. testing.SetRealm does not change this —
// it only affects the older execctx-based OriginCaller/PreviousRealm
// accessors, not cur.Previous() (confirmed by testing it directly). So
// this test registers oracle's own derived address as both admin and the
// attester, since that is the one identity a same-package call can
// actually present — it exercises the real Submit/GetPrice/Median path
// faithfully, just not the separate-identity admin-gating itself, which
// only a real deployment (or a consumer realm's own test, calling in from
// a genuinely different package) can exercise end to end.
func TestSubmitAndGetPrice(cur realm, t *testing.T) {
	self := chain.PackageAddress("gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v2")

	admin = self
	RegisterAttester(cross(cur), self)
	Submit(cross(cur), "GNOT/USD", 100_000_000, 1)

	got, ok := GetPrice("GNOT/USD")
	if !ok {
		t.Fatal("expected a feed after one submission")
	}
	if got.Price != 100_000_000 {
		t.Fatalf("expected 100000000, got %d", got.Price)
	}
	if got.Submitters != 1 {
		t.Fatalf("expected 1 submitter, got %d", got.Submitters)
	}
}

func TestGetPriceUnknownSymbol(t *testing.T) {
	_, ok := GetPrice("DOES/NOTEXIST")
	if ok {
		t.Fatal("expected ok=false for an unknown symbol")
	}
}

// TestGetSubmissionsRoundTrip is new in v2: GetSubmissions is the getter
// the Proof Room's client-side verifier reads to recompute feed.Median
// itself, so it must expose exactly the raw points Submit folded in — one
// attester here, since only one identity is available to a same-package
// test (see the package doc comment above); a real multi-attester median
// is exercised live on Onyx with the deployer and a second real wallet,
// not simulated here.
func TestGetSubmissionsRoundTrip(cur realm, t *testing.T) {
	self := chain.PackageAddress("gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v2")

	admin = self
	RegisterAttester(cross(cur), self)
	Submit(cross(cur), "ATOM/USD", 500_000_000, 2)

	record, ok := GetSubmissions("ATOM/USD")
	if !ok {
		t.Fatal("expected submissions after one Submit call")
	}
	want := self.String() + "=500000000"
	if record != want {
		t.Fatalf("GetSubmissions record = %q, want %q", record, want)
	}
}

func TestGetSubmissionsUnknownSymbol(t *testing.T) {
	_, ok := GetSubmissions("DOES/NOTEXIST")
	if ok {
		t.Fatal("expected ok=false for an unknown symbol")
	}
}
